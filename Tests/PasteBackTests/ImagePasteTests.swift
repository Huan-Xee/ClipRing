import AppKit
import XCTest
@testable import PasteBack

final class ImagePasteTests: XCTestCase {
    private var board: NSPasteboard!
    private var directory: URL!
    private var history: ClipboardHistory!

    override func setUpWithError() throws {
        board = NSPasteboard.withUniqueName()
        board.clearContents()
        guard board.setString("test", forType: .string) else {
            throw XCTSkip("An active pasteboard service is required for the isolated image tests.")
        }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        history = ClipboardHistory(pasteboard: board, directory: directory.appendingPathComponent("History"))
    }

    override func tearDownWithError() throws {
        history?.stop()
        board?.releaseGlobally()
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func fixturePNG() throws -> Data {
        // Lossless, 3 x 2, 8-bit RGB with every pixel red.
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAEElEQVR4nGP4z8AAQQxwFgBB0gX7h/C5SAAAAABJRU5ErkJggg=="))
    }

    private func replay(_ items: [NSPasteboardItem]) throws -> ClipboardEntry {
        board.clearContents()
        XCTAssertTrue(board.writeObjects(items))
        history.refresh()
        let entry = try XCTUnwrap(history.entries.first)
        board.clearContents()
        let prepared = expectation(description: "prepared image paste")
        history.preparePaste(entry, forFinder: false) { items in
            XCTAssertTrue(self.history.writePreparedItems(items))
            prepared.fulfill()
        }
        wait(for: [prepared], timeout: 5)
        return entry
    }

    private func assertImagePixels(file: StaticString = #filePath, line: UInt = #line) throws {
        let decoded = try XCTUnwrap(NSImage(pasteboard: board), file: file, line: line)
        let image = try XCTUnwrap(decoded.cgImage(forProposedRect: nil, context: nil, hints: nil), file: file, line: line)
        XCTAssertEqual(image.width, 3, file: file, line: line)
        XCTAssertEqual(image.height, 2, file: file, line: line)
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 1, y: 1)?.usingColorSpace(.sRGB),
                                  file: file, line: line)
        XCTAssertGreaterThan(pixel.redComponent, 0.9, file: file, line: line)
        XCTAssertLessThan(pixel.greenComponent, 0.25, file: file, line: line)
        XCTAssertLessThan(pixel.blueComponent, 0.25, file: file, line: line)
    }

    private func assertRichTextAttachment(file: StaticString = #filePath, line: UInt = #line) {
        _ = NSApplication.shared
        let editor = NSTextView()
        editor.isRichText = true
        editor.importsGraphics = true
        XCTAssertTrue(editor.readSelection(from: board), file: file, line: line)
        let text = editor.attributedString()
        var hasImageAttachment = false
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if value is NSTextAttachment { hasImageAttachment = true }
        }
        XCTAssertTrue(hasImageAttachment, "Rich-text paste produced \(editor.string.debugDescription)", file: file, line: line)
    }

    private func fileItem(_ url: URL) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString(url.lastPathComponent, forType: .string)
        return item
    }

    func testImageWithFilenameAndWebURLPastesAsRichTextAttachment() throws {
        let item = NSPasteboardItem()
        item.setString("截图.png", forType: .string)
        item.setString("https://example.invalid/image.png", forType: .URL)
        item.setString("<html><head><meta charset=utf-8></head><body><b>截图.png</b></body></html>", forType: .html)
        item.setData(try fixturePNG(), forType: .png)
        let entry = try replay([item])
        XCTAssertEqual(entry.symbolName, "photo")
        XCTAssertEqual(entry.title, "截图.png")
        XCTAssertEqual(ClipboardImage.fileName(entry.items[0]), "截图.png")
        XCTAssertNil(board.string(forType: .string))
        XCTAssertNil(board.string(forType: .URL))
        try assertImagePixels()

        assertRichTextAttachment()
    }

    func testFinderImageExposesBitmapAndOriginalFileURLForFinder() throws {
        let url = directory.appendingPathComponent("图片 样本 #1.png")
        try fixturePNG().write(to: url)
        let entry = try replay([fileItem(url)])
        XCTAssertEqual(entry.symbolName, "photo")
        XCTAssertEqual(entry.title, url.lastPathComponent)
        XCTAssertNil(board.string(forType: .string))
        XCTAssertNil(board.string(forType: .fileURL))
        let types = try XCTUnwrap(board.pasteboardItems?.first?.types)
        XCTAssertTrue(types.contains(.png) || types.contains(.tiff))
        try assertImagePixels()
        assertRichTextAttachment()

        XCTAssertTrue(history.copyToPasteboard(entry, forFinder: true))
        let finderURL = try XCTUnwrap(board.string(forType: .fileURL).flatMap(URL.init(string:)))
        XCTAssertEqual(try Data(contentsOf: finderURL), try fixturePNG())
    }

    func testFileReferenceWithNumericIDSurvivesRestartAndSourceDeletion() throws {
        let url = directory.appendingPathComponent("图片 #1.png")
        try fixturePNG().write(to: url)
        let ref = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue())
        let rawReference = CFURLGetString(ref) as String
        XCTAssertTrue(rawReference.hasPrefix("file:///.file/id="))
        let item = NSPasteboardItem()
        item.setString(rawReference, forType: .fileURL)
        item.setString(url.lastPathComponent, forType: .string)
        let entry = try replay([item])
        let deadline = Date().addingTimeInterval(3)
        while history.entries.first?.items.first?.contains(where: { $0.type == "public.png" }) != true,
              Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(history.entries.first?.symbolName, "photo")
        XCTAssertTrue(history.entries.first?.items.first?.contains { $0.type == "public.png" } == true)
        try FileManager.default.removeItem(at: url)
        history.stop()
        history = ClipboardHistory(pasteboard: board, directory: directory.appendingPathComponent("History"))
        let loaded = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(loaded.id, entry.id)
        XCTAssertEqual(loaded.title, "图片 #1.png")
        XCTAssertEqual(ClipboardImage.fileName(loaded.items[0]), "图片 #1.png")
        XCTAssertTrue(history.copyToPasteboard(loaded))
        XCTAssertNil(board.string(forType: .fileURL))
        try assertImagePixels()
    }

    func testOrdinaryFileAndMixedFinderSelectionKeepFileURLs() throws {
        let document = directory.appendingPathComponent("notes.txt")
        try Data("test".utf8).write(to: document)
        let docEntry = try replay([fileItem(document)])
        XCTAssertNotEqual(docEntry.symbolName, "photo")
        XCTAssertEqual(board.string(forType: .fileURL), document.absoluteString)

        let image = directory.appendingPathComponent("image.png")
        try fixturePNG().write(to: image)
        _ = try replay([fileItem(image), fileItem(document)])
        let restored = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(restored.compactMap { $0.string(forType: .fileURL) },
                       [image.absoluteString, document.absoluteString])
    }

    func testPlainTextContainingExistingImagePathStaysText() throws {
        let image = directory.appendingPathComponent("文字.png")
        try fixturePNG().write(to: image)
        let text = NSPasteboardItem()
        text.setString(image.path, forType: .string)
        let entry = try replay([text])
        XCTAssertNotEqual(entry.symbolName, "photo")
        XCTAssertEqual(board.string(forType: .string), image.path)
        XCTAssertNil(board.data(forType: .png))
    }

    func testCaptionDoesNotBecomeFilenameAndTypedURLNameSurvivesReload() throws {
        let captioned = NSPasteboardItem()
        captioned.setData(try fixturePNG(), forType: .png)
        captioned.setString("这是正文中的图片说明", forType: .string)
        let anonymous = try replay([captioned])
        XCTAssertEqual(anonymous.title, L("图片"))
        XCTAssertTrue(anonymous.subtitle.contains("3 × 2"))

        let labeled = NSPasteboardItem()
        labeled.setData(try fixturePNG(), forType: .png)
        labeled.setString("这是一段说明", forType: .string)
        labeled.setString("产品 #2.PNG", forType: ClipboardImage.urlNameType)
        let named = try replay([labeled])
        XCTAssertEqual(named.title, "产品 #2.PNG")
        XCTAssertNil(board.string(forType: ClipboardImage.urlNameType))
        history.stop()
        let restored = ClipboardHistory(pasteboard: board, directory: directory.appendingPathComponent("History"))
        XCTAssertEqual(restored.entries.first?.title, "产品 #2.PNG")
    }

    func testOldBitmapWithOnlyFinderInodeRecoversAndPersistsItsName() throws {
        let url = directory.appendingPathComponent("旧快照 #1.png")
        let pixels = try fixturePNG()
        try pixels.write(to: url)
        let cfRef = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue())
        let reference = CFURLGetString(cfRef) as String
        let id = UUID()
        let legacy: [String: Any] = [
            "id": id.uuidString, "date": Date(), "title": "图片", "subtitle": "3 × 2", "symbolName": "photo",
            "items": [[["type": "public.png", "data": pixels],
                       ["type": "public.file-url", "data": Data(reference.utf8)]]]
        ]
        let store = directory.appendingPathComponent("OldSnapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        try plist.write(to: store.appendingPathComponent(id.uuidString + ".plist"))
        let restored = ClipboardHistory(pasteboard: board, directory: store)
        let deadline = Date().addingTimeInterval(2)
        while restored.entries.first?.title != url.lastPathComponent, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertEqual(restored.entries.first?.title, url.lastPathComponent)
        restored.stop()
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(ClipboardHistory(pasteboard: board, directory: store).entries.first?.title, "旧快照 #1.png")
    }

    func testOversizedImageFileStillProvidesSmallFileThumbnail() throws {
        let url = directory.appendingPathComponent("大文件.png")
        // Padding after PNG's IEND preserves the image and puts its file beyond
        // the history byte limit without requiring large decoded pixel storage.
        var bytes = try fixturePNG()
        bytes.append(Data(repeating: 0, count: ClipboardHistory.singleByteLimit))
        try bytes.write(to: url)
        let formats = [ClipboardEntry.Representation(type: NSPasteboard.PasteboardType.fileURL.rawValue,
                                                     data: url.dataRepresentation)]
        XCTAssertNil(ClipboardImage.snapshotFile([formats]))
        let thumbnail = try XCTUnwrap(ClipboardImage.fileThumbnail(formats))
        XCTAssertEqual(thumbnail.width, 3)
        XCTAssertEqual(thumbnail.height, 2)
        let text = ClipboardEntry.Representation(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(url.path.utf8))
        XCTAssertNil(ClipboardImage.fileThumbnail([text]))
    }

    func testLegacySavedFinderReferenceStillResolvesSourceImage() throws {
        let url = directory.appendingPathComponent("旧 记录.png")
        try fixturePNG().write(to: url)
        let ref = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue())
        let rawReference = CFURLGetString(ref) as String
        let id = UUID()
        let fileRepresentation: [String: Any] = ["type": "public.file-url", "data": Data(rawReference.utf8)]
        let nameRepresentation: [String: Any] = ["type": "public.utf8-plain-text", "data": Data(url.lastPathComponent.utf8)]
        let legacy: [String: Any] = [
            "id": id.uuidString, "date": Date(), "title": url.lastPathComponent, "subtitle": "文件",
            "symbolName": "doc", "items": [[fileRepresentation, nameRepresentation]]
        ]
        let store = directory.appendingPathComponent("LegacyHistory", isDirectory: true)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        try data.write(to: store.appendingPathComponent(id.uuidString + ".plist"))
        let restored = ClipboardHistory(pasteboard: board, directory: store)
        defer { restored.stop() }
        let entry = try XCTUnwrap(restored.entries.first)
        XCTAssertEqual(entry.id, id)
        XCTAssertEqual(entry.title, "旧 记录.png")
        XCTAssertTrue(restored.copyToPasteboard(entry))
        XCTAssertNil(board.string(forType: .string))
        XCTAssertNil(board.string(forType: .fileURL))
        try assertImagePixels()
    }
}
