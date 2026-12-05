import AppKit
import PDFKit
import Quartz
import XCTest
@testable import PasteBack

final class DocumentPreviewPanelTests: XCTestCase {
    private typealias Item = ClipboardDocumentPreview.Item

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let limit = Date().addingTimeInterval(5)
        while !condition(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func view(_ identifier: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == identifier { return root }
        return root.subviews.lazy.compactMap { self.view(identifier, in: $0) }.first
    }

    private func multipagePDF() throws -> Data {
        let bytes = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes))
        var paper = CGRect(x: 0, y: 0, width: 560, height: 800)
        let graphics = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &paper, nil))
        for page in 1...4 {
            graphics.beginPDFPage(nil)
            graphics.setFillColor(CGColor(gray: 0.2, alpha: 1))
            graphics.fill(CGRect(x: 42, y: 600, width: 40 * page, height: 30))
            graphics.endPDFPage()
        }
        graphics.closePDF()
        return bytes as Data
    }

    func testWindowPlacementOnSecondaryAndNarrowScreens() throws {
        let wide = CGRect(x: -1470, y: 140, width: 1440, height: 880)
        let anchor = CGRect(x: wide.maxX - 520, y: 330, width: 520, height: 410)
        let side = try XCTUnwrap(DocumentPreviewPanel.frame(beside: anchor, in: wide))
        XCTAssertTrue(wide.contains(side))
        XCTAssertLessThan(side.maxX, anchor.minX)
        XCTAssertGreaterThan(side.height, 380)
        let narrow = CGRect(x: 170, y: -600, width: 320, height: 600)
        let overlay = try XCTUnwrap(DocumentPreviewPanel.frame(beside: narrow, in: narrow))
        XCTAssertTrue(narrow.contains(overlay))
        XCTAssertGreaterThan(overlay.width, 300)
        XCTAssertLessThan(overlay.maxY, narrow.maxY - 60)
    }

    func testSwitchBetweenPDFOfficeAndMarkdownRetainingReadingPositionOnRefresh() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("A macOS window session is required.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let wordURL = directory.appendingPathComponent("阶段报告.docx")
        let document = NSAttributedString(string: "Word 预览正文\n第二段")
        let word = try document.data(from: NSRange(location: 0, length: document.length),
                                     documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        try word.write(to: wordURL)
        let mdURL = directory.appendingPathComponent("实验记录.md")
        let longText = (1...320).map { "实验记录第\($0)段" }.joined(separator: "\n\n")
        try ("# 实验记录\n\n" + longText).write(to: mdURL, atomically: true, encoding: .utf8)

        let pdfItem = try Item(title: "会议资料.pdf", source: .pdf(multipagePDF()))
        let wordItem = Item(title: wordURL.lastPathComponent, source: .file(wordURL))
        let mdItem = Item(title: mdURL.lastPathComponent, source: .file(mdURL))
        let group = [pdfItem, wordItem, mdItem], id = UUID()
        let anchor = CGRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.midY, width: 200, height: 200)
        let panel = DocumentPreviewPanel()
        defer { panel.hide() }
        let keyBefore = NSApp.keyWindow
        panel.show(items: group, selectionID: id, beside: anchor, on: screen)
        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue == "clipboardDocumentPreview" })
        let root = try XCTUnwrap(window.contentView)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(window.ignoresMouseEvents)
        let previous = try XCTUnwrap(view("documentPreviewPrevious", in: root) as? NSButton)
        let next = try XCTUnwrap(view("documentPreviewNext", in: root) as? NSButton)
        let title = try XCTUnwrap(view("documentPreviewTitle", in: root) as? NSTextField)
        let position = try XCTUnwrap(view("documentPreviewPosition", in: root) as? NSTextField)
        XCTAssertEqual(title.stringValue, pdfItem.title)
        XCTAssertFalse(previous.isEnabled)
        XCTAssertEqual(position.stringValue, "1 / 3")
        waitFor { self.view("documentPreviewPDF", in: root) != nil }
        let pdf = try XCTUnwrap(view("documentPreviewPDF", in: root) as? PDFView)
        XCTAssertEqual(pdf.displayMode, .singlePageContinuous)
        let file = try XCTUnwrap(pdf.document)
        XCTAssertEqual(file.pageCount, 4)
        pdf.go(to: try XCTUnwrap(file.page(at: 3)))
        waitFor { pdf.currentPage.map { file.index(for: $0) } == 3 }
        panel.show(items: group, selectionID: id, beside: anchor, on: screen)
        XCTAssertTrue(view("documentPreviewPDF", in: root) === pdf)
        XCTAssertEqual(pdf.currentPage.map { file.index(for: $0) }, 3)

        next.performClick(nil)
        XCTAssertNil(pdf.document)
        XCTAssertNil(pdf.superview)
        waitFor { self.view("documentPreviewQuickLook", in: root) != nil }
        let quickLook = try XCTUnwrap(view("documentPreviewQuickLook", in: root) as? QLPreviewView)
        XCTAssertEqual(quickLook.previewItem?.previewItemURL?.standardizedFileURL, wordURL.standardizedFileURL)
        XCTAssertEqual(position.stringValue, "2 / 3")
        XCTAssertTrue(NSApp.keyWindow === keyBefore)

        next.performClick(nil)
        waitFor { self.view("documentPreviewMarkdown", in: root) != nil }
        XCTAssertNil(quickLook.superview)
        let text = try XCTUnwrap(view("documentPreviewMarkdown", in: root) as? NSTextView)
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.string.contains("实验记录第320段"))
        text.scrollRangeToVisible(NSRange(location: (text.string as NSString).length - 1, length: 1))
        let scroll = try XCTUnwrap(text.enclosingScrollView)
        let offset = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(offset, 100)
        XCTAssertFalse(next.isEnabled)
        panel.show(items: [mdItem, pdfItem], selectionID: id, beside: anchor, on: screen)
        XCTAssertTrue(view("documentPreviewMarkdown", in: root) === text)
        XCTAssertEqual(scroll.contentView.bounds.minY, offset, accuracy: 1)
        XCTAssertEqual(position.stringValue, "1 / 2")
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.isEnabled)

        let missing = directory.appendingPathComponent("已移除.pdf")
        panel.show(items: [Item(title: missing.lastPathComponent, source: .file(missing))], selectionID: UUID(),
                   beside: anchor, on: screen)
        let status = try XCTUnwrap(view("documentPreviewStatus", in: root) as? NSTextField)
        waitFor { !status.isHidden && !status.stringValue.isEmpty && !status.stringValue.contains("正在载入") }
        XCTAssertNil(scroll.documentView)
        XCTAssertEqual(title.stringValue, missing.lastPathComponent)
        XCTAssertTrue(next.isHidden)
        panel.show(items: [pdfItem], selectionID: UUID(), beside: anchor, on: screen)
        panel.hide()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(panel.visibleFrame)
        XCTAssertNil(view("documentPreviewPDF", in: root))
    }
}
