import AppKit
import ImageIO
import XCTest
@testable import PasteBack

final class FinderShortcutPasteTests: XCTestCase {
    private var board: NSPasteboard!
    private var root: URL!
    private var history: ClipboardHistory!
    private var finder: FinderImagePaste!
    private let caption = NSPasteboard.PasteboardType("com.example.chat-caption")

    override func setUpWithError() throws {
        board = NSPasteboard.withUniqueName()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        history = ClipboardHistory(pasteboard: board, directory: root.appendingPathComponent("history"))
        finder = FinderImagePaste(board: board, history: history, exportRoot: root.appendingPathComponent("export"))
    }

    override func tearDownWithError() throws {
        history.stop()
        board.releaseGlobally()
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func picture(_ i: Int) throws -> NSPasteboardItem {
        let raster = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 17, pixelsHigh: 13,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let item = NSPasteboardItem()
        item.setData(try XCTUnwrap(raster.representation(using: i == 0 ? .tiff : .png, properties: [:])), forType: i == 0 ? .tiff : .png)
        item.setString("聊天图\(i).png", forType: ClipboardImage.urlNameType)
        item.setString("fixture", forType: caption)
        return item
    }

    func testShortPasteProvidesFilesAndPreservesImageAndPrivateFlavor() throws {
        for count in 1...2 {
            let images = try (0..<count).map(picture)
            let originalPixels = try images.enumerated().map { i, item in try XCTUnwrap(item.data(forType: i == 0 ? .tiff : .png)) }
            board.clearContents()
            XCTAssertTrue(board.writeObjects(images))
            let replayed = expectation(description: "Finder receives paste")
            XCTAssertTrue(finder.handleIfNeeded(isCurrent: { true }, isEditing: { false }, paste: { replayed.fulfill() }))
            wait(for: [replayed], timeout: 5)
            let items = try XCTUnwrap(board.pasteboardItems)
            XCTAssertEqual(items.count, count)
            for (i, item) in items.enumerated() {
                let url = try XCTUnwrap(item.string(forType: .fileURL).flatMap(URL.init(string:)))
                XCTAssertEqual(url.lastPathComponent, "聊天图\(i).png")
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
                XCTAssertEqual(frame.width, 17)
                XCTAssertEqual(frame.height, 13)
                XCTAssertEqual(item.data(forType: i == 0 ? .tiff : .png), originalPixels[i])
                XCTAssertEqual(item.string(forType: caption), "fixture")
            }
        }
    }

    func testTextFieldPrivateContentAndChangesDuringPaste() throws {
        board.clearContents()
        board.setString("文字", forType: .string)
        XCTAssertFalse(finder.handleIfNeeded(isCurrent: { true }, isEditing: { false }, paste: { XCTFail() }))
        let privateItem = try picture(0)
        privateItem.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([privateItem]))
        XCTAssertFalse(finder.handleIfNeeded(isCurrent: { true }, isEditing: { false }, paste: { XCTFail() }))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([try picture(1)]))
        let text = expectation(description: "ordinary paste into Finder's text field")
        XCTAssertTrue(finder.handleIfNeeded(isCurrent: { true }, isEditing: { true }, paste: { text.fulfill() }))
        wait(for: [text], timeout: 2)
        XCTAssertNil(board.string(forType: .fileURL))
        let late = expectation(description: "avoid pasting after a new copy or focus change")
        late.isInverted = true
        XCTAssertTrue(finder.handleIfNeeded(isCurrent: { false }, isEditing: { false }, paste: { late.fulfill() }))
        XCTAssertTrue(finder.handleIfNeeded(isCurrent: { true }, isEditing: { false }, paste: { late.fulfill() }))
        board.clearContents()
        board.setString("新内容", forType: .string)
        wait(for: [late], timeout: 0.15)
        XCTAssertEqual(board.string(forType: .string), "新内容")
    }
}
