import AppKit
import XCTest
@testable import PasteBack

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
        XCTAssertEqual(entry.title, L("图片"))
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

    func testLegacyEntryCanBeFavoritedAndRecopiedWithOriginalID() throws {
        copy("legacy")
        let id = try XCTUnwrap(history.entries.first?.id)
        history.stop()
        let file = directory.appendingPathComponent(id.uuidString + ".plist")
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file),
            options: [], format: nil) as? [String: Any])
        plist.removeValue(forKey: "isFavorite")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)

        history = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(history.entries.first?.isFavorite, false)
        history.toggleFavorite(id)
        copy("another")
        copy("legacy")
        XCTAssertEqual(history.entries.count, 2)
        XCTAssertEqual(history.entries.first?.id, id)
        XCTAssertEqual(history.entries.first?.isFavorite, true)
        history.stop()
        history = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(history.entries.first?.id, id)
        XCTAssertEqual(history.entries.first?.isFavorite, true)
        history.toggleFavorite(id)
        history.stop()
        XCTAssertEqual(ClipboardHistory(pasteboard: board, directory: directory).entries.first?.isFavorite, false)
    }

    func testFavoritesSurviveOrdinaryCountLimitAcrossRestarts() throws {
        copy("favorite")
        let id = try XCTUnwrap(history.entries.first?.id)
        history.toggleFavorite(id)
        for i in 0...ClipboardHistory.entryLimit { copy("ordinary \(i)") }
        let expected = history.entries.map(\.id)
        XCTAssertEqual(expected.count, ClipboardHistory.entryLimit + 1)
        XCTAssertEqual(expected.last, id)
        XCTAssertFalse(history.entries.contains { $0.title == "ordinary 0" })
        history.stop()
        history = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(history.entries.map(\.id), expected)
        XCTAssertEqual(history.entries.last?.isFavorite, true)
        history.toggleFavorite(id)
        XCTAssertEqual(history.entries.count, ClipboardHistory.entryLimit)
        XCTAssertFalse(history.entries.contains { $0.id == id })
        history.stop()
        XCTAssertEqual(ClipboardHistory(pasteboard: board, directory: directory).entries.map(\.id), Array(expected.dropLast()))
    }

    func testFavoriteBytesDoNotConsumeOrdinaryStorageBudget() throws {
        let capacity = ClipboardHistory.totalByteLimit / ClipboardHistory.singleByteLimit
        var ids: [UUID] = []
        for i in 0..<(capacity + 2) {
            board.clearContents()
            let data = Data(repeating: UInt8(65 + i), count: ClipboardHistory.singleByteLimit)
            XCTAssertTrue(board.setData(data, forType: .string))
            history.refresh()
            let id = try XCTUnwrap(history.entries.first?.id)
            ids.append(id)
            if i == 0 { history.toggleFavorite(id) }
        }
        let expected = Array(ids.suffix(capacity).reversed()) + [ids[0]]
        XCTAssertEqual(history.entries.map(\.id), expected)
        history.stop()
        let loaded = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(loaded.entries.map(\.id), expected)
        XCTAssertEqual(loaded.entries.last?.isFavorite, true)
    }

    func testRestoreTrimsByCopyDateAndKeepsOldestFavorite() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var ids: [UUID] = []
        for i in (0..<(ClipboardHistory.entryLimit + 3)).reversed() {
            let entry = ClipboardEntry(items: [[.init(type: "public.utf8-plain-text", data: Data("item \(i)".utf8))]],
                date: Date(timeIntervalSince1970: TimeInterval(i)), isFavorite: i == 0)
            let file = directory.appendingPathComponent(entry.id.uuidString + ".plist")
            try encoder.encode(entry).write(to: file)
            ids.append(entry.id)
        }
        let loaded = ClipboardHistory(pasteboard: board, directory: directory)
        let expected = Array(ids.prefix(ClipboardHistory.entryLimit)) + [try XCTUnwrap(ids.last)]
        XCTAssertEqual(loaded.entries.map(\.id), expected)
        XCTAssertEqual(loaded.entries.last?.isFavorite, true)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(remaining.count, expected.count)
        loaded.clear()
        XCTAssertTrue(ClipboardHistory(pasteboard: board, directory: directory).entries.isEmpty)
    }

    private func copyImageFile() throws -> ClipboardEntry {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("sample.png")
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBk0AAAAASUVORK5CYII="))
        try png.write(to: path)
        copy(path.absoluteString, as: .fileURL)
        return try XCTUnwrap(history.entries.first)
    }

    func testFavoriteSurvivesPendingImageEnrichmentAndRestart() throws {
        let entry = try copyImageFile()
        history.toggleFavorite(entry.id)
        let prepared = expectation(description: "image snapshot complete")
        history.preparePaste(entry, forFinder: false) { _ in prepared.fulfill() }
        wait(for: [prepared], timeout: 3)
        let updated = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(updated.id, entry.id)
        XCTAssertTrue(updated.isFavorite)
        XCTAssertTrue(updated.items[0].contains { $0.type == "public.png" })
        history.stop()
        XCTAssertEqual(ClipboardHistory(pasteboard: board, directory: directory).entries.first?.isFavorite, true)
    }

    func testDeletingFavoriteCancelsPendingPasteAndEnrichment() throws {
        copy("keep")
        let retained = try XCTUnwrap(history.entries.first?.id)
        let entry = try copyImageFile()
        history.toggleFavorite(entry.id)
        let prepared = expectation(description: "deleted paste discarded")
        history.preparePaste(entry, forFinder: false) { items in
            XCTAssertTrue(items.isEmpty)
            prepared.fulfill()
        }
        let change = board.changeCount
        history.delete(entry.id)
        wait(for: [prepared], timeout: 3)
        history.refresh()
        XCTAssertEqual(board.changeCount, change)
        XCTAssertEqual(history.entries.map(\.id), [retained])
        XCTAssertEqual(ClipboardHistory(pasteboard: board, directory: directory).entries.map(\.id), [retained])
    }

    func testDeletionFromChangeCallbackCannotBeUndoneByQueuedWrite() {
        history.onEntriesChanged = { [weak history] entries in
            if let first = entries.first { history?.delete(first.id) }
        }
        copy("delete immediately")
        history.stop()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(ClipboardHistory(pasteboard: board, directory: directory).entries.isEmpty)
    }
}

final class ClipboardEntryLocalizationTests: XCTestCase {
    func testLegacyFavoriteAndRealNamesFollowTheirOwnLanguage() throws {
        let previous = AppLanguage.selected
        defer { AppLanguage.selected = previous }
        AppLanguage.selected = .simplified

        let id = UUID(), date = Date(timeIntervalSince1970: 1234)
        let fileData = ["文件", "B"].map { Data(URL(fileURLWithPath: "/example/" + $0).absoluteString.utf8) }
        let legacy: [String: Any] = [
            "id": id.uuidString, "date": date, "isFavorite": true, "symbolName": "doc.on.doc",
            "title": "文件 等 2 个文件", "subtitle": "2 个文件",
            "items": fileData.map { [["type": "public.file-url", "data": $0]] },
            "source": ["bundleIdentifier": "org.example.test", "displayName": "图片", "attribution": "declared"]
        ]
        let original = try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0)
        let favorite = try PropertyListDecoder().decode(ClipboardEntry.self, from: original)
        let literal = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue,
                                                      data: Data("空白文本".utf8))]])
        let blank = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("  ".utf8))]])
        let pdf = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.pdf.rawValue, data: Data(count: 12))]])
        XCTAssertEqual(favorite.title, "文件 等 2 个文件")
        XCTAssertEqual(blank.title, literal.title)

        AppLanguage.selected = .english
        XCTAssertEqual(favorite.title, "文件 and others (2 files)")
        XCTAssertEqual(favorite.subtitle, "2 files")
        XCTAssertEqual(favorite.source?.displayName, "图片")
        XCTAssertEqual(favorite.id, id)
        XCTAssertEqual(favorite.date, date)
        XCTAssertTrue(favorite.isFavorite)
        XCTAssertEqual(favorite.items.compactMap { $0.first?.data }, fileData)
        XCTAssertEqual(blank.title, "Blank text")
        XCTAssertEqual(literal.title, "空白文本")
        XCTAssertEqual(pdf.title, "PDF document")
        XCTAssertEqual(pdf.subtitle, Int64(12).formatted(.byteCount(style: .file).locale(Locale(identifier: "en"))))

        AppLanguage.selected = .traditional
        XCTAssertEqual(favorite.title, "文件 等 2 個檔案")
        XCTAssertEqual(blank.title, "空白文字")
        XCTAssertEqual(literal.title, "空白文本")
        XCTAssertEqual(pdf.title, "PDF 文件")
    }
}
