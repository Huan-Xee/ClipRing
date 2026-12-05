import AppKit
import CoreText
import PDFKit
import XCTest
@testable import PasteBack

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

    private func press(_ key: UInt16, _ character: String, in window: NSWindow) throws {
        window.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: key)))
    }

    func testPreviewingSecondFinderFileThenReturnPastesTheOriginalGroup() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS window session is required.") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pdf = folder.appendingPathComponent("会议资料.pdf")
        let markdown = folder.appendingPathComponent("会议笔记.md")
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board, directory: folder.appendingPathComponent("history"))
        defer {
            history.stop()
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: folder)
        }
        var box = CGRect(x: 0, y: 0, width: 300, height: 160)
        let consumer = try XCTUnwrap(CGDataConsumer(url: pdf as CFURL))
        let pdfContext = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<2 {
            pdfContext.beginPDFPage(nil)
            pdfContext.fill(CGRect(x: 20, y: 60, width: 80, height: 15))
            pdfContext.endPDFPage()
        }
        pdfContext.closePDF()
        try "# 会议\n\n第二个文件的正文".write(to: markdown, atomically: true, encoding: .utf8)
        board.clearContents()
        let source = [pdf, markdown].map { url -> NSPasteboardItem in
            let item = NSPasteboardItem()
            item.setData(url.dataRepresentation, forType: .fileURL)
            return item
        }
        XCTAssertTrue(board.writeObjects(source))
        history.refresh()
        let entry = try XCTUnwrap(history.entries.first)
        let change = board.changeCount

        let submitted = expectation(description: "Return pastes the file group")
        let search = SearchPanel(onQuery: { _ in }, onSubmit: { selected in
            history.preparePaste(selected, forFinder: true) { formats in
                XCTAssertTrue(history.writePreparedItems(formats))
                submitted.fulfill()
            }
        }, onCancel: { XCTFail("File navigation dismissed the search") })
        defer { search.hide() }
        search.show()
        search.update(results: [.init(entry: entry, detail: entry.subtitle)], isIndexing: false)
        let searchWindow = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let field = try XCTUnwrap(firstSubview(NSSearchField.self, in: try XCTUnwrap(searchWindow.contentView)))
        func content() -> NSView? {
            NSApp.windows.first { $0.title == L("文件预览") && $0.isVisible }?.contentView
        }
        try press(49, " ", in: searchWindow)
        let pdfReady = expectation(for: NSPredicate { _, _ in
            content().flatMap { self.firstSubview(PDFView.self, in: $0) }?.document?.pageCount == 2
        }, evaluatedWith: nil)
        wait(for: [pdfReady], timeout: 5)
        let view = try XCTUnwrap(content())
        func nextButton(in root: NSView) -> NSButton? {
            if root.identifier?.rawValue == "documentPreviewNext" { return root as? NSButton }
            return root.subviews.lazy.compactMap { nextButton(in: $0) }.first
        }
        let next = try XCTUnwrap(nextButton(in: view))
        next.performClick(nil)
        let markdownReady = expectation(for: NSPredicate { _, _ in
            content().flatMap { self.firstSubview(NSTextView.self, in: $0) }?.string.contains("第二个文件的正文") == true
        }, evaluatedWith: nil)
        wait(for: [markdownReady], timeout: 5)
        XCTAssertTrue(searchWindow.firstResponder === field.currentEditor())
        XCTAssertEqual(board.changeCount, change)
        try press(36, "\r", in: searchWindow)
        wait(for: [submitted], timeout: 3)
        XCTAssertNil(content())
        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.data(forType: .fileURL) },
                       [pdf, markdown].map(\.dataRepresentation))
    }

    func testActionsOnFilteredResultsPersistOnlyTheChosenRecord() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS window session is required.") }
        let board = NSPasteboard.withUniqueName()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = ClipboardHistory(pasteboard: board, directory: directory)
        defer {
            history.stop()
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        for sample in ["same older", "other", "same newer"] {
            board.clearContents()
            board.setString(sample, forType: .string)
            history.refresh()
        }
        let clipboardChange = board.changeCount
        let saved = try XCTUnwrap(history.entries.last?.id)
        let removed = try XCTUnwrap(history.entries.first?.id)
        let index = ClipboardSearchIndex()
        history.onEntriesChanged = { index.update($0) }
        index.update(history.entries)
        var panel: SearchPanel!
        defer { panel.hide(); panel = nil }
        var query = ""
        var nextUpdate: XCTestExpectation?
        index.onUpdate = {
            index.search(query) { results in
                panel.update(results: results, isIndexing: index.isIndexing)
                nextUpdate?.fulfill()
                nextUpdate = nil
            }
        }
        panel = SearchPanel(onQuery: { term in query = term; index.onUpdate?() }, onSubmit: { _ in
            XCTFail("Management shortcuts must keep the selection open")
        }, onCancel: {}, onToggleFavorite: history.toggleFavorite, onDelete: history.delete)
        defer { index.onUpdate = nil }
        panel.show()
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(firstSubview(NSSearchField.self, in: root))
        let table = try XCTUnwrap(firstSubview(NSTableView.self, in: root))
        func afterUpdate(_ description: String, _ action: () throws -> Void) throws {
            let delivered = expectation(description: description)
            nextUpdate = delivered
            try action()
            wait(for: [delivered], timeout: 3)
        }
        try press(48, "\t", in: window)
        try afterUpdate("typed query returned both matching records") {
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            editor.insertText("same", replacementRange: editor.selectedRange())
        }
        XCTAssertEqual(table.numberOfRows, 2)
        try press(125, "\u{F701}", in: window)
        try afterUpdate("favorite change refreshed the filtered list") { try press(1, "s", in: window) }
        try press(126, "\u{F700}", in: window)
        try afterUpdate("delete refreshed the filtered list") { try press(51, "\u{7F}", in: window) }
        XCTAssertEqual(table.numberOfRows, 1)
        XCTAssertEqual(field.stringValue, "same")
        XCTAssertEqual(board.changeCount, clipboardChange)
        history.stop()
        let reopened = ClipboardHistory(pasteboard: board, directory: directory)
        XCTAssertEqual(reopened.entries.filter(\.isFavorite).map(\.id), [saved])
        XCTAssertFalse(reopened.entries.contains { $0.id == removed })
        XCTAssertEqual(reopened.entries.count, 2)
    }

    func testSpacePreviewsRichTextThatReturnPastes() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("A macOS window session is required.") }
        let board = NSPasteboard.withUniqueName()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let history = ClipboardHistory(pasteboard: board, directory: directory)
        defer {
            history.stop()
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let styled = NSAttributedString(string: "标题\n正文\t42", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.red
        ])
        let rtf = try styled.data(from: NSRange(location: 0, length: styled.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let item = NSPasteboardItem()
        item.setString(styled.string, forType: .string)
        item.setData(rtf, forType: .rtf)
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        history.refresh()
        let entry = try XCTUnwrap(history.entries.first)
        board.clearContents()
        board.setString("当前剪贴板", forType: .string)
        let initialCount = board.changeCount

        let pasted = expectation(description: "Return pastes the original rich representation")
        let search = SearchPanel(onQuery: { _ in }, onSubmit: { selected in
            history.preparePaste(selected, forFinder: false) { formats in
                XCTAssertTrue(history.writePreparedItems(formats))
                pasted.fulfill()
            }
        }, onCancel: { XCTFail("Opening the preview must keep the search active") })
        defer { search.hide() }
        search.show()
        search.update(results: [.init(entry: entry, detail: entry.subtitle)], isIndexing: false)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        try press(49, " ", in: window)
        func previewText() -> NSTextView? {
            guard let root = NSApp.windows.first(where: { $0.title == L("全文预览") && $0.isVisible })?.contentView else { return nil }
            return firstSubview(NSTextView.self, in: root)
        }
        let ready = expectation(for: NSPredicate { _, _ in previewText()?.string == styled.string }, evaluatedWith: nil)
        wait(for: [ready], timeout: 4)
        let shown = try XCTUnwrap(previewText()?.attributedString().copy() as? NSAttributedString)
        XCTAssertEqual(board.changeCount, initialCount)
        XCTAssertEqual(board.string(forType: .string), "当前剪贴板")
        try press(36, "\r", in: window)
        wait(for: [pasted], timeout: 3)
        XCTAssertNil(previewText())
        let destination = NSTextView()
        destination.isRichText = true
        XCTAssertTrue(destination.readSelection(from: board))
        let received = destination.attributedString()
        XCTAssertEqual(shown.string, received.string)
        for text in [shown, received] {
            let font = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
            XCTAssertEqual(font.pointSize, 22, accuracy: 0.1)
            let color = try XCTUnwrap((text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.redComponent, 0.95)
            XCTAssertLessThan(color.blueComponent, 0.05)
        }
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
        var selection = 0
        let gesture = GestureMonitor(onOpen: {
            chooser.show(entries: history.entries, selected: selection)
            opened.fulfill()
            return true
        }, onNext: {
            selection = (selection + 1) % history.entries.count
            chooser.select(selection)
        }, onCommit: { XCTFail("V release submitted while in search") }, onCancel: {}, onSearch: {
            let anchor = chooser.presentationFrame
            chooser.hide()
            panel.show(anchoredTo: anchor, selecting: history.entries[selection].id)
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
        try key(.flagsChanged, 55, .maskCommand, consumed: false)
        try key(.flagsChanged, 55, consumed: false)
        let previewVisible = { NSApp.windows.contains { $0.title == L("图片预览") && $0.isVisible } }
        let dwell = expectation(for: NSPredicate { _, _ in previewVisible() }, evaluatedWith: nil)
        wait(for: [dwell], timeout: 3)
        XCTAssertEqual(history.entries[selection].id, image.id)
        try key(.keyDown, 3)
        try key(.keyUp, 3)
        try key(.keyUp, 9)
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("搜索剪贴板历史") && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let field = try XCTUnwrap(firstSubview(NSSearchField.self, in: root))
        let table = try XCTUnwrap(firstSubview(NSTableView.self, in: root))
        XCTAssertEqual(table.selectedRow, selection)
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.insertText("石油工程", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(query, "石油工程")
        wait(for: [filtered], timeout: 3)
        XCTAssertEqual(table.numberOfRows, 1)
        let searchPreview = expectation(for: NSPredicate { _, _ in previewVisible() }, evaluatedWith: nil)
        wait(for: [searchPreview], timeout: 3)
        XCTAssertTrue(window.firstResponder === editor)
        let enter = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36
        ))
        window.sendEvent(enter)
        wait(for: [pasted], timeout: 3)
        XCTAssertFalse(previewVisible())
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
