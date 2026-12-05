import AppKit
import XCTest
@testable import PasteBack

final class ClipboardSourceTests: XCTestCase {
    private let marker = NSPasteboard.PasteboardType("org.nspasteboard.source")
    private let remote = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
    private let a = ClipboardSource(bundleIdentifier: "org.test.source-a", displayName: "App A", attribution: .inferred)
    private let b = ClipboardSource(bundleIdentifier: "org.test.source-b", displayName: "App B", attribution: .inferred)
    private var board: NSPasteboard!
    private var folder: URL!
    private var history: ClipboardHistory!
    private let notifications = NotificationCenter()
    private var front: ClipboardSource?
    private var time: TimeInterval = 5

    override func setUpWithError() throws {
        board = NSPasteboard.withUniqueName()
        board.clearContents()
        guard board.setString("ready", forType: .string) else {
            throw XCTSkip("An isolated pasteboard is required.")
        }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        front = a
        history = makeHistory()
        history.start()
    }

    override func tearDownWithError() throws {
        history?.stop()
        board?.releaseGlobally()
        if let folder, FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
    }

    private func makeHistory() -> ClipboardHistory {
        ClipboardHistory(pasteboard: board, directory: folder, frontmost: { [weak self] in self?.front },
                         activationNotifications: notifications, sampleTime: { [weak self] in self?.time ?? 0 })
    }

    private func write(_ value: String, declared: String? = nil, remoteTransfer: Bool = false) throws -> ClipboardEntry {
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        if let declared { item.setString(declared, forType: marker) }
        if remoteTransfer { item.setData(Data(), forType: remote) }
        return try capture([item])
    }

    private func capture(_ items: [NSPasteboardItem]) throws -> ClipboardEntry {
        time += 0.1
        board.clearContents()
        XCTAssertTrue(board.writeObjects(items))
        history.refresh()
        return try XCTUnwrap(history.entries.first)
    }

    func testDeclaredSourceWinsOverFrontmostAndRestoringKeepsTheSameRecord() throws {
        let declared = try write("example", declared: b.bundleIdentifier)
        XCTAssertEqual(declared.source?.bundleIdentifier, b.bundleIdentifier)
        XCTAssertEqual(declared.source?.attribution, .declared)
        XCTAssertFalse(declared.items[0].contains { $0.type == marker.rawValue })
        XCTAssertTrue(history.copyToPasteboard(declared))
        history.refresh()
        XCTAssertEqual(history.entries.count, 1)
        XCTAssertEqual(board.string(forType: .string), "example")
    }

    func testForegroundInferenceRequiresUninterruptedShortObservation() throws {
        XCTAssertEqual(try write("initial").source, a)
        front = b
        XCTAssertNil(try write("copy then switch").source)
        XCTAssertEqual(try write("stabled").source, b)
        // An away-and-back activation may leave the samplings' app IDs equal.
        notifications.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        XCTAssertNil(try write("returned before next poll").source)
        XCTAssertEqual(try write("now stable").source, b)
        time += 8
        XCTAssertNil(try write("after long pause").source)
        front = ClipboardSource(bundleIdentifier: "local.clipring.app", displayName: "PasteBack", attribution: .inferred)
        history.refresh()
        XCTAssertNil(try write("chooser frontmost").source)
    }

    func testExplicitUnknownRemoteAndAmbiguousMultipleDeclarationsStayUnknown() throws {
        XCTAssertNil(try write("explicitly unknown", declared: "").source)
        XCTAssertNil(try write("malformed", declared: "not an app ID with spaces").source)
        XCTAssertNil(try write("self declared", declared: "local.clipring.app").source)
        XCTAssertNil(try write("universal clipboard", remoteTransfer: true).source)
        let first = NSPasteboardItem()
        first.setString("body", forType: .string)
        first.setString(a.bundleIdentifier, forType: marker)
        let second = NSPasteboardItem()
        second.setString(b.bundleIdentifier, forType: marker)
        let conflict = try capture([first, second])
        XCTAssertNil(conflict.source)
        XCTAssertEqual(conflict.title, "body")
        XCTAssertEqual(conflict.items.count, 1)
    }

    func testRecopyUsesNewSourceButKeepsIDFavoriteAndDisplayNameAcrossRestart() throws {
        let first = try write("repeated", declared: a.bundleIdentifier)
        XCTAssertEqual(first.source?.displayName, "App A")
        history.toggleFavorite(first.id)
        front = b
        let second = try write("repeated", declared: b.bundleIdentifier)
        XCTAssertEqual(second.id, first.id)
        XCTAssertTrue(second.isFavorite)
        XCTAssertEqual(second.source, ClipboardSource(bundleIdentifier: b.bundleIdentifier, displayName: "App B", attribution: .declared))
        history.stop()
        let restored = try XCTUnwrap(makeHistory().entries.first)
        XCTAssertEqual(restored.source, second.source)
        XCTAssertTrue(restored.isFavorite)
        let unknown = try write("repeated", declared: "")
        XCTAssertEqual(unknown.id, first.id)
        XCTAssertNil(unknown.source)
    }

    func testLegacyFileRecordRestoresWithUnknownSourceAndNoFinderGuess() throws {
        let url = folder.appendingPathComponent("missing.pdf")
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString(a.bundleIdentifier, forType: marker)
        let captured = try capture([item])
        history.stop()
        let file = folder.appendingPathComponent(captured.id.uuidString + ".plist")
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        plist.removeValue(forKey: "source")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: file)
        let restored = try XCTUnwrap(makeHistory().entries.first)
        XCTAssertEqual(restored.contentKind, .file)
        XCTAssertNil(restored.source)
    }

    func testImageEnrichmentPreservesDeclaredSourceAndFavorite() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBk0AAAAASUVORK5CYII="))
        let url = folder.appendingPathComponent("source.png")
        try png.write(to: url)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString(a.bundleIdentifier, forType: marker)
        let captured = try capture([item])
        history.toggleFavorite(captured.id)
        let ready = expectation(description: "image snapshot and persistence queued")
        history.preparePaste(captured, forFinder: false) { _ in ready.fulfill() }
        wait(for: [ready], timeout: 3)
        history.stop()
        let stored = try XCTUnwrap(makeHistory().entries.first)
        XCTAssertEqual(stored.items[0].first?.data, png)
        XCTAssertEqual(stored.contentKind, .image)
        XCTAssertEqual(stored.source, captured.source)
        XCTAssertEqual(stored.source?.attribution, .declared)
        XCTAssertTrue(stored.isFavorite)
    }

    func testStableKindsForRichSelectionsURLsFilesImageSelectionsAndUnknownData() {
        typealias Format = ClipboardEntry.Representation
        let text = Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("plain".utf8))
        let link = Format(type: NSPasteboard.PasteboardType.URL.rawValue, data: Data("https://example.invalid".utf8))
        let pdf = Format(type: NSPasteboard.PasteboardType.pdf.rawValue, data: Data("pdf".utf8))
        let rich = Format(type: NSPasteboard.PasteboardType.rtf.rawValue, data: Data(#"{\rtf1\ansi sample}"#.utf8))
        let image = Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: Data("file:///tmp/example.png".utf8))
        let file = Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: Data("file:///tmp/example.md".utf8))
        XCTAssertEqual(ClipboardEntry(items: [[text]]).contentKind, .text)
        XCTAssertEqual(ClipboardEntry(items: [[link]]).contentKind, .text)
        XCTAssertEqual(ClipboardEntry(items: [[pdf, rich, text]]).contentKind, .text)
        XCTAssertEqual(ClipboardEntry(items: [[pdf, text]]).contentKind, .file)
        XCTAssertEqual(ClipboardEntry(items: [[image, text]]).contentKind, .image)
        XCTAssertEqual(ClipboardEntry(items: [[image], [file]]).contentKind, .file)
        XCTAssertEqual(ClipboardEntry(items: [[Format(type: "unknown", data: Data([1]))]]).contentKind, .other)
    }
}
