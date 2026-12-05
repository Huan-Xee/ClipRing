import AppKit

private final class ImagePreviewWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ImagePreviewCanvas: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }
    var highlights: [CGRect] = [] { didSet { needsDisplay = true } }

    // NSView's default origin is lower left, the same coordinate system as Vision.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = ImagePreviewPanel.imageRect(size: NSSize(width: image.width, height: image.height), in: bounds)
        guard !rect.isEmpty else { return }
        context.interpolationQuality = .high
        context.draw(image, in: rect)
        context.clip(to: rect)
        for normalized in highlights {
            guard let hit = ImagePreviewPanel.highlightRect(normalized, in: rect) else { continue }
            context.setFillColor(NSColor.systemYellow.withAlphaComponent(0.32).cgColor)
            context.fill(hit)
            context.setStrokeColor(NSColor(srgbRed: 0.80, green: 0.40, blue: 0.01, alpha: 1).cgColor)
            context.setLineWidth(1.5)
            context.stroke(hit)
        }
    }
}

/// Owns the sidecar only for the current selection. The history/search panel
/// remains responsible for keyboard focus, gesture handling and paste.
final class ImagePreviewPanel {
    private let window = ImagePreviewWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
    private let canvas = ImagePreviewCanvas()
    private let dwellInterval: TimeInterval
    private let decoder: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.large-image-preview"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var delay: Timer?
    private var work: BlockOperation?
    private var selectionID: UUID?
    private var selectionIndex = 0
    private var formats: [ClipboardEntry.Representation] = []
    private var anchor: NSRect = .zero
    private var screen: NSScreen?
    private var explicitPreview = false
    private static let padding: CGFloat = 6
    private static let maxImageSize = CGSize(width: 600, height: 500)

    var visibleFrame: NSRect? { window.isVisible ? window.frame : nil }

    init(dwellInterval: TimeInterval = 0.30) {
        self.dwellInterval = dwellInterval
        window.title = L("图片预览")
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = 10
        canvas.layer?.cornerCurve = .continuous
        canvas.layer?.masksToBounds = true
        canvas.identifier = .init("clipboardImagePreviewCanvas")
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.image)
        window.contentView = canvas
    }

    func select(entry: ClipboardEntry?, beside anchor: NSRect, on screen: NSScreen?, highlights: [CGRect] = [],
                itemIndex: Int = 0, immediate: Bool = false) {
        guard let entry, entry.items.indices.contains(itemIndex),
              let target = screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main else {
            hide()
            return
        }
        let item = entry.items[itemIndex]
        guard item.contains(where: { ClipboardImage.isImageType($0.type) }) || ClipboardImage.hasImageName(item) else {
            hide()
            return
        }
        let sameSelection = selectionID == entry.id && selectionIndex == itemIndex && formats == item
        if !sameSelection { hide() }
        self.anchor = anchor
        self.screen = target
        explicitPreview = immediate
        canvas.highlights = highlights
        canvas.setAccessibilityLabel(entry.title)
        if sameSelection {
            if canvas.image != nil { present() }
            else if immediate, delay != nil { decode() }
            return
        }

        selectionID = entry.id
        selectionIndex = itemIndex
        formats = item
        if immediate {
            decode()
            return
        }
        let timer = Timer(timeInterval: dwellInterval, repeats: false) { [weak self] _ in self?.decode() }
        delay = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func decode() {
        delay?.invalidate()
        delay = nil
        let item = formats
        let maxPixels = Int(ceil(Self.maxImageSize.width * (screen?.backingScaleFactor ?? 2)))
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false, let raster = ClipboardImage.preview(item, maxPixelSize: maxPixels) else { return }
            DispatchQueue.main.async { [weak self, weak operation] in
                guard let self, let operation, !operation.isCancelled, self.work === operation else { return }
                self.work = nil
                self.canvas.image = raster
                self.present()
            }
        }
        work = operation
        decoder.addOperation(operation)
    }

    private func present() {
        guard let screen, let image = canvas.image,
              let frame = Self.frame(imageSize: CGSize(width: image.width, height: image.height),
                                     beside: anchor, in: screen.visibleFrame, allowOverlap: explicitPreview) else {
            window.orderOut(nil)
            return
        }
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }

    func hide() {
        delay?.invalidate()
        delay = nil
        work?.cancel()
        work = nil
        window.orderOut(nil)
        canvas.image = nil
        canvas.highlights = []
        canvas.setAccessibilityLabel(nil)
        selectionID = nil
        formats = []
        screen = nil
    }

    deinit {
        delay?.invalidate()
        work?.cancel()
        window.orderOut(nil)
    }

    static func imageRect(size: CGSize, in canvas: CGRect) -> CGRect {
        let available = canvas.insetBy(dx: padding, dy: padding)
        guard size.width > 0, size.height > 0, available.width > 0, available.height > 0 else { return .zero }
        let scale = min(available.width / size.width, available.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: canvas.midX - width / 2, y: canvas.midY - height / 2, width: width, height: height)
    }

    static func highlightRect(_ normalized: CGRect, in image: CGRect) -> CGRect? {
        guard normalized.origin.x.isFinite, normalized.origin.y.isFinite,
              normalized.size.width.isFinite, normalized.size.height.isFinite,
              normalized.size.width > 0, normalized.size.height > 0 else { return nil }
        let clipped = normalized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, !clipped.isEmpty else { return nil }
        return CGRect(x: image.minX + clipped.minX * image.width, y: image.minY + clipped.minY * image.height,
                      width: clipped.width * image.width, height: clipped.height * image.height)
    }

    static func frame(imageSize: CGSize, beside anchor: CGRect, in visibleFrame: CGRect, allowOverlap: Bool = false) -> CGRect? {
        guard imageSize.width > 0, imageSize.height > 0,
              visibleFrame.width > 6 + 2 * padding, visibleFrame.height > 6 + 2 * padding else { return nil }
        func fit(_ available: CGSize) -> CGSize? {
            let width = min(maxImageSize.width, available.width - 2 * padding)
            let height = min(maxImageSize.height, available.height - 2 * padding)
            let scale = min(width / imageSize.width, height / imageSize.height)
            guard scale > 0 else { return nil }
            return CGSize(width: imageSize.width * scale + 2 * padding, height: imageSize.height * scale + 2 * padding)
        }
        let side = PreviewPlacement.adjacent(to: anchor, in: visibleFrame, fitting: fit)
        guard allowOverlap, let overlay = PreviewPlacement.overResults(of: anchor, in: visibleFrame, fitting: fit) else { return side }
        guard let side else { return overlay }
        let sideExtent = max(side.width, side.height) - 2 * padding
        let overlayExtent = max(overlay.width, overlay.height) - 2 * padding
        return sideExtent < min(240, overlayExtent * 0.72) ? overlay : side
    }
}

/// Places a preview beside its chooser within a single display's work area.
enum PreviewPlacement {
    static func adjacent(to anchor: CGRect, in visibleFrame: CGRect,
                         fitting size: (CGSize) -> CGSize?) -> CGRect? {
        let gap: CGFloat = 8
        let screen = visibleFrame.insetBy(dx: 3, dy: 3)
        let right = max(screen.minX, anchor.maxX + gap)
        let left = min(screen.maxX, anchor.minX - gap)
        let below = min(screen.maxY, anchor.minY - gap)
        let above = max(screen.minY, anchor.maxY + gap)
        // Prefer right / left when two sides offer an equally large preview.
        let regions = [
            CGRect(x: right, y: screen.minY, width: max(0, screen.maxX - right), height: screen.height),
            CGRect(x: screen.minX, y: screen.minY, width: max(0, left - screen.minX), height: screen.height),
            CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: max(0, below - screen.minY)),
            CGRect(x: screen.minX, y: above, width: screen.width, height: max(0, screen.maxY - above))
        ]
        var best: CGRect?
        var bestArea: CGFloat = 0
        for (side, region) in regions.enumerated() {
            guard let fitted = size(region.size), fitted.width * fitted.height > bestArea else { continue }
            let width = fitted.width
            let height = fitted.height
            let x: CGFloat
            let y: CGFloat
            if side < 2 {
                x = side == 0 ? region.minX : region.maxX - width
                y = min(max(anchor.maxY - height, region.minY), region.maxY - height)
            } else {
                x = min(max(anchor.midX - width / 2, region.minX), region.maxX - width)
                y = side == 2 ? region.maxY - height : region.minY
            }
            best = CGRect(x: x, y: y, width: width, height: height)
            bestArea = width * height
        }
        return best
    }

    // A narrow screen can leave too little space beside the chooser. Keep the
    // search field above the explicit preview when the display permits it.
    static func overResults(of anchor: CGRect, in visibleFrame: CGRect,
                            fitting size: (CGSize) -> CGSize?) -> CGRect? {
        let bounds = visibleFrame.insetBy(dx: 3, dy: 3)
        let belowHeader = min(bounds.maxY, anchor.maxY - 68) - bounds.minY
        let height = belowHeader >= 126 ? belowHeader : bounds.height
        guard let fitted = size(CGSize(width: bounds.width, height: height)) else { return nil }
        let x = min(max(anchor.midX - fitted.width / 2, bounds.minX), bounds.maxX - fitted.width)
        let y = min(max(anchor.maxY - 68 - fitted.height, bounds.minY), bounds.maxY - fitted.height)
        return CGRect(origin: CGPoint(x: x, y: y), size: fitted)
    }
}
