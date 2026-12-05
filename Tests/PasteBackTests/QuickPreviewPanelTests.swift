import AppKit
import XCTest
@testable import PasteBack

final class QuickPreviewPanelTests: XCTestCase {
    private func waitForPreview(_ visible: () -> Bool) {
        let deadline = Date().addingTimeInterval(4)
        while !visible(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(visible())
    }

    func testFullTextPlacementAtDisplayEdgeAndOnNarrowScreen() throws {
        let screen = CGRect(x: -1340, y: 0, width: 1320, height: 860)
        let anchor = CGRect(x: screen.maxX - 460, y: 120, width: 460, height: 500)
        let side = try XCTUnwrap(TextPreviewPanel.frame(beside: anchor, in: screen))
        XCTAssertTrue(screen.contains(side))
        XCTAssertLessThan(side.maxX, anchor.minX)
        XCTAssertGreaterThan(side.width, 400)
        let narrow = CGRect(x: 180, y: 350, width: 320, height: 620)
        let overlay = try XCTUnwrap(TextPreviewPanel.frame(beside: narrow, in: narrow))
        XCTAssertTrue(narrow.contains(overlay))
        XCTAssertGreaterThan(overlay.width, 300)
        XCTAssertGreaterThan(overlay.height, 300)
        XCTAssertLessThan(overlay.maxY, narrow.maxY - 60, "The search field stays visible on a narrow display.")
        let image = CGSize(width: 600, height: 400)
        for list in [narrow, CGRect(x: narrow.minX, y: narrow.minY, width: narrow.width - 38, height: narrow.height)] {
            let automatic = ImagePreviewPanel.frame(imageSize: image, beside: list, in: narrow)
            XCTAssertLessThan(automatic?.width ?? 0, 40)
            let explicit = try XCTUnwrap(ImagePreviewPanel.frame(imageSize: image, beside: list, in: narrow, allowOverlap: true))
            XCTAssertTrue(narrow.contains(explicit))
            XCTAssertGreaterThan(explicit.width, 300)
            XCTAssertLessThan(explicit.maxY, list.maxY - 60)
            let displayed = ImagePreviewPanel.imageRect(size: image, in: explicit)
            XCTAssertEqual(displayed.width / displayed.height, 1.5, accuracy: 0.01)
        }
    }

    func testScrollableRichTextKeepsAllCharactersAndSearchFocus() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("A macOS window session is required.") }
        let panel = TextPreviewPanel()
        defer { panel.hide() }
        let anchor = CGRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.midY,
                            width: 180, height: 180)
        let ink = NSColor(srgbRed: 0.18, green: 0.42, blue: 0.72, alpha: 1)
        let lines = (1...850).map { "第\($0)行 包含全文，不省略。" }.joined(separator: "\n")
        let whole = "全文标题\n" + lines + "\n全文结束"
        let document = NSMutableAttributedString(string: whole, attributes: [.font: NSFont.systemFont(ofSize: 16)])
        document.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: 4))
        let rtf = try document.data(from: NSRange(location: 0, length: document.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let entry = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.rtf.rawValue, data: rtf)]])
        let keyBefore = NSApp.keyWindow
        panel.show(entry: entry, beside: anchor, on: screen)
        waitForPreview { panel.visibleFrame != nil }
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == L("全文预览") && $0.isVisible })
        let root = try XCTUnwrap(window.contentView)
        let scroll = try XCTUnwrap(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let text = try XCTUnwrap(scroll.documentView as? NSTextView)
        XCTAssertEqual(text.identifier?.rawValue, "clipboardFullTextPreview")
        XCTAssertTrue(NSApp.keyWindow === keyBefore)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.ignoresMouseEvents)
        XCTAssertFalse(text.acceptsFirstResponder)
        XCTAssertFalse(text.isEditable)
        XCTAssertTrue(text.usesAdaptiveColorMappingForDarkAppearance)
        XCTAssertEqual(text.string, whole)
        let stored = try XCTUnwrap(text.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        let rgb = try XCTUnwrap(stored.usingColorSpace(.sRGB))
        XCTAssertEqual(rgb.redComponent, ink.redComponent, accuracy: 0.035)
        XCTAssertEqual(rgb.blueComponent, ink.blueComponent, accuracy: 0.035)
        text.scrollRangeToVisible(NSRange(location: (whole as NSString).length - 1, length: 1))
        let offset = scroll.contentView.bounds.minY
        XCTAssertGreaterThan(offset, 100)
        panel.show(entry: entry, beside: anchor, on: screen)
        XCTAssertEqual(scroll.contentView.bounds.minY, offset, accuracy: 1,
                       "Refreshing the same selection preserves the reading position.")
        let replacement = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.string.rawValue,
                                                         data: Data("短文本".utf8))]], id: entry.id)
        panel.show(entry: replacement, beside: anchor, on: screen)
        waitForPreview { panel.visibleFrame != nil }
        XCTAssertEqual(text.string, "短文本")
        XCTAssertEqual(scroll.contentView.bounds.minY, 0, accuracy: 1)
        panel.hide()
        XCTAssertNil(panel.visibleFrame)
        XCTAssertTrue(text.string.isEmpty)
        panel.show(entry: entry, beside: anchor, on: screen)
        panel.hide()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertNil(panel.visibleFrame)
    }

    func testImmediateImagePreviewStartsFreshAndAdvancesAPendingDwell() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("A macOS window session is required.") }
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
                                               bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
        let image = try XCTUnwrap(context.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let entry = ClipboardEntry(items: [[.init(type: NSPasteboard.PasteboardType.png.rawValue, data: png)]])
        let anchor = CGRect(x: screen.visibleFrame.minX + 12, y: screen.visibleFrame.midY, width: 140, height: 160)
        let hits = [CGRect(x: 0.08, y: 0.5, width: 0.8, height: 0.16)]
        let panel = ImagePreviewPanel(dwellInterval: 60)
        defer { panel.hide() }
        for withPendingDwell in [true, false] {
            if withPendingDwell {
                panel.select(entry: entry, beside: anchor, on: screen)
                XCTAssertNil(panel.visibleFrame)
            }
            panel.select(entry: entry, beside: anchor, on: screen, highlights: hits, immediate: true)
            waitForPreview { panel.visibleFrame != nil }
            panel.hide()
            XCTAssertNil(panel.visibleFrame)
        }
    }
}
