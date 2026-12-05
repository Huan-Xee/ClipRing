import AppKit
import Network
import PDFKit
import XCTest
@testable import PasteBack

final class ClipboardDocumentPreviewTests: XCTestCase {
    private typealias Preview = ClipboardDocumentPreview
    private typealias Format = ClipboardEntry.Representation
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func file(_ url: URL) -> Format {
        Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: url.dataRepresentation)
    }

    private func pdf(_ pages: Int) throws -> Data {
        let output = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: output as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 240, height: 180)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for n in 0..<pages {
            context.beginPDFPage(nil)
            context.setFillColor(gray: CGFloat(n) / CGFloat(pages), alpha: 1)
            context.fill(box)
            context.endPDFPage()
        }
        context.closePDF()
        return output as Data
    }

    func testOnlyTypedSourcesBecomeItemsAndKeepOriginalOrder() throws {
        let first = folder.appendingPathComponent("第一份 #1.pdf")
        let second = folder.appendingPathComponent("second.md")
        let data = try pdf(2)
        let entry = ClipboardEntry(items: [
            [.init(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(first.path.utf8))],
            [.init(type: NSPasteboard.PasteboardType.URL.rawValue, data: Data("https://example.invalid/one.pdf".utf8))],
            [file(first)], [.init(type: NSPasteboard.PasteboardType.pdf.rawValue, data: data)],
            [.init(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: Data(second.path.utf8))],
            [.init(type: NSPasteboard.PasteboardType.URL.rawValue, data: second.dataRepresentation)]
        ])
        let items = Preview.items(for: entry)
        XCTAssertEqual(items.map(\.title), ["第一份 #1.pdf", L("PDF 文档"), "second.md"])
        XCTAssertEqual(items.map(\.source), [.file(first), .pdf(data), .file(second)])
    }

    func testPDFFileSnapshotAndFallbackPreserveEveryPage() throws {
        let fileURL = folder.appendingPathComponent("source.pdf")
        let source = try pdf(3)
        try source.write(to: fileURL)
        let fallback = try pdf(2)
        let raw = Format(type: NSPasteboard.PasteboardType.pdf.rawValue, data: fallback)
        let entry = ClipboardEntry(items: [[file(fileURL), raw], [raw]])
        let items = Preview.items(for: entry)
        XCTAssertEqual(items.count, 2)
        guard case .pdf(let original) = Preview.load(items[0]), case .pdf(let snapshot) = Preview.load(items[1]) else {
            return XCTFail("PDF file and raw PDF must both be readable")
        }
        XCTAssertEqual(original.pageCount, 3)
        XCTAssertNotNil(original.page(at: 2))
        XCTAssertEqual(snapshot.pageCount, 2)
        XCTAssertEqual(try Data(contentsOf: fileURL), source)
        try FileManager.default.removeItem(at: fileURL)
        guard case .pdf(let saved) = Preview.load(items[0]) else { return XCTFail("A supplied PDF snapshot survives source deletion") }
        XCTAssertEqual(saved.pageCount, 2)
        if case .unavailable = Preview.load(.init(title: "broken", source: .pdf(Data("invalid".utf8)))) {} else {
            XCTFail("Damaged PDF should explain its failure")
        }
    }

    func testRichSelectionRetainsItsTextPreviewWhenItAlsoAdvertisesPDF() throws {
        let data = try pdf(1)
        let rich = Format(type: NSPasteboard.PasteboardType.rtf.rawValue, data: Data(#"{\rtf1\ansi Original selection}"#.utf8))
        let snapshot = Format(type: NSPasteboard.PasteboardType.pdf.rawValue, data: data)
        let selection = ClipboardEntry(items: [[snapshot, rich]])
        XCTAssertTrue(Preview.items(for: selection).isEmpty)
        XCTAssertEqual(ClipboardTextPreview.content(for: selection)?.string, "Original selection")
        let filename = Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data("drawing.pdf".utf8))
        XCTAssertEqual(Preview.items(for: ClipboardEntry(items: [[filename, snapshot]])).map(\.source), [.pdf(data)])
    }

    func testFinderInodeReferenceFollowsMovesThenReportsMissingFile() throws {
        let original = folder.appendingPathComponent("选中的 Markdown.md")
        try Data("# 从 Finder 复制".utf8).write(to: original)
        let reference = try XCTUnwrap(CFURLCreateFileReferenceURL(nil, original as CFURL, nil)?.takeRetainedValue())
        let raw = CFURLGetString(reference) as String
        XCTAssertTrue(raw.contains("/.file/id="))
        let formats = [Format(type: NSPasteboard.PasteboardType.fileURL.rawValue, data: Data(raw.utf8)),
                       Format(type: NSPasteboard.PasteboardType.string.rawValue, data: Data(original.lastPathComponent.utf8))]
        let item = try XCTUnwrap(Preview.items(for: ClipboardEntry(items: [formats])).first)
        XCTAssertEqual(item.title, original.lastPathComponent)
        guard case .file(let stored) = item.source else { return XCTFail("Expected an inode URL") }
        XCTAssertEqual(stored.absoluteString, raw)
        let moved = folder.appendingPathComponent("renamed.markdown")
        try FileManager.default.moveItem(at: original, to: moved)
        guard case .markdown(let preview) = Preview.load(item) else { return XCTFail("Resolve Finder reference on the worker") }
        XCTAssertEqual(preview.string, "从 Finder 复制")
        try FileManager.default.removeItem(at: moved)
        guard case .unavailable(let reason) = Preview.load(item) else { return XCTFail("Missing file should have an explanation") }
        XCTAssertFalse(reason.isEmpty)
    }

    func testMarkdownKeepsHeadingsSoftBreaksListsAndVerbatimFencedCode() throws {
        let source = """
            # 文档标题

            第一行
            第二行 **粗体**

            3. Third
            4. Fourth

            ```swift
            \tlet a = 3

              print(a)
            ```

            [网页](https://example.invalid/) 和 ![缩略说明](file:///does-not-exist.png)
            """
        let url = folder.appendingPathComponent("REPORT.MD")
        let bytes = Data(source.utf8)
        try bytes.write(to: url)
        guard case .markdown(let document) = Preview.load(.init(title: "demo", source: .file(url))) else {
            return XCTFail("Markdown should render as a native attributed document")
        }
        XCTAssertTrue(document.string.hasPrefix("文档标题\n第一行\n第二行 粗体"))
        XCTAssertTrue(document.string.contains("3. Third\n4. Fourth"))
        XCTAssertTrue(document.string.contains("\tlet a = 3\n\n  print(a)"))
        XCTAssertTrue(document.string.hasSuffix("网页 和 缩略说明"))
        func attrs(_ word: String) throws -> [NSAttributedString.Key: Any] {
            let index = try XCTUnwrap(document.string.range(of: word)?.lowerBound)
            return document.attributes(at: index.utf16Offset(in: document.string), effectiveRange: nil)
        }
        let heading = try XCTUnwrap(try attrs("文档标题")[.font] as? NSFont)
        XCTAssertGreaterThan(heading.pointSize, 15)
        let bold = try XCTUnwrap(try attrs("粗体")[.font] as? NSFont)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue((try attrs("print")[.font] as? NSFont)?.isFixedPitch == true)
        XCTAssertEqual((try attrs("网页")[.link] as? URL)?.scheme, "https")
        XCTAssertNil(try attrs("缩略说明")[.imageURL])
        XCTAssertNil(try attrs("缩略说明")[.attachment])
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testQuickLookReceivesOtherFilesAndDirectoriesButRejectsSpecialAndUnavailableFiles() throws {
        let doc = folder.appendingPathComponent("sample.docx")
        try Data("test".utf8).write(to: doc)
        for url in [doc, try XCTUnwrap(folder)] {
            guard case .quickLook(let supplied) = Preview.load(.init(title: "item", source: .file(url)))
            else { return XCTFail("Expected system Quick Look for \(url.lastPathComponent)") }
            XCTAssertEqual(supplied.resolvingSymlinksInPath().path, url.resolvingSymlinksInPath().path)
        }
        let inaccessible = URL(string: "file://example.invalid/document.pdf")!
        guard case .unavailable = Preview.load(.init(title: "remote", source: .file(inaccessible)))
        else { return XCTFail("Remote file authority must not be read as a local path") }
        let pipe = folder.appendingPathComponent("pipe.md")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        guard case .unavailable = Preview.load(.init(title: "pipe", source: .file(pipe)))
        else { return XCTFail("A FIFO should be rejected without trying to open it") }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: doc.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: doc.path) }
        if access(doc.path, R_OK) != 0 {
            guard case .unavailable = Preview.load(.init(title: "unreadable", source: .file(doc)))
            else { return XCTFail("Unreadable files should receive an explanation") }
        }
    }

    func testOversizedMarkdownIsReadableWithoutSplittingUTF8OrUTF16Characters() throws {
        let limit = 1024 * 1024
        let partials: [(Data, String)] = [
            (Data([0xef, 0xbb, 0xbf]) + Data(repeating: 65, count: limit - 4) + Data("你末尾".utf8), "AAA"),
            (Data([0xff, 0xfe]) + Data(repeating: 0x41, count: limit - 4) + Data([0x3d, 0xd8, 0x00, 0xde]), "䅁䅁䅁")
        ]
        for (data, start) in partials {
            let url = folder.appendingPathComponent("big.md")
            try data.write(to: url)
            guard case .markdown(let preview) = Preview.load(.init(title: "big", source: .file(url)))
            else { return XCTFail("Large Markdown should show a labeled plain-text excerpt") }
            XCTAssertTrue(preview.string.hasPrefix(start))
            XCTAssertGreaterThan(preview.length, 400_000)
            XCTAssertTrue(preview.string.hasSuffix("可在原应用中阅读完整内容。"))
            XCTAssertTrue(preview.string.contains(L("仅预览文件的前 1 MiB。可在原应用中阅读完整内容。")))
            XCTAssertFalse(preview.string.contains("�"))
            XCTAssertFalse(preview.string.contains("末尾"))
            XCTAssertFalse(preview.string.contains("😀"))
        }
    }

    func testReadingMarkdownDoesNotFetchRemoteImagesOrInlineHTML() throws {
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
        let contacted = expectation(description: "offline markdown")
        contacted.isInverted = true
        listener.newConnectionHandler = { connection in contacted.fulfill(); connection.cancel() }
        listener.start(queue: DispatchQueue(label: "PasteBack.tests.markdown-loopback"))
        guard ready.wait(timeout: .now() + 2) == .success, let port = listener.port else {
            throw XCTSkip("An available loopback listener is required.")
        }
        let address = "http://127.0.0.1:\(port.rawValue)/image.png"
        let source = "![figure](\(address))\n\n<img src=\"\(address)\">"
        let url = folder.appendingPathComponent("offline.md")
        try XCTUnwrap(source.data(using: .utf16)).write(to: url)
        guard case .markdown(let text) = Preview.load(.init(title: "offline", source: .file(url))) else {
            return XCTFail("UTF-16 Markdown should be readable")
        }
        XCTAssertTrue(text.string.contains("figure"))
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.attachment])
            XCTAssertNil(attributes[.imageURL])
        }
        wait(for: [contacted], timeout: 0.2)
    }
}
