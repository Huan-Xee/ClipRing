import AppKit
import ImageIO
import UniformTypeIdentifiers

/// One writer per file. The temporary PNG is ready before the URL or promise is advertised.
final class ClipboardFileDrag {
    struct File {
        let url: URL
        let generated: Bool
    }

    static let temporaryRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClipRing-DragExports", isDirectory: true)
    // A browser may read an upload's URL after the user has finished dragging.
    private static let retention: TimeInterval = 24 * 60 * 60
    static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.file-export"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    let files: [File]
    private let directory: URL?
    private var handedOff = false

    private init(files: [File], directory: URL?) {
        self.files = files
        self.directory = directory
    }

    static func isCandidate(_ entry: ClipboardEntry) -> Bool {
        !entry.items.isEmpty && entry.items.allSatisfy { formats in
            formats.contains { ClipboardImage.isImageType($0.type) }
                || ClipboardImage.fileReference(formats) != nil
        }
    }

    /// Run on the worker. A missing member invalidates the whole group unless it has stored image pixels.
    static func prepare(_ entry: ClipboardEntry, root: URL = temporaryRoot,
                        cancelled: () -> Bool = { false }) -> ClipboardFileDrag? {
        guard isCandidate(entry), !cancelled() else { return nil }
        var files: [File] = []
        var folder: URL?
        var complete = false
        defer { if !complete, let folder { try? FileManager.default.removeItem(at: folder) } }
        do {
            for formats in entry.items {
                guard !cancelled() else { return nil }
                if let url = originalFile(formats) {
                    files.append(File(url: url, generated: false))
                    continue
                }
                guard let bitmap = ClipboardImage.bitmap(formats) else { return nil }
                if folder == nil {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                            attributes: [.posixPermissions: 0o700])
                    reapExpired(in: root)
                    let path = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false,
                                                            attributes: [.posixPermissions: 0o700])
                    folder = path
                }
                guard let folder else { return nil }
                let name = ClipboardImage.displayName(formats) ?? (entry.items.count == 1 ? entry.title : nil)
                let target = nextPNG(named: name, in: folder)
                guard autoreleasepool(invoking: { writePNG(bitmap.data, to: target) }) else { return nil }
                files.append(File(url: target, generated: true))
            }
        } catch {
            return nil
        }
        guard !cancelled() else { return nil }
        complete = true
        return ClipboardFileDrag(files: files, directory: folder)
    }

    private static func originalFile(_ formats: [ClipboardEntry.Representation]) -> URL? {
        guard let ref = ClipboardImage.fileReference(formats),
              let original = URL(dataRepresentation: ref.data, relativeTo: nil),
              ["", "localhost"].contains(original.host?.lowercased() ?? ""),
              let url = (original as NSURL).filePathURL else { return nil }
        var attributes = stat()
        guard stat(url.path, &attributes) == 0,
              [S_IFREG, S_IFDIR].contains(attributes.st_mode & S_IFMT), access(url.path, R_OK) == 0 else { return nil }
        return url
    }

    private static func nextPNG(named candidate: String?, in directory: URL) -> URL {
        var stem = ClipboardImage.imageFilename(candidate).map { ($0 as NSString).deletingPathExtension } ?? ""
        stem = stem.replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        while stem.utf8.count > 216 { stem.removeLast() }
        if stem.isEmpty { stem = L("截图-%@", UUID().uuidString) }
        var suffix = 1
        var target = directory.appendingPathComponent(stem + ".png")
        while FileManager.default.fileExists(atPath: target.path) {
            suffix += 1
            target = directory.appendingPathComponent("\(stem) (\(suffix)).png")
        }
        return target
    }

    private static func writePNG(_ data: Data, to url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 120_000_000 / height,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return false }
        if CGImageSourceGetType(source) as String? == UTType.png.identifier {
            // ImageIO may report .statusComplete even for a PNG cut off halfway through its pixels.
            let endChunk = Data([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
            guard data.range(of: endChunk, options: .backwards) != nil,
                  CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return false }
            do { try data.write(to: url, options: .withoutOverwriting); return true } catch { return false }
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(writer, pixels, nil)
        return CGImageDestinationFinalize(writer)
    }

    private static func reapExpired(in root: URL) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        let candidates = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
        let cutoff = Date().addingTimeInterval(-retention)
        for item in candidates where UUID(uuidString: item.lastPathComponent) != nil {
            guard let metadata = try? item.resourceValues(forKeys: keys), metadata.isDirectory == true,
                  metadata.isSymbolicLink != true, let date = metadata.contentModificationDate, date < cutoff else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }

    func writers() -> [NSPasteboardWriting] {
        files.map { file in
            if file.generated { return ClipboardPNGPromise(url: file.url) }
            return file.url as NSURL
        }
    }

    /// Hold promise delegates past mouse-up; uploads may independently hold only a file URL.
    func finish(copied: Bool, writers: [NSPasteboardWriting]) {
        guard copied, let directory, !handedOff else { return }
        handedOff = true
        Self.queue.addOperation {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: directory.path)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retention) {
            withExtendedLifetime(writers) {}
            Self.queue.addOperation { try? FileManager.default.removeItem(at: directory) }
        }
    }

    deinit {
        guard !handedOff, let directory else { return }
        Self.queue.addOperation { try? FileManager.default.removeItem(at: directory) }
    }
}

private final class ClipboardPNGPromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    let url: URL
    private static let deliveryQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.file-promise-delivery"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(url: URL) {
        self.url = url
        super.init()
        fileType = UTType.png.identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        let native = super.writableTypes(for: pasteboard)
        return native.contains(.fileURL) ? native : native + [.fileURL]
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL { return url.absoluteString }
        return super.pasteboardPropertyList(forType: type)
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .fileURL ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        url.lastPathComponent
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        Self.deliveryQueue
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo destination: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}

final class ClipboardFileDraggingSource: NSObject, NSDraggingSource {
    private let export: ClipboardFileDrag
    private let writers: [NSPasteboardWriting]
    var didEnd: (() -> Void)?

    init(_ export: ClipboardFileDrag) {
        self.export = export
        writers = export.writers()
    }

    func begin(in view: NSView, event: NSEvent) {
        let location = view.convert(event.locationInWindow, from: nil)
        let frame = CGRect(x: location.x - 16, y: location.y - 16, width: 32, height: 32)
        let items = zip(export.files, writers).map { file, writer in
            let type = file.url.hasDirectoryPath ? UTType.folder : UTType(filenameExtension: file.url.pathExtension) ?? .data
            let item = NSDraggingItem(pasteboardWriter: writer)
            item.setDraggingFrame(frame, contents: NSWorkspace.shared.icon(for: type))
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        export.finish(copied: operation.contains(.copy), writers: writers)
        didEnd?()
    }
}
