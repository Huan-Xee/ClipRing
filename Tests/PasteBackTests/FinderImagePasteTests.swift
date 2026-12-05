import AppKit
import ImageIO
import XCTest
@testable import PasteBack

final class FinderImagePasteTests: XCTestCase {
    private typealias Format = ClipboardEntry.Representation
    private var directory: URL!
    private var staging: URL { directory.appendingPathComponent("exports", isDirectory: true) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        ClipboardFileDrag.queue.waitUntilAllOperationsAreFinished()
        try FileManager.default.removeItem(at: directory)
    }

    private func bitmap(_ type: NSPasteboard.PasteboardType, red: Bool, name: String? = nil) throws -> Format {
        let context = try XCTUnwrap(CGContext(data: nil, width: 48, height: 31, bitsPerComponent: 8, bytesPerRow: 192,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: red ? 1 : 0, green: 0, blue: red ? 0 : 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 48, height: 31))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, type.rawValue as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return Format(type: type.rawValue, data: output as Data, sourceFilename: name)
    }

    private func file(_ url: URL) -> Format {
        Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: url.dataRepresentation)
    }

    // Exercise the native NSURL pasteboard reader used by file receivers, then
    // open what it received, independently of the original image representation.
    private func fileURLs(_ items: [[Format]]) throws -> [URL] {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let history = ClipboardHistory(pasteboard: board, directory: directory.appendingPathComponent("history"))
        XCTAssertTrue(history.writePreparedItems(items))
        return try XCTUnwrap(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
    }

    private func checkPNG(_ url: URL, red: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try Data(contentsOf: url)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil), file: file, line: line)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png", file: file, line: line)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), file: file, line: line)
        XCTAssertEqual(image.width, 48, file: file, line: line)
        XCTAssertEqual(image.height, 31, file: file, line: line)
        let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 20, y: 10)?.usingColorSpace(.sRGB),
                                  file: file, line: line)
        XCTAssertGreaterThan(red ? color.redComponent - color.blueComponent : color.blueComponent - color.redComponent,
                             0.8, file: file, line: line)
    }

    func testChatBitmapBecomesReadableFileForFinderAndRemainsBitmapForEditor() throws {
        let tiff = try bitmap(.tiff, red: true, name: "聊天配图.tiff")
        let item = [tiff, Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("聊天配图.tiff".utf8))]
        XCTAssertEqual(ClipboardImage.forPaste([item], forFinder: false), [[tiff]])
        let prepared = ClipboardImage.forPaste([item], forFinder: true, exportRoot: staging)
        XCTAssertEqual(prepared.first?.map(\.type), [NSPasteboard.PasteboardType.fileURL.rawValue])
        let url = try XCTUnwrap(try fileURLs(prepared).first)
        XCTAssertEqual(url.lastPathComponent, "聊天配图.png")
        try checkPNG(url, red: true)
    }

    func testMultiImageChatKeepsOrderAndRecoversMissingImageFileFromPixels() throws {
        let missing = directory.appendingPathComponent("原图.png")
        let red = try bitmap(.png, red: true)
        let blue = try bitmap(.tiff, red: false, name: "第二张.tiff")
        let group = [[file(missing), red], [blue]]
        let output = ClipboardImage.forPaste(group, forFinder: true, exportRoot: staging)
        let urls = try fileURLs(output)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["原图.png", "第二张.png"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        guard urls.count == 2 else { return }
        try checkPNG(urls[0], red: true)
        try checkPNG(urls[1], red: false)
        XCTAssertEqual(try Data(contentsOf: urls[0]), red.data)
    }

    func testExistingFinderFilesDirectoriesOriginalInodeAndFileMetadataSurvive() throws {
        let photo = directory.appendingPathComponent("source.png")
        let live = try bitmap(.png, red: true)
        try live.data.write(to: photo)
        let ref = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, photo as CFURL, nil)?.takeRetainedValue())
        let inode = Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: Data((CFURLGetString(ref) as String).utf8))
        let doc = directory.appendingPathComponent("doc.txt")
        try Data("original".utf8).write(to: doc)
        let metadata = Format(type: "example.file-operation", data: Data([2]))
        let group = [[inode, live, metadata], [file(doc), metadata], [file(directory)]]
        let output = ClipboardImage.forPaste(group, forFinder: true, exportRoot: staging)
        XCTAssertEqual(output, [[inode, metadata], [file(doc), metadata], [file(directory)]])
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        let actual = try fileURLs(output)
        XCTAssertEqual(actual.map { $0.standardizedFileURL.path }, [photo, doc, directory!].map { $0.standardizedFileURL.path })
        let pure = [[file(directory), metadata], [file(doc)]]
        XCTAssertEqual(ClipboardImage.forPaste(pure, forFinder: true, exportRoot: staging), pure)
        XCTAssertNil(ClipboardImage.prepareFinderImages(pure, root: staging))
    }

    func testAbandonedAndIncompleteGroupsDoNotHandOffAnyTemporaryFile() throws {
        let image = try bitmap(.png, red: false)
        let missing = directory.appendingPathComponent("gone.pdf")
        let output = ClipboardImage.forPaste([[image], [file(missing)]], forFinder: true, exportRoot: staging)
        XCTAssertTrue(output.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        var staged = ClipboardImage.prepareFinderImages([[image]], root: staging)
        let url = try XCTUnwrap(staged?.files.first?.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        staged = nil
        ClipboardFileDrag.queue.waitUntilAllOperationsAreFinished()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
