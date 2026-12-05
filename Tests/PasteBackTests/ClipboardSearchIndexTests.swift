import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PasteBack

final class ClipboardSearchIndexTests: XCTestCase {
    private typealias Format = ClipboardEntry.Representation

    func testSearchMatchesFullContentLinksMultipleFilenamesAndNewestFirst() {
        let index = ClipboardSearchIndex()
        let tail = "在正文末尾找到  Project ORBIT café  与下一段"
        let body = String(repeating: "中间内容\n", count: 300) + tail
        let old = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(body.utf8))]],
                                 date: Date(timeIntervalSince1970: 100))
        let link = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.URL.rawValue, data: Data("https://example.invalid/orbit".utf8))]],
                                  date: Date(timeIntervalSince1970: 200))
        let file = ClipboardEntry(items: ["notes.txt", "文件二.docx"].map {
            [Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: URL(fileURLWithPath: "/tmp/\($0)").dataRepresentation)]
        })
        index.update([old, file, link])
        XCTAssertEqual(index.results(for: "orbit").map(\.entry.id), [link.id, old.id])
        let matched = index.results(for: "orbit cafe").first
        XCTAssertEqual(matched?.entry.id, old.id)
        XCTAssertTrue(matched?.detail.contains("ORBIT café") == true)
        XCTAssertEqual(index.results(for: "正文末尾").first?.entry.id, old.id)
        XCTAssertEqual(index.results(for: "文件二").first?.entry.id, file.id)
        XCTAssertEqual(index.results(for: "   ").count, 3)
    }

    func testRichOnlyAndClearingIndex() {
        let html = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.html.rawValue,
            data: Data("<html><body>花园<b>预算</b>&amp;计划</body></html>".utf8))]])
        let rtf = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.rtf.rawValue, data: Data(#"{\rtf1\ansi Dragonfly}"#.utf8))]])
        let index = ClipboardSearchIndex()
        waitForIndex(index, entries: [html, rtf])
        XCTAssertEqual(index.results(for: "预算").first?.entry.id, html.id)
        XCTAssertEqual(index.results(for: "dragonfly").first?.entry.id, rtf.id)
        index.update([])
        XCTAssertTrue(index.results(for: "预算").isEmpty)
        XCTAssertTrue(index.results(for: "").isEmpty)
    }

    private func waitForIndex(_ index: ClipboardSearchIndex, entries: [ClipboardEntry], timeout: Double = 20) {
        let ready = expectation(description: "Background text extraction completed")
        index.onUpdate = {
            if !index.isIndexing { ready.fulfill() }
        }
        index.update(entries)
        wait(for: [ready], timeout: timeout)
        index.onUpdate = nil
    }

    private func sampleImage(top: String = "项目会议记录", bottom: String = "ORBIT ENGINE 2048") throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 1300, height: 270, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1300, height: 270))
        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 64, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
        ]
        for (line, y) in [(top, 165), (bottom, 50)] {
            context.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: attributes)), context)
        }
        let image = try XCTUnwrap(context.makeImage())
        let bytes = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return bytes as Data
    }

    func testOfflineVisionReadsChineseAndEnglishAndReusesCompletedRecord() throws {
        let index = ClipboardSearchIndex()
        let image = ClipboardEntry(items: [[Format(type: UTType.png.identifier, data: try sampleImage(), sourceFilename: "screenshot.png")]])
        waitForIndex(index, entries: [image], timeout: 45)
        XCTAssertEqual(index.results(for: "项目会议").first?.entry.id, image.id)
        let result = index.results(for: "engine").first
        XCTAssertEqual(result?.entry.id, image.id)
        XCTAssertTrue(result?.detail.hasPrefix(L("图片文字 · %@", "")) == true)
        let english = try XCTUnwrap(result?.highlightRegions.first)
        let chinese = try XCTUnwrap(index.results(for: "项目会议").first?.highlightRegions.first)
        XCTAssertTrue(CGRect(x: 0, y: 0, width: 1, height: 1).contains(english))
        XCTAssertLessThan(english.midY, chinese.midY)
        XCTAssertEqual(index.results(for: "orbit ENGINE").first?.highlightRegions, [english])
        XCTAssertEqual(Set(index.results(for: "engine 项目会议").first?.highlightRegions.map(\.midY) ?? []),
                       Set([chinese.midY, english.midY]))
        XCTAssertTrue(try XCTUnwrap(index.results(for: "screenshot").first).highlightRegions.isEmpty)
        XCTAssertTrue(try XCTUnwrap(index.results(for: "").first).highlightRegions.isEmpty)
        index.update([image])
        XCTAssertFalse(index.isIndexing)
    }

    func testImageGroupPreviewsTheImageContainingTheMatchedText() throws {
        let first = try sampleImage(top: "ALPHA", bottom: "BRAVO")
        let second = try sampleImage(top: "CHARLIE", bottom: "DELTA")
        let group = ClipboardEntry(items: [first, second].map { [Format(type: UTType.png.identifier, data: $0)] })
        let index = ClipboardSearchIndex()
        waitForIndex(index, entries: [group], timeout: 45)
        let matched = try XCTUnwrap(index.results(for: "DELTA").first)
        XCTAssertEqual(matched.entry.id, group.id)
        XCTAssertEqual(matched.previewItemIndex, 1)
        XCTAssertEqual(matched.highlightRegions.count, 1)
        XCTAssertLessThan(try XCTUnwrap(matched.highlightRegions.first).midY, 0.5)
    }

    func testAsyncSearchPublishesOnlyNewestQueryOnMainAndClearInvalidates() {
        let entry = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.string.rawValue,
            data: Data((String(repeating: "x", count: 1_000_000) + " newest ").utf8))]])
        let index = ClipboardSearchIndex()
        index.update([entry])
        index.search("missing") { _ in XCTFail("Superseded search was delivered") }
        let ready = expectation(description: "Final query delivered")
        index.search("newest") { results in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(results.map(\.entry.id), [entry.id])
            ready.fulfill()
        }
        wait(for: [ready], timeout: 3)
        index.search("missing") { _ in XCTFail("Result delivered after clear") }
        index.update([])
        let cleared = expectation(description: "Empty query reflects cleared history")
        index.search("") { results in
            XCTAssertTrue(results.isEmpty)
            cleared.fulfill()
        }
        wait(for: [cleared], timeout: 1)
    }

    func testQueuedOCRCannotRestoreReplacedOrClearedResult() throws {
        let index = ClipboardSearchIndex()
        let image = ClipboardEntry(items: [[Format(type: UTType.png.identifier, data: try sampleImage())]])
        index.update([image])
        XCTAssertTrue(index.isIndexing)
        let replaced = ClipboardEntry(items: [[Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("替换后的文本".utf8))]],
                                      date: image.date, id: image.id)
        index.update([replaced])
        XCTAssertFalse(index.isIndexing)
        XCTAssertEqual(index.results(for: "替换").first?.entry.id, image.id)
        index.update([])
        XCTAssertTrue(index.results(for: "替换").isEmpty)
        XCTAssertTrue(index.results(for: "orbit").isEmpty)
    }
}
