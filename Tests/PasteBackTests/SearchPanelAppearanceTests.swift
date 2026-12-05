import AppKit
import XCTest
@testable import PasteBack

final class SearchPanelAppearanceTests: XCTestCase {
    private func firstView<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        root.subviews.lazy.compactMap { $0 as? T ?? self.firstView(type, in: $0) }.first
    }

    func testChangingGlassKeepsSearchContentFocusAndSelectionIntact() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let entry = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("测试结果".utf8))]])
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { panel.hide() }
        panel.show()
        panel.update(results: [.init(entry: entry, detail: "结果说明")], isIndexing: false)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let glass = try XCTUnwrap(firstView(HistoryGlassBackground.self, in: root))
        let field = try XCTUnwrap(firstView(NSSearchField.self, in: root))
        let table = try XCTUnwrap(firstView(NSTableView.self, in: root))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("测试", replacementRange: NSRange(location: 0, length: 0))
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let label = try XCTUnwrap(cell.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == entry.title })
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        for frosted in [true, false, true] {
            panel.setFrostedGlass(frosted)
            let material = try XCTUnwrap(glass.subviews.first { $0.identifier?.rawValue == "history-material" })
            if frosted {
                let effect = try XCTUnwrap(material as? NSVisualEffectView)
                XCTAssertEqual(effect.material, .sidebar)
                XCTAssertEqual(effect.blendingMode, .behindWindow)
            } else if #available(macOS 26, *), let glassType = NSClassFromString("NSGlassEffectView") {
                XCTAssertTrue(material.isKind(of: glassType))
            } else {
                XCTAssertEqual((material as? NSVisualEffectView)?.material, .popover)
            }
            for value in [0, 65, 100] {
                panel.setGlassTransparency(value)
                let backing = try XCTUnwrap(glass.subviews.first { $0.identifier?.rawValue == "history-backing" })
                XCTAssertEqual(backing.alphaValue, reduced ? 1 : 1 - CGFloat(value) / 100, accuracy: 0.001)
                XCTAssertEqual(field.stringValue, "测试")
                XCTAssertTrue(window.firstResponder === editor)
                XCTAssertEqual(table.selectedRow, 0)
                XCTAssertFalse(label.isDescendant(of: glass))
                XCTAssertFalse(label.isHiddenOrHasHiddenAncestor)
                var ancestor: NSView? = label
                while let view = ancestor {
                    XCTAssertEqual(view.alphaValue, 1, accuracy: 0.001)
                    ancestor = view.superview
                }
            }
        }
    }

    func testResultReloadsRetileMixedRowHeightsAndKeepSelectedEntryInView() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let entries = (0..<12).map { index -> ClipboardEntry in
            let format: ClipboardEntry.Representation = index.isMultiple(of: 2)
                ? .init(type: NSPasteboard.PasteboardType.png.rawValue, data: png, sourceFilename: "样图-\(index).png")
                : .init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("文字-\(index)".utf8))
            return ClipboardEntry(items: [[format]])
        }
        let panel = SearchPanel(onQuery: { _ in }, onSubmit: { _ in }, onCancel: {})
        defer { panel.hide() }
        panel.show()
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let table = try XCTUnwrap(firstView(NSTableView.self, in: root))
        XCTAssertEqual(entries.first?.symbolName, "photo")
        for order in [entries, Array(entries.reversed()), entries] {
            panel.update(results: order.map { .init(entry: $0, detail: $0.subtitle) }, isIndexing: false)
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(table.numberOfRows, order.count)
            for (row, entry) in order.enumerated() {
                XCTAssertEqual(table.rect(ofRow: row).height, entry.symbolName == "photo" ? 122 : 52)
            }
            let selected = table.selectedRow
            XCTAssertGreaterThanOrEqual(selected, 0)
            guard order.indices.contains(selected) else { return }
            XCTAssertEqual(order[selected].id, entries[0].id)
            XCTAssertTrue(NSLocationInRange(selected, table.rows(in: table.visibleRect)))
        }
        panel.update(results: [], isIndexing: false)
        XCTAssertEqual(table.numberOfRows, 0)
        XCTAssertEqual(table.selectedRow, -1)
        panel.update(results: [.init(entry: entries[1], detail: "")], isIndexing: false)
        XCTAssertEqual(table.rect(ofRow: 0).height, 52)
        XCTAssertEqual(table.selectedRow, 0)
    }
}
