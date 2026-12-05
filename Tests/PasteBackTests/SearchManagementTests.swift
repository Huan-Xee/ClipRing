import AppKit
import XCTest
@testable import PasteBack

final class SearchManagementTests: XCTestCase {
    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.compactMap { $0 as? T } + view.subviews.flatMap { views(type, in: $0) }
    }

    private func key(_ code: UInt16, _ text: String, in window: NSWindow,
                     flags: NSEvent.ModifierFlags = [], repeated: Bool = false) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: repeated, keyCode: code)))
    }

    func testBrowsingActionsIgnoreRepeatsAndEditingKeepsBackspaceEvenAfterEmptyingQuery() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let entries = ["第一条", "第二条", "第三条"].map {
            ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data($0.utf8))]])
        }
        var saved: [UUID] = [], deleted: [UUID] = [], submitted: [UUID] = []
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { submitted.append($0.id) }, onCancel: {},
                                onToggleFavorite: { saved.append($0) }, onDelete: { deleted.append($0) })
        defer { panel.hide() }
        panel.show()
        panel.update(results: entries.map { .init(entry: $0, detail: "") }, isIndexing: false)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let content = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(views(NSSearchField.self, in: content).first)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        try key(1, "s", in: window)
        try key(1, "s", in: window, repeated: true)
        try key(51, "\u{7F}", in: window)
        try key(51, "\u{7F}", in: window, repeated: true)
        XCTAssertEqual(saved, [entries[0].id])
        XCTAssertEqual(deleted, [entries[0].id])
        XCTAssertEqual(field.stringValue, "")
        try key(0, "a", in: window)
        try key(1, "s", in: window)
        XCTAssertEqual(field.stringValue, "as")
        try key(51, "\u{7F}", in: window)
        try key(51, "\u{7F}", in: window)
        try key(126, "\u{F700}", in: window)
        try key(48, "\t", in: window)
        try key(1, "s", in: window)
        try key(49, " ", in: window)
        XCTAssertEqual(field.stringValue, "s ")
        for _ in 0..<4 { try key(51, "\u{7F}", in: window) }
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(deleted.count, 1)
        try key(125, "\u{F701}", in: window)
        try key(1, "s", in: window)
        XCTAssertEqual(saved.last, entries[2].id)
        try key(3, "f", in: window, flags: .command)
        try key(1, "s", in: window)
        XCTAssertEqual(field.stringValue, "s")
        try key(126, "\u{F700}", in: window)
        editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0), replacementRange: editor.selectedRange())
        XCTAssertTrue(editor.hasMarkedText())
        try key(51, "\u{7F}", in: window)
        XCTAssertEqual(deleted.count, 1)
        editor.unmarkText()
        try key(36, "\r", in: window)
        XCTAssertEqual(submitted, [entries[1].id])
    }

    func testExplicitPreviewFollowsSelectionAndDismissedImageStaysClosed() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main, screen.visibleFrame.width >= 800 else { throw XCTSkip("A wider display is required.") }
        let text = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("全文测试".utf8))]])
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let image = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.png.rawValue, data: png)]])
        let results = [text, image].map { ClipboardSearchResult(entry: $0, detail: "") }
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { panel.hide() }
        let bounds = screen.visibleFrame
        panel.show(anchoredTo: CGRect(x: bounds.minX, y: bounds.maxY - 180, width: 400, height: 160))
        panel.update(results: results, isIndexing: false)
        func visible(_ title: String) -> NSWindow? {
            NSApp.windows.first { $0.title == title && $0.isVisible }
        }
        func waitForWindow(_ title: String) throws -> NSWindow {
            let deadline = Date().addingTimeInterval(3)
            while visible(title) == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            return try XCTUnwrap(visible(title))
        }
        let window = try XCTUnwrap(visible(L("搜索剪贴板历史")))
        let content = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(views(NSSearchField.self, in: content).first)
        try key(49, " ", in: window)
        try key(49, " ", in: window, repeated: true)
        let fullText = try waitForWindow(L("全文预览"))
        XCTAssertFalse(fullText.canBecomeKey)
        XCTAssertTrue(window.firstResponder === field.currentEditor())
        try key(125, "\u{F701}", in: window)
        let photo = try waitForWindow(L("图片预览"))
        XCTAssertFalse(fullText.isVisible)
        try key(53, "\u{1B}", in: window)
        XCTAssertFalse(photo.isVisible)
        XCTAssertTrue(window.isVisible)
        panel.update(results: results, isIndexing: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.45))
        XCTAssertNil(visible(L("图片预览")))
        try key(49, " ", in: window)
        _ = try waitForWindow(L("图片预览"))
        try key(49, " ", in: window)
        XCTAssertNil(visible(L("图片预览")))
        try key(126, "\u{F700}", in: window)
        try key(49, " ", in: window)
        _ = try waitForWindow(L("全文预览"))
        panel.update(results: [], isIndexing: true)
        try key(53, "\u{1B}", in: window)
        XCTAssertTrue(window.isVisible)
        panel.update(results: [results[0]], isIndexing: false)
        try key(53, "\u{1B}", in: window)
        XCTAssertFalse(window.isVisible)
    }

    func testFramePreservesTopLeftAndClampsOnNegativeOriginScreen() {
        let screen = CGRect(x: -1400, y: -70, width: 1400, height: 840)
        let anchor = CGRect(x: -1200, y: 110, width: 470, height: 430)
        let frame = SearchPanel.frame(anchoredTo: anchor, in: screen)
        XCTAssertEqual(frame.minX, anchor.minX)
        XCTAssertEqual(frame.maxY, anchor.maxY)
        let edge = CGRect(x: -460, y: -70, width: 460, height: 160)
        let clamped = SearchPanel.frame(anchoredTo: edge, in: screen)
        XCTAssertEqual(clamped.maxX, screen.maxX)
        XCTAssertEqual(clamped.minY, screen.minY)
        XCTAssertTrue(screen.contains(clamped))
        let small = CGRect(x: 60, y: -20, width: 410, height: 280)
        XCTAssertEqual(SearchPanel.frame(anchoredTo: anchor, in: small), small)
    }

    func testFavoriteScopeDeletesNeighborsAndKeepsBackspaceForEditing() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("An active macOS display is required.") }
        var entries = (0..<4).map { index in
            ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue,
                                          data: Data("条目\(index)".utf8))]], isFavorite: index.isMultiple(of: 2))
        }
        let ids = entries.map(\.id)
        var deleted: [UUID] = [], toggled: [UUID] = [], submitted: [UUID] = []
        var panel: SearchPanel!
        func refresh() {
            panel.update(results: entries.map { .init(entry: $0, detail: $0.subtitle) }, isIndexing: false)
        }
        panel = SearchPanel(onQuery: { _ in refresh() }, onSubmit: { submitted.append($0.id) }, onCancel: {},
            onToggleFavorite: { id in
                toggled.append(id)
                guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
                let old = entries[i]
                entries[i] = ClipboardEntry(items: old.items, date: old.date, id: id, isFavorite: !old.isFavorite)
                refresh()
            }, onDelete: { id in deleted.append(id) })
        defer { panel.hide(); panel = nil }
        let bounds = screen.visibleFrame
        let anchor = CGRect(x: bounds.minX + 10, y: bounds.maxY - 190, width: 400, height: 160)
        panel.show(anchoredTo: anchor, selecting: ids[1])
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        XCTAssertEqual(window.frame, SearchPanel.frame(anchoredTo: anchor, in: bounds))
        let content = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(views(NSSearchField.self, in: content).first)
        let table = try XCTUnwrap(views(NSTableView.self, in: content).first)
        let scope = try XCTUnwrap(views(NSSegmentedControl.self, in: content).first)
        let buttons = views(NSButton.self, in: content)
        let favorite = try XCTUnwrap(buttons.first { $0.title == L("收藏") })
        let delete = try XCTUnwrap(buttons.first { $0.title == L("删除") })
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        XCTAssertEqual(table.selectedRow, 1)
        editor.insertText("xy", replacementRange: NSRange(location: 0, length: 0))
        try key(51, "\u{7F}", in: window)
        XCTAssertEqual(field.stringValue, "x")
        XCTAssertTrue(deleted.isEmpty)
        XCTAssertTrue(favorite.sendAction(favorite.action, to: favorite.target))
        XCTAssertEqual(toggled, [ids[1]])
        XCTAssertEqual(favorite.title, L("取消收藏"))
        scope.selectedSegment = 1
        XCTAssertTrue(scope.sendAction(scope.action, to: scope.target))
        XCTAssertEqual(table.numberOfRows, 3)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertTrue(favorite.sendAction(favorite.action, to: favorite.target))
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertEqual(table.selectedRow, 1)
        XCTAssertTrue(delete.sendAction(delete.action, to: delete.target))
        XCTAssertEqual(deleted, [ids[2]])
        refresh() // A late result still contains the just-deleted record.
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertTrue(delete.sendAction(delete.action, to: delete.target))
        XCTAssertEqual(deleted, [ids[2], ids[0]])
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertFalse(delete.isEnabled)
        try key(36, "\r", in: window)
        XCTAssertTrue(submitted.isEmpty)
        XCTAssertTrue(window.isVisible)
        scope.selectedSegment = 0
        XCTAssertTrue(scope.sendAction(scope.action, to: scope.target))
        XCTAssertTrue(window.firstResponder === field.currentEditor())
        try key(36, "\r", in: window)
        XCTAssertEqual(submitted, [ids[1]])
        XCTAssertFalse(window.isVisible)
    }

    func testSelectingImageShowsItsSidePreviewAndHidingSearchClosesItImmediately() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main, screen.visibleFrame.width >= 720 else { throw XCTSkip("A wider display is required.") }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let image = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.png.rawValue, data: bytes)]])
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { panel.hide() }
        let bounds = screen.visibleFrame
        panel.show(anchoredTo: CGRect(x: bounds.minX, y: bounds.maxY - 200, width: 420, height: 160))
        panel.update(results: [.init(entry: image, detail: "图片文字", highlightRegions: [CGRect(x: 0, y: 0, width: 0.5, height: 0.5)])],
                     isIndexing: false)
        let deadline = Date().addingTimeInterval(3)
        let visiblePreview = { NSApp.windows.first { $0.title == L("图片预览") && $0.isVisible } }
        while visiblePreview() == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let preview = try XCTUnwrap(visiblePreview())
        XCTAssertFalse(preview.canBecomeKey)
        panel.hide()
        XCTAssertFalse(preview.isVisible)
    }
}
