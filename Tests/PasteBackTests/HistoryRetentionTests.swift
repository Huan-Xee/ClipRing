import AppKit
import XCTest
@testable import PasteBack

final class HistoryRetentionTests: XCTestCase {
    private var board: NSPasteboard!
    private var directory: URL!
    private var history: ClipboardHistory!
    private let notifications = NotificationCenter()
    private var now: TimeInterval = 100_000
    private var duration: TimeInterval? = 600

    override func setUpWithError() throws {
        board = NSPasteboard.withUniqueName()
        board.clearContents()
        guard board.setString("untouched", forType: .string) else { throw XCTSkip("An isolated pasteboard is required.") }
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        history = openHistory()
        history.start()
    }

    override func tearDownWithError() throws {
        history?.stop()
        board?.releaseGlobally()
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func openHistory() -> ClipboardHistory {
        ClipboardHistory(pasteboard: board, directory: directory, activationNotifications: notifications,
                         sampleTime: { [unowned self] in now }, retentionDuration: { [unowned self] in duration })
    }

    private func write(_ text: String) throws -> ClipboardEntry {
        board.clearContents()
        XCTAssertTrue(board.setString(text, forType: .string))
        history.refresh()
        return try XCTUnwrap(history.entries.first)
    }

    private func recordFile(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString + ".plist")
    }

    func testIdleHistoryExpiresAtDeadlineWithoutChangingClipboard() throws {
        let record = try write("still on the pasteboard")
        let count = board.changeCount
        now += 599.99
        history.refresh()
        XCTAssertEqual(history.entries.map(\.id), [record.id])
        let expired = expectation(description: "regular idle poll reaches expiry even without a new owner")
        history.onEntriesChanged = { if $0.isEmpty { expired.fulfill() } }
        now = record.date.timeIntervalSinceReferenceDate + 600
        wait(for: [expired], timeout: 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordFile(record.id).path))
        XCTAssertEqual(board.changeCount, count)
        XCTAssertEqual(board.string(forType: .string), "still on the pasteboard")
        XCTAssertFalse(history.copyToPasteboard(record))
    }

    func testShorteningChangingToUnlimitedAndReinstatingApplyImmediately() throws {
        let old = try write("older")
        now += 120
        let recent = try write("newer")
        let notifications = expectation(description: "observers receive the reduced list")
        history.onEntriesChanged = { entries in
            if entries.map(\.id) == [recent.id] { notifications.fulfill() }
        }
        duration = 60
        history.applyRetentionPolicy()
        wait(for: [notifications], timeout: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordFile(old.id).path))
        duration = nil
        history.applyRetentionPolicy()
        now += 100_000
        history.refresh()
        XCTAssertEqual(history.entries.map(\.id), [recent.id])
        duration = 60
        history.applyRetentionPolicy()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(openHistory().entries.isEmpty)
    }

    func testRecopyExtendsFromNewestCopyAndPasteDoesNotExtendIt() throws {
        let original = try write("renew")
        now += 599
        let renewed = try write("renew")
        XCTAssertEqual(renewed.id, original.id)
        XCTAssertEqual(renewed.date.timeIntervalSince(original.date), 599)
        now += 599
        history.refresh()
        XCTAssertEqual(history.entries.map(\.id), [original.id])
        XCTAssertTrue(history.copyToPasteboard(original))
        now += 1
        history.refresh()
        XCTAssertTrue(history.entries.isEmpty)
        XCTAssertTrue(openHistory().entries.isEmpty)
    }

    func testFavoriteSurvivesRestartAndUnfavoritingExpiredCopyRemovesIt() throws {
        let saved = try write("keep")
        history.toggleFavorite(saved.id)
        let ordinary = try write("expire")
        now += 601
        history.stop()
        history = openHistory()
        XCTAssertEqual(history.entries.map(\.id), [saved.id])
        XCTAssertEqual(history.entries.first?.isFavorite, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordFile(ordinary.id).path))
        history.toggleFavorite(saved.id)
        XCTAssertTrue(history.entries.isEmpty)
        history.stop()
        duration = nil
        XCTAssertTrue(openHistory().entries.isEmpty)
    }

    func testLegacyEntriesKeepOriginalDateWhenPolicyIsUnlimited() throws {
        let id = UUID()
        let date = Date(timeIntervalSince1970: 10)
        let legacy: [String: Any] = ["id": id.uuidString, "date": date, "title": "old", "subtitle": "文本",
            "symbolName": "text.alignleft", "items": [[["type": NSPasteboard.PasteboardType.string.rawValue,
                                                       "data": Data("old".utf8)]]]]
        try PropertyListSerialization.data(fromPropertyList: legacy, format: .binary, options: 0).write(to: recordFile(id))
        duration = nil
        history.stop()
        history = openHistory()
        let restored = try XCTUnwrap(history.entries.first)
        XCTAssertEqual(restored.id, id)
        XCTAssertEqual(restored.date, date)
        XCTAssertNil(restored.source)
        XCTAssertFalse(restored.isFavorite)
        history.stop()
        duration = 600
        XCTAssertTrue(openHistory().entries.isEmpty)
    }

    func testWakeAndActivationExpireBeforeNextPoll() throws {
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didActivateApplicationNotification] {
            let record = try write(name.rawValue)
            now += 600
            notifications.post(name: name, object: nil)
            XCTAssertTrue(history.entries.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: recordFile(record.id).path))
        }
    }

    func testPasteRejectsExpirationAtStartAndAtAsyncCompletion() throws {
        let record = try write("pending")
        let finished = expectation(description: "pending buffers cannot outlive their entry")
        history.preparePaste(record, forFinder: false) { items in
            XCTAssertTrue(items.isEmpty)
            finished.fulfill()
        }
        now += 600
        wait(for: [finished], timeout: 2)
        XCTAssertTrue(history.entries.isEmpty)
        let next = try write("also stale")
        now += 600
        var rejected = false
        history.preparePaste(next, forFinder: false) { items in rejected = items.isEmpty }
        XCTAssertTrue(rejected)
        XCTAssertEqual(board.string(forType: .string), "also stale")
    }

    func testPendingPasteUsesLatestCopyForSurvivingUUID() throws {
        let url = directory.appendingPathComponent("same.txt")
        func copyFile(named name: String) throws -> ClipboardEntry {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setString(name, forType: .string)
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            history.refresh()
            return try XCTUnwrap(history.entries.first)
        }
        let old = try copyFile(named: "first")
        now += 5
        XCTAssertEqual(try copyFile(named: "second").id, old.id)
        let done = expectation(description: "original UUID resolves to current representation")
        history.preparePaste(old, forFinder: false) { items in
            let plain = items.first?.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }
            XCTAssertEqual(plain.flatMap { String(data: $0.data, encoding: .utf8) }, "third")
            done.fulfill()
        }
        now += 5
        XCTAssertEqual(try copyFile(named: "third").id, old.id)
        wait(for: [done], timeout: 2)
    }

    func testPendingImageEnrichmentCannotRecreateAnExpiredRecord() throws {
        let path = directory.appendingPathComponent("fixture.png")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBk0AAAAASUVORK5CYII="))
        try png.write(to: path)
        board.clearContents()
        XCTAssertTrue(board.setString(path.absoluteString, forType: .fileURL))
        history.refresh()
        let entry = try XCTUnwrap(history.entries.first)
        let finished = expectation(description: "queued image work drained")
        history.preparePaste(entry, forFinder: false) { items in
            XCTAssertTrue(items.isEmpty)
            finished.fulfill()
        }
        now += 600
        history.applyRetentionPolicy()
        wait(for: [finished], timeout: 2)
        history.stop()
        duration = nil
        XCTAssertTrue(openHistory().entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recordFile(entry.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
    }
}
