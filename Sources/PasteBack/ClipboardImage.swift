import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

enum ClipboardImage {
    typealias Format = ClipboardEntry.Representation
    private static let fileType = NSPasteboard.PasteboardType.fileURL.rawValue
    private static let urlType = NSPasteboard.PasteboardType.URL.rawValue
    private static let textType = NSPasteboard.PasteboardType.string.rawValue
    static let urlNameType = NSPasteboard.PasteboardType("public.url-name")

    static func isImageType(_ type: String) -> Bool {
        UTType(type)?.conforms(to: .image) == true
    }

    static func fileReference(_ formats: [Format]) -> Format? {
        for type in [fileType, urlType] {
            if let format = formats.first(where: { $0.type == type }),
               let url = URL(dataRepresentation: format.data, relativeTo: nil), url.isFileURL {
                return Format(type: fileType, data: format.data)
            }
        }
        return nil
    }

    private static func isOpaqueReference(_ format: Format) -> Bool {
        // URL.path can transparently turn an inode URL into a path while the
        // file exists. Inspect its actual stored URI to know when to save a name.
        guard let raw = String(data: format.data, encoding: .utf8),
              let components = URLComponents(string: raw), components.scheme?.lowercased() == "file" else { return false }
        return components.path.hasPrefix("/.file/id=") && ["", "localhost"].contains(components.host ?? "")
    }

    static func fileName(_ formats: [Format]) -> String? {
        if let saved = formats.lazy.compactMap(\.sourceFilename).first { return saved }
        guard let reference = fileReference(formats),
              let url = URL(dataRepresentation: reference.data, relativeTo: nil) else { return nil }
        if isOpaqueReference(reference) {
            let name = formats.first(where: { $0.type == textType }).flatMap { String(data: $0.data.prefix(4096), encoding: .utf8) }
            return name.map { ($0 as NSString).lastPathComponent } ?? ""
        }
        return url.lastPathComponent
    }

    // Only a single basename with a recognized image extension counts as a
    // filename in an untyped caption. A URL/path, sentence without an image
    // extension, or multiline selection must never become a made-up file name.
    static func imageFilename(_ candidate: String?) -> String? {
        guard let name = candidate, !name.isEmpty, name.utf8.count <= 255,
              name == name.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.contains("/"), !name.contains("\\"), !name.contains("://"),
              name.rangeOfCharacter(from: .controlCharacters) == nil,
              UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true else { return nil }
        return name
    }

    static func displayName(_ formats: [Format]) -> String? {
        if let name = fileName(formats), !name.isEmpty { return name }
        for type in [urlNameType.rawValue, textType] {
            guard let data = formats.first(where: { $0.type == type })?.data, data.count <= 1024,
                  let name = imageFilename(String(data: data, encoding: .utf8)) else { continue }
            return name
        }
        if let data = formats.first(where: { $0.type == urlType })?.data,
           let url = URL(dataRepresentation: data, relativeTo: nil),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            return imageFilename(url.lastPathComponent)
        }
        return nil
    }

    // Resolve only an opaque Finder file-reference URL. This reads filesystem
    // metadata on the worker, and does not read or download any image content.
    static func needsResolvedName(_ formats: [Format]) -> Bool {
        guard displayName(formats) == nil, let ref = fileReference(formats) else { return false }
        return isOpaqueReference(ref)
    }

    static func resolvedName(_ formats: [Format]) -> String? {
        guard needsResolvedName(formats), let ref = fileReference(formats),
              let url = URL(dataRepresentation: ref.data, relativeTo: nil),
              let path = (url as NSURL).filePathURL, path.isFileURL, !path.path.hasPrefix("/.file/id="),
              !path.lastPathComponent.isEmpty else { return nil }
        return path.lastPathComponent
    }

    static func savingName(_ name: String, in formats: [Format]) -> [Format] {
        guard let index = formats.firstIndex(where: { isImageType($0.type) || $0.type == fileType || $0.type == urlType }) else { return formats }
        var result = formats
        let original = result[index]
        result[index] = Format(type: original.type, data: original.data, sourceFilename: name)
        return result
    }

    static func hasImageName(_ formats: [Format]) -> Bool {
        guard let name = fileName(formats) else { return false }
        return UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
    }

    // A Finder file may also advertise an icon. Keep named non-image files as files.
    static func bitmap(_ formats: [Format]) -> Format? {
        if let name = fileName(formats), !(name as NSString).pathExtension.isEmpty, !hasImageName(formats) { return nil }
        return formats.first { isImageType($0.type) && imageSource($0.data) != nil }
    }

    private static func imageSource(_ data: Data) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let id = CGImageSourceGetType(source) as String?, isImageType(id),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return source
    }

    // Native bitmap content wins over an HTML fragment, filename or link that a
    // rich text receiver would otherwise select first. Keep the Finder reference
    // separately in the stored item for Finder-to-Finder paste.
    static func storedImage(_ formats: [Format], bitmap: Format, resolvedName: String? = nil) -> [Format] {
        let name = resolvedName ?? displayName(formats)
        let stored = Format(type: bitmap.type, data: bitmap.data, sourceFilename: name)
        return [stored] + (fileReference(formats).map { [$0] } ?? [])
    }

    static func mayReadImageFile(_ items: [[Format]]) -> Bool {
        guard items.count == 1, let formats = items.first, let name = fileName(formats),
              bitmap(formats) == nil else { return false }
        return (name as NSString).pathExtension.isEmpty || hasImageName(formats)
    }

    // A bare clipboard path is never a file reference. Resolve Finder's opaque
    // inode URLs, then decline remote, symbolic, or unmaterialized files.
    private static func localImageFile(_ formats: [Format]) -> (url: URL, size: Int)? {
        guard let ref = fileReference(formats),
              let original = URL(dataRepresentation: ref.data, relativeTo: nil),
              original.host == nil || original.host == "" || original.host == "localhost",
              let local = (original as NSURL).filePathURL, local.isFileURL,
              let resources = try? local.resourceValues(forKeys: [.volumeIsLocalKey, .isRegularFileKey, .isSymbolicLinkKey]),
              resources.volumeIsLocal == true, resources.isRegularFile == true, resources.isSymbolicLink != true else { return nil }
        let ext = local.pathExtension
        if !ext.isEmpty, UTType(filenameExtension: ext)?.conforms(to: .image) != true { return nil }
        var metadata = stat()
        guard lstat(local.path, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_flags & UInt32(SF_DATALESS) == 0, metadata.st_size > 0 else { return nil }
        return (local, Int(metadata.st_size))
    }

    // Read through ImageIO's URL-backed decoder; keep only the small thumbnail
    // even when a source file is larger than the history's encoded-byte budget.
    static func fileThumbnail(_ formats: [Format], maxPixelSize: Int = 320) -> CGImage? {
        guard let file = localImageFile(formats), file.size <= 512 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    static func thumbnail(_ bitmap: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = imageSource(bitmap) else { return nil }
        return thumbnail(source, maxPixelSize: maxPixelSize)
    }

    // Both Vision and the preview draw an upright raster. The EXIF transform
    // is applied once by ImageIO; normalized recognition boxes need no rotation.
    static func preview(_ formats: [Format], maxPixelSize: Int) -> CGImage? {
        if let embedded = bitmap(formats) {
            return thumbnail(embedded.data, maxPixelSize: maxPixelSize)
        }
        return fileThumbnail(formats, maxPixelSize: maxPixelSize)
    }

    private static func thumbnail(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        guard maxPixelSize > 0, let type = CGImageSourceGetType(source) as String?, isImageType(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 120_000_000 / height else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2048, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // Persist bytes for an available image under the existing history cap.
    static func snapshotFile(_ items: [[Format]]) -> [[Format]]? {
        guard mayReadImageFile(items), let formats = items.first, let ref = fileReference(formats),
              let file = localImageFile(formats) else { return nil }
        let local = file.url
        let ext = local.pathExtension
        var metadata = stat()
        let fd = open(local.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        let limit = ClipboardHistory.singleByteLimit - ref.data.count
        guard fstat(fd, &metadata) == 0, (metadata.st_mode & S_IFMT) == S_IFREG,
              metadata.st_flags & UInt32(SF_DATALESS) == 0,
              metadata.st_size > 0, metadata.st_size <= limit else { return nil }
        // For extensionless files, inspect the header before reading a whole binary.
        if ext.isEmpty {
            guard let header = try? handle.read(upToCount: 4096),
                  let src = CGImageSourceCreateWithData(header as CFData, nil),
                  let id = CGImageSourceGetType(src) as String?, isImageType(id) else { return nil }
            do { try handle.seek(toOffset: 0) } catch { return nil }
        }
        guard let bytes = try? handle.read(upToCount: Int(metadata.st_size) + 1), bytes.count == metadata.st_size,
              let source = imageSource(bytes), let id = CGImageSourceGetType(source) as String? else { return nil }
        return [storedImage(formats, bitmap: Format(type: id, data: bytes), resolvedName: local.lastPathComponent)]
    }

    private static func finderImageGroup(_ items: [[Format]]) -> Bool {
        func hasBitmap(_ formats: [Format]) -> Bool { formats.contains { isImageType($0.type) } }
        return items.contains(where: hasBitmap) && items.allSatisfy { hasBitmap($0) || fileReference($0) != nil }
    }

    /// Prepare file URLs on a worker. The caller retains the export until it
    /// knows Finder will receive the files; abandoning it cleans up staged PNGs.
    static func prepareFinderImages(_ items: [[Format]], root: URL = ClipboardFileDrag.temporaryRoot) -> ClipboardFileDrag? {
        guard finderImageGroup(items) else { return nil }
        return ClipboardFileDrag.prepare(ClipboardEntry(items: items), root: root)
    }

    private static func originalFinderFormats(_ formats: [Format]) -> [Format] {
        guard let ref = fileReference(formats) else { return formats }
        // Keep the stored URI verbatim, including Finder inode references,
        // and keep any accompanying file-operation metadata.
        return [ref] + formats.filter { $0.type != fileType && $0.type != urlType && !isImageType($0.type) }
    }

    static func forPaste(_ items: [[Format]], forFinder: Bool, exportRoot: URL = ClipboardFileDrag.temporaryRoot,
                         handoff: (ClipboardFileDrag) -> Void = { $0.finish(copied: true, writers: []) }) -> [[Format]] {
        if forFinder {
            if finderImageGroup(items) {
                guard let export = prepareFinderImages(items, root: exportRoot) else { return [] }
                let result = zip(items, export.files).map { formats, file in
                    file.generated ? [Format(type: fileType, data: file.url.dataRepresentation)] : originalFinderFormats(formats)
                }
                handoff(export)
                return result
            }
            if items.allSatisfy({ fileReference($0) != nil }) { return items.map(originalFinderFormats) }
        }
        guard items.count == 1, let formats = items.first else {
            // Older records can contain a filename/HTML next to each bitmap.
            // Keep actual multi-file selections in their original order.
            guard items.allSatisfy({ fileReference($0) == nil }) else { return items }
            return items.map { formats in bitmap(formats).map { [$0] } ?? formats }
        }
        let normalized = bitmap(formats) ?? snapshotFile(items)?.first?.first
        guard let original = normalized else {
            // Leave the current clipboard intact if the expected image is gone
            // or outside the snapshot limits. Its filename is not a substitute.
            if hasImageName(formats) { return [] }
            return items
        }
        if original.type == UTType.png.identifier || original.type == UTType.tiff.identifier { return [[original]] }
        // Some editors accept PNG/TIFF but do not list native photo formats such
        // as HEIC. Offer a bounded lossless raster alongside the original bytes.
        guard let source = imageSource(original.data),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 12_000_000 / height,
              let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height)
              ] as CFDictionary) else { return [[original]] }
        let output = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return [[original]] }
        CGImageDestinationAddImage(writer, raster, nil)
        guard CGImageDestinationFinalize(writer), output.length <= ClipboardHistory.singleByteLimit else { return [[original]] }
        return [[Format(type: UTType.png.identifier, data: output as Data), original]]
    }
}
