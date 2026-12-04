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
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "ClipRing.thumbnails"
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
    var selected = false { didSet { updateTint() } }

    func display(_ entry: ClipboardEntry, cache: ClipboardThumbnailCache) {
        let formats = entry.items.first ?? []
        let photo = entry.symbolName == "photo"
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
                    cache.images.setObject(.init(source, thumbnail), forKey: id as NSUUID, cost: source.data.count)
                }
                self.show(thumbnail)
                self.work = nil
            }
        }
        work = task
        Self.workers.addOperation(task)
    }

    private static func thumbnail(bitmap: Data?, formats: [ClipboardEntry.Representation]) -> CGImage? {
        guard let bitmap else { return ClipboardImage.fileThumbnail(formats) }
        guard let decoder = CGImageSourceCreateWithData(bitmap as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(decoder, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 96
        ] as CFDictionary)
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
