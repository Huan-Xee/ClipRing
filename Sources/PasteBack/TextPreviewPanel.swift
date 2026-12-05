import AppKit

private final class TextPreviewWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PreviewTextView: NSTextView {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class TextPreviewSurface: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

final class TextPreviewPanel {
    private let window = TextPreviewWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 400),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let scroll = NSScrollView()
    private let textView = PreviewTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 360))
    private let reader: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.full-text-preview"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private var work: BlockOperation?
    private var selection: ClipboardEntry?
    var visibleFrame: NSRect? { window.isVisible ? window.frame : nil }

    init() {
        window.title = L("全文预览")
        window.level = .popUpMenu
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none

        let surface = TextPreviewSurface(frame: window.contentRect(forFrameRect: window.frame))
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 10
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        let title = NSTextField(labelWithString: L("全文预览"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let separator = NSBox()
        separator.boxType = .separator
        for child in [title, separator, scroll] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            title.topAnchor.constraint(equalTo: surface.topAnchor, constant: 10),
            separator.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            separator.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: surface.bottomAnchor)
        ])

        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.backgroundColor = .textBackgroundColor
        textView.identifier = .init("clipboardFullTextPreview")
        textView.setAccessibilityLabel(L("全文预览"))
        textView.isRichText = true
        textView.isEditable = false
        textView.isSelectable = false
        textView.allowsUndo = false
        textView.usesAdaptiveColorMappingForDarkAppearance = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 9, height: 10)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: 460, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scroll.documentView = textView
        window.contentView = surface
    }

    func show(entry: ClipboardEntry, beside anchor: NSRect, on screen: NSScreen?) {
        guard let target = screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main,
              let frame = Self.frame(beside: anchor, in: target.visibleFrame) else {
            hide()
            return
        }
        if selection?.id == entry.id, selection?.items == entry.items {
            if window.frame != frame { window.setFrame(frame, display: true) }
            return
        }

        hide()
        selection = entry
        window.setFrame(frame, display: false)
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let content = ClipboardTextPreview.content(for: entry, cancelled: { task.isCancelled })
            guard !task.isCancelled else { return }
            DispatchQueue.main.async { [weak self, weak task] in
                guard let self, let task, self.work === task, !task.isCancelled else { return }
                self.work = nil
                guard let content, content.length > 0 else {
                    self.hide()
                    return
                }
                self.window.contentView?.layoutSubtreeIfNeeded()
                self.textView.setFrameSize(self.scroll.contentSize)
                self.textView.textStorage?.setAttributedString(content)
                self.textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
                self.window.orderFrontRegardless()
            }
        }
        work = task
        reader.addOperation(task)
    }

    func hide() {
        work?.cancel()
        work = nil
        selection = nil
        window.orderOut(nil)
        textView.textStorage?.mutableString.setString("")
    }

    deinit {
        work?.cancel()
        window.orderOut(nil)
    }

    static func frame(beside anchor: NSRect, in visibleFrame: NSRect) -> NSRect? {
        let bounds = visibleFrame.insetBy(dx: 3, dy: 3)
        guard bounds.width >= 80, bounds.height >= 80 else { return nil }
        let maxWidth: CGFloat = 520, maxHeight: CGFloat = 440
        if let adjacent = PreviewPlacement.adjacent(to: anchor, in: visibleFrame, fitting: { space in
            guard space.width >= 220, space.height >= 126 else { return nil }
            return CGSize(width: min(maxWidth, space.width), height: min(maxHeight, space.height))
        }) { return adjacent }

        return PreviewPlacement.overResults(of: anchor, in: visibleFrame) { space in
            CGSize(width: min(maxWidth, space.width), height: min(maxHeight, space.height))
        }
    }
}
