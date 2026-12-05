import AppKit
import XCTest
@testable import ClipRing

final class SearchFilterTests: XCTestCase {
    private func view<T: NSView>(_ type: T.Type, in root: NSView, identifier: String? = nil) -> T? {
        if let match = root as? T, identifier == nil || match.identifier?.rawValue == identifier { return match }
        return root.subviews.lazy.compactMap { self.view(type, in: $0, identifier: identifier) }.first
    }

    func testTypeSourceFavoritesAndSearchCombineWithoutLosingFilterChoices() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("Requires a macOS window session.") }
        let finder = ClipboardSource(bundleIdentifier: "com.apple.finder", displayName: "Finder", attribution: .inferred)
        let notes = ClipboardSource(bundleIdentifier: "com.apple.Notes", displayName: "备忘录", attribution: .declared)
        func file(_ name: String) -> [[ClipboardEntry.Representation]] {
            [[.init(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: URL(fileURLWithPath: "/tmp/" + name).dataRepresentation)]]
        }
        let document = ClipboardEntry(items: file("会议.pdf"), isFavorite: true, source: finder)
        let image = ClipboardEntry(items: file("截图.png"), source: finder)
        let sameType = ClipboardEntry(items: file("另一份.pdf"), source: finder)
        let note = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("会议".utf8))]], source: notes)
        let legacy = ClipboardEntry(items: note.items)
        let history = [document, image, note, legacy, sameType]
        func hits(_ entries: [ClipboardEntry]) -> [ClipboardSearchResult] { entries.map { .init(entry: $0, detail: $0.subtitle) } }
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { panel.hide() }
        panel.show()
        panel.update(results: hits(history), isIndexing: false, allEntries: history)
        let root = try XCTUnwrap(NSApp.windows.first { $0.title == "搜索剪贴板历史" && $0.isVisible }?.contentView)
        let kinds = try XCTUnwrap(view(NSPopUpButton.self, in: root, identifier: "historyTypeFilter"))
        let sources = try XCTUnwrap(view(NSPopUpButton.self, in: root, identifier: "historySourceFilter"))
        let scopes = try XCTUnwrap(view(NSSegmentedControl.self, in: root))
        let table = try XCTUnwrap(view(NSTableView.self, in: root))
        func choose(_ popup: NSPopUpButton, _ title: String) {
            popup.selectItem(withTitle: title)
            XCTAssertEqual(popup.selectedItem?.title, title)
            XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
        }
        choose(sources, "Finder")
        XCTAssertEqual(table.numberOfRows, 3)
        choose(kinds, "图片")
        XCTAssertEqual(table.numberOfRows, 1)
        choose(kinds, "文件")
        XCTAssertEqual(table.numberOfRows, 2)
        scopes.selectedSegment = 1
        XCTAssertTrue(scopes.sendAction(scopes.action, to: scopes.target))
        XCTAssertEqual(table.numberOfRows, 1)
        panel.update(results: hits([image, note]), isIndexing: true, allEntries: history)
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertEqual(sources.selectedItem?.title, "Finder")
        XCTAssertNotNil(sources.item(withTitle: "备忘录"))
        panel.update(results: hits([document, note]), isIndexing: false, allEntries: history)
        XCTAssertEqual(table.numberOfRows, 1)
        scopes.selectedSegment = 0
        XCTAssertTrue(scopes.sendAction(scopes.action, to: scopes.target))
        choose(kinds, "文字")
        choose(sources, "备忘录")
        XCTAssertEqual(table.numberOfRows, 1)
        choose(sources, "来源未知")
        panel.update(results: hits(history), isIndexing: false, allEntries: history)
        XCTAssertEqual(table.numberOfRows, 1)
        panel.update(results: hits([note]), isIndexing: false, allEntries: [note])
        XCTAssertEqual(sources.selectedItem?.title, "来源未知")
        XCTAssertEqual(table.numberOfRows, 0)
        panel.hide()
        panel.show()
        panel.update(results: hits([note]), isIndexing: false, allEntries: [note])
        XCTAssertEqual(kinds.selectedItem?.title, "全部类型")
        XCTAssertEqual(sources.selectedItem?.title, "全部来源")
        XCTAssertEqual(table.numberOfRows, 1)
    }
}
