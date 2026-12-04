import AppKit
import XCTest
@testable import ClipRing

final class ClipboardHistoryTests: XCTestCase {
    private var board: NSPasteboard!
    private var directory: URL!
    private var history: ClipboardHistory!

    override func setUpWithError() throws {
        board = NSPasteboard.withUniqueName()
        board.clearContents()
        guard board.setString("availability check", forType: .string) else {
            throw XCTSkip("An active macOS pasteboard service is needed for isolated pasteboard tests.")
        }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        history = ClipboardHistory(pasteboard: board, directory: directory)
        history.start()
    }

    override func tearDownWithError() throws {
        history?.stop()
        board?.releaseGlobally()
        if let directory, FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    private func copy(_ text: String, as type: NSPasteboard.PasteboardType = .string) {
        board.clearContents()
        XCTAssertTrue(board.setString(text, forType: type))
        history.refresh()
    }

    func testRecordsDeduplicatesAndIgnoresItsOwnRestorations() throws {
        copy("第一行\n第二行")
        let first = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(first.title, "第一行 第二行")
        copy("另一个")
        copy("第一行\n第二行")
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.entries.first?.id, first.id)
        let old = history.entries[1]
        XCTAssertTrue(history.copyToPasteboard(old))
        history.refresh()
        XCTAssertEqual(board.string(forType: .string), "另一个")
        XCTAssertEqual(history.entries.map(\.id), [first.id, old.id])
    }

    func testSkipsWholeSensitiveMultiItemCopy() {
        let first = NSPasteboardItem()
        first.setString("plain", forType: .string)
        let privateItem = NSPasteboardItem()
        privateItem.setString("secret", forType: .string)
        privateItem.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([first, privateItem]))
        history.refresh()
        XCTAssertTrue(history.entries.isEmpty)
    }

    func testRichTextAndMultipleFileURLsRoundTrip() throws {
        let rich = NSPasteboardItem()
        let rtf = Data(#"{\rtf1\ansi Hi}"#.utf8)
        rich.setData(rtf, forType: .rtf)
        rich.setString("Hi", forType: .string)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([rich]))
        history.refresh()
        let richRecord = try XCTUnwrap(history.entries.first)
        let names = ["first.txt", "second.txt"]
        let urls = names.map { URL(fileURLWithPath: "/tmp/\($0)").absoluteString }
        let files = urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url, forType: .fileURL)
            return item
        }
        board.clearContents()
        XCTAssertTrue(board.writeObjects(files))
        history.refresh()
        let fileRecord = try XCTUnwrap(history.entries.first)
        XCTAssertTrue(history.copyToPasteboard(richRecord))
        XCTAssertEqual(board.data(forType: .rtf), rtf)
        XCTAssertEqual(board.string(forType: .string), "Hi")
        XCTAssertTrue(history.copyToPasteboard(fileRecord))
        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .fileURL) }, urls)
    }

    func testImageBytesSurvivePersistenceAndOversizedCopyIsSkipped() throws {
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBk0AAAAASUVORK5CYII="))
        board.clearContents()
        XCTAssertTrue(board.setData(png, forType: .png))
        history.refresh()
        history.stop()
        let loaded = ClipboardHistory(pasteboard: board, directory: directory)
        let entry = try XCTUnwrap(loaded.entries.first)
        XCTAssertEqual(entry.title, "图片")
        board.clearContents()
        XCTAssertTrue(board.setData(Data(repeating: 0x61, count: ClipboardHistory.singleByteLimit + 1),
                                    forType: .string))
        loaded.refresh()
        XCTAssertEqual(loaded.entries.map(\.id), [entry.id])
        XCTAssertTrue(loaded.copyToPasteboard(entry))
        XCTAssertEqual(board.data(forType: .png), png)
    }

    func testCapacityPersistsAndClearLeavesClipboardAlone() {
        for i in 0...ClipboardHistory.entryLimit { copy("item \(i)") }
        XCTAssertEqual(history.entries.count, ClipboardHistory.entryLimit)
        XCTAssertFalse(history.entries.contains { $0.title == "item 0" })
        history.stop()
        let loaded = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(loaded.entries.map(\.id), history.entries.map(\.id))
        loaded.clear()
        XCTAssertTrue(ClipboardHistory(pasteboard: board, directory: directory).entries.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "item \(ClipboardHistory.entryLimit)")
    }
}
