import AppKit
import ImageIO
import XCTest
@testable import PasteBack

final class ClipboardFileDragTests: XCTestCase {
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

    private func ref(_ url: URL) -> Format {
        Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: url.dataRepresentation)
    }

    private func image(_ type: String, name: String? = nil, orientation: Int = 1) throws -> Format {
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 72, height: 40, bitsPerComponent: 8, bytesPerRow: 288,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        pixels.setFillColor(CGColor(srgbRed: 0.08, green: 0.42, blue: 0.81, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 0, width: 72, height: 40))
        let image = try XCTUnwrap(pixels.makeImage())
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return Format(type: type, data: bytes as Data, sourceFilename: name)
    }

    func testFileGroupKeepsFinderOrderDirectoriesAndAvailableOriginalImage() throws {
        let first = directory.appendingPathComponent("会议.pdf")
        let second = directory.appendingPathComponent("a folder", isDirectory: true)
        let photo = directory.appendingPathComponent("画面.jpg")
        try Data("original".utf8).write(to: first)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        let jpeg = try image("public.jpeg")
        try jpeg.data.write(to: photo)
        let group = ClipboardEntry(items: [[ref(second)], [jpeg, ref(photo)], [ref(first)]])
        let export = try XCTUnwrap(ClipboardFileDrag.prepare(group, root: staging))
        XCTAssertEqual(export.files.map { $0.url.standardizedFileURL.path }, [second, photo, first].map { $0.standardizedFileURL.path })
        XCTAssertFalse(export.files.contains(where: \.generated))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects(export.writers()))
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.path), [second, photo, first].map(\.path))
        XCTAssertEqual(try Data(contentsOf: photo), jpeg.data)
    }

    func testImageGroupOffersReadyFileURLsAndNativePromisesWithCollisionSafeNames() throws {
        let absent = directory.appendingPathComponent("配图.jpg")
        let rotated = try image("public.jpeg", orientation: 6)
        let tiff = try image("public.tiff", name: "配图.tiff")
        let png = try image("public.png")
        let entry = ClipboardEntry(items: [[ref(absent), rotated], [tiff], [png], [png]])
        var export = try XCTUnwrap(ClipboardFileDrag.prepare(entry, root: staging)) as ClipboardFileDrag?
        let files = try XCTUnwrap(export?.files)
        XCTAssertTrue(files.allSatisfy(\.generated))
        XCTAssertEqual(files[0].url.lastPathComponent, "配图.png")
        XCTAssertEqual(files[1].url.lastPathComponent, "配图 (2).png")
        XCTAssertNotEqual(files[2].url.lastPathComponent, files[3].url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: files[2].url), png.data)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(files[0].url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        let bitmap = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(bitmap.width, 40)
        XCTAssertEqual(bitmap.height, 72)

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let writers = try XCTUnwrap(export?.writers())
        XCTAssertTrue(board.writeObjects(writers))
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        XCTAssertEqual(urls?.map(\.path), files.map { $0.url.path })
        XCTAssertEqual(board.pasteboardItems?.count, files.count)
        XCTAssertEqual(board.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil)?.count, files.count)
        let promise = try XCTUnwrap(writers[0] as? NSFilePromiseProvider)
        let delegate = try XCTUnwrap(promise.delegate)
        let delivery = try XCTUnwrap(delegate.operationQueue?(for: promise))
        XCTAssertFalse(delivery === OperationQueue.main)
        XCTAssertEqual(delegate.filePromiseProvider(promise, fileNameForType: "public.png"), "配图.png")
        let output = directory.appendingPathComponent("receiving.png")
        let completed = expectation(description: "promise writes the named destination")
        delivery.addOperation {
            delegate.filePromiseProvider(promise, writePromiseTo: output) { error in
                XCTAssertNil(error)
                completed.fulfill()
            }
        }
        wait(for: [completed], timeout: 3)
        XCTAssertEqual(try Data(contentsOf: output), try Data(contentsOf: files[0].url))
        let preserved = Data("existing destination".utf8)
        try preserved.write(to: output)
        let collision = expectation(description: "an existing destination is preserved")
        delivery.addOperation {
            delegate.filePromiseProvider(promise, writePromiseTo: output) { error in
                XCTAssertNotNil(error)
                collision.fulfill()
            }
        }
        wait(for: [collision], timeout: 3)
        XCTAssertEqual(try Data(contentsOf: output), preserved)
        export?.finish(copied: true, writers: writers)
        export = nil
        ClipboardFileDrag.queue.waitUntilAllOperationsAreFinished()
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].url.path), "An upload can open its URL after mouse-up.")
    }

    func testInvalidCancelledAndAbandonedGroupsLeaveNoArtifacts() throws {
        let png = try image("public.png")
        let missing = ref(directory.appendingPathComponent("missing.pdf"))
        XCTAssertNil(ClipboardFileDrag.prepare(ClipboardEntry(items: [[png], [missing]]), root: staging))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        XCTAssertNil(ClipboardFileDrag.prepare(ClipboardEntry(items: [[png]]), root: staging, cancelled: { true }))
        XCTAssertNil(ClipboardFileDrag.prepare(ClipboardEntry(items: [[.init(type: "public.png", data: Data("bad".utf8))]]), root: staging))
        XCTAssertNil(ClipboardFileDrag.prepare(ClipboardEntry(items: [[.init(type: "public.png", data: png.data.dropLast(12))]]), root: staging))
        XCTAssertFalse(ClipboardFileDrag.isCandidate(ClipboardEntry(items: [[.init(type: "public.utf8-plain-text", data: Data("text".utf8))]])))
        var drag = ClipboardFileDrag.prepare(ClipboardEntry(items: [[png]]), root: staging)
        let url = try XCTUnwrap(drag?.files.first?.url)
        drag?.finish(copied: false, writers: [])
        drag = nil
        ClipboardFileDrag.queue.waitUntilAllOperationsAreFinished()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
