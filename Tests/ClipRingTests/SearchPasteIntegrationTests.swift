import AppKit
import CoreText
import XCTest
@testable import ClipRing

final class SearchPasteIntegrationTests: XCTestCase {
    /// The searchable words appear only in the raster. The pasteboard contains no text metadata for this entry.
    private func makeImage() throws -> Data {
        let width = 900, height = 240
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 64, weight: .semibold), .foregroundColor: NSColor.black
        ]
        for (line, baseline) in [("ORCHID 6249", 138), ("石油工程", 40)] {
            context.textPosition = CGPoint(x: 46, y: baseline)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        let bitmap = try XCTUnwrap(context.makeImage())
        return try XCTUnwrap(NSBitmapImageRep(cgImage: bitmap).representation(using: .png, properties: [:]))
    }

    private func firstSubview<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
        root.subviews.lazy.compactMap { $0 as? T ?? self.firstSubview(type, in: $0) }.first
    }

    func testSearchByImageTextThenReturnPastesImageAttachment() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS window session is required.") }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let png = try makeImage()
        guard board.setData(png, forType: .png) else { throw XCTSkip("A named pasteboard is required.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = ClipboardHistory(pasteboard: board, directory: directory)
        defer {
            history.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        history.refresh()
        let image = try XCTUnwrap(history.entries.first)
        board.clearContents()
        XCTAssertTrue(board.setString("Another entry", forType: .string))
        history.refresh()

        let index = ClipboardSearchIndex()
        index.update(history.entries)
        let deadline = Date().addingTimeInterval(45)
        while index.isIndexing, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertFalse(index.isIndexing)
        for term in ["ORCHID", "石油工程"] {
            XCTAssertEqual(index.results(for: term).map(\.entry.id), [image.id])
        }

        let pasted = expectation(description: "submitted the OCR match and restored its bitmap")
        var panel: SearchPanel!
        var query = ""
        let filtered = expectation(description: "the window displays matches for its current query")
        panel = SearchPanel(onQuery: { text in
            query = text
            index.search(text) { results in
                panel.update(results: results, isIndexing: index.isIndexing)
                if text == "石油工程" { filtered.fulfill() }
            }
        }, onSubmit: { entry in
            XCTAssertEqual(entry.id, image.id)
            history.preparePaste(entry, forFinder: false) { items in
                XCTAssertTrue(history.writePreparedItems(items))
                pasted.fulfill()
            }
        }, onCancel: { XCTFail("Unexpected cancellation") })
        defer { panel.hide(); panel = nil }
        let chooser = HistoryPanel()
        defer { chooser.hide() }
        let opened = expectation(description: "long press opens chooser")
        let gesture = GestureMonitor(onOpen: {
            chooser.show(entries: history.entries, selected: 0)
            opened.fulfill()
            return true
        }, onNext: {}, onCommit: { XCTFail("V release submitted while in search") }, onCancel: {}, onSearch: {
            chooser.hide()
            panel.show()
        })
        func key(_ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags = [], consumed: Bool = true) throws {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown))
            event.type = type
            event.flags = flags
            XCTAssertEqual(gesture.handle(type, event: event) { _ in XCTFail("Unexpected ordinary paste") }, consumed)
        }

        try key(.keyDown, 9, .maskCommand)
        wait(for: [opened], timeout: 2)
        try key(.flagsChanged, 55, consumed: false)
        try key(.keyDown, 3)
        try key(.keyUp, 3)
        try key(.keyUp, 9)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "搜索剪贴板历史" && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(firstSubview(NSSearchField.self, in: root))
        let table = try XCTUnwrap(firstSubview(NSTableView.self, in: root))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("石油工程", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(query, "石油工程")
        wait(for: [filtered], timeout: 3)
        XCTAssertEqual(table.numberOfRows, 1)
        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ))
        window.sendEvent(enter)
        wait(for: [pasted], timeout: 3)
        XCTAssertEqual(board.data(forType: .png), png)
        let recipient = NSTextView()
        recipient.isRichText = true
        recipient.importsGraphics = true
        XCTAssertTrue(recipient.readSelection(from: board))
        let content = recipient.attributedString()
        XCTAssertEqual(content.length, 1)
        if content.length == 1 {
            XCTAssertNotNil(content.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        }
    }
}
