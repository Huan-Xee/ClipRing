import AppKit
import ImageIO

/// Lives for one presentation of a panel. Clipboard bytes can change without changing the history ID.
final class ClipboardThumbnailCache {
    fileprivate final class Item {
        let source: ClipboardEntry.Representation
        let thumbnail: NSImage

        init(_ source: ClipboardEntry.Representation, _ thumbnail: NSImage) {
            self.source = source
            self.thumbnail = thumbnail
        }
    }

    fileprivate let images: NSCache<NSUUID, Item> = {
        let cache = NSCache<NSUUID, Item>()
        cache.countLimit = ClipboardHistory.entryLimit
        cache.totalCostLimit = ClipboardHistory.totalByteLimit
        return cache
    }()
}

final class ClipboardThumbnailView: NSImageView {
    static let previewSize = NSSize(width: 160, height: 104)
    static let standardRowHeight: CGFloat = 52

    static func rowHeight(for entry: ClipboardEntry) -> CGFloat {
        entry.symbolName == "photo" ? previewSize.height + 18 : standardRowHeight
    }

    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.thumbnails"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private weak var cache: ClipboardThumbnailCache?
    private var entryID: UUID?
    private var symbolName: String?
    private var source: ClipboardEntry.Representation?
    private var work: BlockOperation?
    private var hasThumbnail = false
    private var iconSide: CGFloat = 38
    private lazy var thumbnailWidth = widthAnchor.constraint(equalToConstant: iconSide)
    private lazy var thumbnailHeight = heightAnchor.constraint(equalToConstant: iconSide)
    var selected = false { didSet { updateTint() } }

    func installSizeConstraints(iconSide: CGFloat) {
        self.iconSide = iconSide
        thumbnailWidth.constant = iconSide
        thumbnailHeight.constant = iconSide
        NSLayoutConstraint.activate([thumbnailWidth, thumbnailHeight])
    }

    func display(_ entry: ClipboardEntry, cache: ClipboardThumbnailCache) {
        let formats = entry.items.first ?? []
        let photo = entry.symbolName == "photo"
        thumbnailWidth.constant = photo ? Self.previewSize.width : iconSide
        thumbnailHeight.constant = photo ? Self.previewSize.height : iconSide
        let embedded = photo ? formats.first(where: { ClipboardImage.isImageType($0.type) }) : nil
        let source = embedded ?? (photo ? ClipboardImage.fileReference(formats) : nil)
        if self.cache === cache, entryID == entry.id, self.source == source, symbolName == entry.symbolName { return }

        reset()
        self.cache = cache
        entryID = entry.id
        symbolName = entry.symbolName
        self.source = source
        imageScaling = .scaleNone
        image = NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil)
        updateTint()
        guard let source else { return }

        let id = entry.id
        if let cached = cache.images.object(forKey: id as NSUUID), cached.source == source {
            show(cached.thumbnail)
            return
        }

        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task, weak cache] in
            guard task?.isCancelled == false, cache != nil else { return }
            guard let preview = Self.thumbnail(bitmap: embedded?.data, formats: formats) else { return }
            DispatchQueue.main.async { [weak self, weak task, weak cache] in
                guard let self, let task, !task.isCancelled, self.work === task,
                      let cache, self.cache === cache else { return }
                let thumbnail = NSImage(cgImage: preview, size: .zero)
                // A legacy file-only reference can change independently of its clipboard representation.
                if embedded != nil {
                    let cost = source.data.count + preview.height * preview.bytesPerRow
                    cache.images.setObject(.init(source, thumbnail), forKey: id as NSUUID, cost: cost)
                }
                self.show(thumbnail)
                self.work = nil
            }
        }
        work = task
        Self.workers.addOperation(task)
    }

    private static func thumbnail(bitmap: Data?, formats: [ClipboardEntry.Representation]) -> CGImage? {
        let pixels = Int(max(previewSize.width, previewSize.height) * 2)
        guard let bitmap else { return ClipboardImage.fileThumbnail(formats, maxPixelSize: pixels) }
        return ClipboardImage.thumbnail(bitmap, maxPixelSize: pixels)
    }

    func reset() {
        work?.cancel()
        work = nil
        cache = nil
        entryID = nil
        symbolName = nil
        source = nil
        hasThumbnail = false
        image = nil
    }

    private func show(_ thumbnail: NSImage) {
        hasThumbnail = true
        imageScaling = .scaleProportionallyUpOrDown
        image = thumbnail
        updateTint()
    }

    private func updateTint() {
        contentTintColor = hasThumbnail ? nil : (selected ? .alternateSelectedControlTextColor : .controlAccentColor)
    }
}
