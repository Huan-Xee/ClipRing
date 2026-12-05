import AppKit
import Network
import XCTest
@testable import PasteBack

final class ClipboardTextPreviewTests: XCTestCase {
    private typealias Format = ClipboardEntry.Representation

    private func text(_ string: String, as type: NSPasteboard.PasteboardType = .string) -> Format {
        Format(type: type.rawValue, data: Data(string.utf8))
    }

    func testPlainPreviewIncludesEntireSelectionAndPreservesWhitespace() throws {
        let source = "开头\n\t第二行\r\n" + String(repeating: "ab🌙  ", count: 35_000) + "\n\n末尾"
        let entry = ClipboardEntry(items: [[text(source)]])
        XCTAssertEqual(try XCTUnwrap(ClipboardTextPreview.content(for: entry)).string, source)
    }

    func testRTFOverridesPlainFallbackAndPreservesFormattingOnWorker() throws {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        let rich = NSAttributedString(string: "Rich\n\tLine 2", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 19), .foregroundColor: NSColor.red, .paragraphStyle: paragraph
        ])
        let encoded = try XCTUnwrap(rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let entry = ClipboardEntry(items: [[text("plain fallback"), Format(type: NSPasteboard.PasteboardType.rtf.rawValue, data: encoded)]])
        let rendered = expectation(description: "formatted RTF previewed on the worker")
        DispatchQueue.global().async {
            let value = ClipboardTextPreview.content(for: entry)
            XCTAssertEqual(value?.string, rich.string)
            let attributes = value?.attributes(at: 0, effectiveRange: nil)
            let font = attributes?[.font] as? NSFont
            XCTAssertEqual(font?.fontDescriptor.symbolicTraits.contains(.bold), true)
            XCTAssertEqual(font?.pointSize, 19)
            let color = (attributes?[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
            XCTAssertGreaterThan(color?.redComponent ?? 0, 0.9)
            XCTAssertEqual((attributes?[.paragraphStyle] as? NSParagraphStyle)?.alignment, .right)
            rendered.fulfill()
        }
        wait(for: [rendered], timeout: 5)
    }

    func testRTFDPreservesEmbeddedFileAttachmentAheadOfRTFAndPlainFallbacks() throws {
        let wrapper = FileWrapper(regularFileWithContents: Data("embedded contents".utf8))
        wrapper.preferredFilename = "note.txt"
        let rich = NSMutableAttributedString(string: "attachment ")
        rich.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        let encoded = try XCTUnwrap(rich.rtfd(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]))
        let entry = ClipboardEntry(items: [[text("plain"), text(#"{\rtf1 rtf}"#, as: .rtf),
            Format(type: NSPasteboard.PasteboardType.rtfd.rawValue, data: encoded)]])
        let value = try XCTUnwrap(ClipboardTextPreview.content(for: entry))
        XCTAssertEqual(value.string, rich.string)
        let attachment = try XCTUnwrap(value.attribute(.attachment, at: value.length - 1, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertEqual(attachment.fileWrapper?.regularFileContents, wrapper.regularFileContents)
    }

    func testHTMLPreservesInlineStylesParagraphsAndLinksWithPlainFallback() throws {
        let html = """
            <html><head><meta charset="utf-8"></head><body><p style="text-align:right">第一段 <b>Bold</b></p>
            <p><span style="color:#c30; font-size:20pt"><i>Italic</i></span><br><u>Under</u> &amp; <a href="https://example.invalid/path">link</a></p></body></html>
            """
        let entry = ClipboardEntry(items: [[text("plain backup"), text(html, as: .html)]])
        let value = try XCTUnwrap(ClipboardTextPreview.content(for: entry))
        XCTAssertEqual(value.string, "第一段 Bold\nItalic\nUnder & link")
        func attrs(_ token: String) throws -> [NSAttributedString.Key: Any] {
            let index = (value.string as NSString).range(of: token).location
            guard index != NSNotFound else { throw NSError(domain: "missing " + token, code: 1) }
            return value.attributes(at: index, effectiveRange: nil)
        }
        let bold = try attrs("Bold")
        XCTAssertTrue((bold[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        XCTAssertEqual((bold[.paragraphStyle] as? NSParagraphStyle)?.alignment, .right)
        let italic = try attrs("Italic")
        XCTAssertTrue((italic[.font] as? NSFont)?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        XCTAssertEqual((italic[.font] as? NSFont)?.pointSize, 20)
        let color = try XCTUnwrap((italic[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent, 0.8, accuracy: 0.01)
        XCTAssertEqual(color.greenComponent, 0.2, accuracy: 0.01)
        XCTAssertEqual(try attrs("Under")[.underlineStyle] as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual((try attrs("link")[.link] as? URL)?.absoluteString, "https://example.invalid/path")
    }

    func testHTMLCannotRenderExternalFilesScriptsStylesImagesOrEmbeddedDocuments() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        let secret = UUID().uuidString
        try secret.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let href = file.absoluteString
        let html = """
            <!DOCTYPE html [<!ENTITY external SYSTEM "\(href)">]>
            <html><head><link rel="stylesheet" href="\(href)"><style>@import url(\(href));</style></head>
            <body><p style="background-image:url(\(href))">Visible</p><img src="\(href)" alt="Photo">
            <img src="https://example.invalid/hidden.png"><script src="\(href)">unwanted script</script>
            <object data="\(href)">hidden object</object><iframe src="\(href)">hidden iframe</iframe>
            <p>&external;</p><a href="\(href)">inert local link</a></body></html>
            """
        let entry = ClipboardEntry(items: [[text(html, as: .html)]])
        let value = try XCTUnwrap(ClipboardTextPreview.content(for: entry))
        XCTAssertTrue(value.string.contains("Visible"))
        XCTAssertTrue(value.string.contains("Photo"))
        for excluded in [secret, "unwanted script", "hidden object", "hidden iframe", href] {
            XCTAssertFalse(value.string.contains(excluded))
        }
        value.enumerateAttributes(in: NSRange(location: 0, length: value.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.attachment])
            XCTAssertNil(attributes[.link])
        }
    }

    func testEmbeddedCSSKeepsFontFamilyListsAndTabularColumns() throws {
        let html = """
            <html><head><style>.clip { color: green; font-family: monospace }
            td.clip { color: #123456; font-weight: bold }</style></head><body>
            <ol start="3"><li>First</li><li value="8">Second</li><li>Third</li></ol>
            <table><tr><th>Title</th><th>Value</th></tr><tr><td>Code</td><td class="clip">Sample</td></tr></table>
            </body></html>
            """
        let entry = ClipboardEntry(items: [[text(html, as: .html)]])
        let value = try XCTUnwrap(ClipboardTextPreview.content(for: entry))
        XCTAssertEqual(value.string, "3. First\n8. Second\n9. Third\nTitle\tValue\nCode\tSample")
        let index = try XCTUnwrap(value.string.range(of: "Sample")?.lowerBound)
        let attributes = value.attributes(at: index.utf16Offset(in: value.string), effectiveRange: nil)
        let font = try XCTUnwrap(attributes[.font] as? NSFont)
        XCTAssertTrue(font.isFixedPitch)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.bold))
        let color = try XCTUnwrap((attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(color.blueComponent, CGFloat(0x56) / 255, accuracy: 0.001)
    }

    func testHTMLResourceReferencesMakeNoConnectionToLocalListener() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        defer { listener.cancel() }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed: ready.signal()
            default: break
            }
        }
        let contact = expectation(description: "offline preview must not fetch any resource")
        contact.isInverted = true
        listener.newConnectionHandler = { connection in
            contact.fulfill()
            connection.cancel()
        }
        listener.start(queue: DispatchQueue(label: "PasteBack.tests.preview-loopback"))
        guard ready.wait(timeout: .now() + 2) == .success, let port = listener.port else {
            throw XCTSkip("The test requires an available loopback listener.")
        }
        let source = "http://127.0.0.1:\(port.rawValue)/preview-resource"
        let html = """
            <html><head><link rel="stylesheet" href="\(source)"><style>@import url('\(source)');</style></head>
            <body><iframe src="\(source)"></iframe><img src="\(source)">
            <p style="background-image:url(\(source))">Offline content</p></body></html>
            """
        let value = try XCTUnwrap(ClipboardTextPreview.content(for: ClipboardEntry(items: [[text(html, as: .html)]])))
        XCTAssertEqual(value.string, "Offline content")
        wait(for: [contact], timeout: 0.2)
    }

    func testFallsBackToTabularTextURLsAndFileNamesInOriginalOrder() throws {
        let file = URL(fileURLWithPath: "/tmp/preview-file.txt")
        let entry = ClipboardEntry(items: [
            [text("<style>no body</style>", as: .html), text("a\tb", as: .tabularText)],
            [text("https://example.invalid", as: .URL)],
            [Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: file.dataRepresentation)]
        ])
        let result = try XCTUnwrap(ClipboardTextPreview.content(for: entry))
        XCTAssertEqual(result.string, "a\tb\nhttps://example.invalid\npreview-file.txt")
        XCTAssertNil(ClipboardTextPreview.content(for: ClipboardEntry(items: [[text("x", as: .pdf)]])))
    }

    func testCancelledRenderingReturnsNoPartialHTML() {
        let html = String(repeating: "<p><b>words</b></p>", count: 1000)
        let entry = ClipboardEntry(items: [[text(html, as: .html), text("backup")]])
        var checks = 0
        XCTAssertNil(ClipboardTextPreview.content(for: entry) {
            checks += 1
            return checks > 25
        })
        XCTAssertGreaterThan(checks, 25)
    }
}
