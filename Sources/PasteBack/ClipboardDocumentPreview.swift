import AppKit
import Darwin
import PDFKit
import UniformTypeIdentifiers

enum ClipboardDocumentPreview {
    enum Source: Equatable {
        case file(URL)
        case pdf(Data)
    }

    struct Item: Equatable {
        let title: String
        let source: Source
        // Some apps supply both the original file reference and a PDF snapshot.
        fileprivate var fallbackPDF: Data? = nil

        init(title: String, source: Source) {
            self.title = title
            self.source = source
        }
    }

    enum Content {
        case pdf(PDFDocument)
        case markdown(NSAttributedString)
        case quickLook(URL)
        case unavailable(String)
    }

    private static let markdownByteLimit = 1024 * 1024
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    /// Reads only stored pasteboard representations. URLComponents inspects the
    /// literal path without resolving a Finder inode reference on the UI thread.
    static func items(for entry: ClipboardEntry) -> [Item] {
        entry.items.compactMap { formats in
            let pdf = formats.first { $0.type == NSPasteboard.PasteboardType.pdf.rawValue && !$0.data.isEmpty }?.data
            for type in [NSPasteboard.PasteboardType.fileURL, .URL] {
                guard let bytes = formats.first(where: { $0.type == type.rawValue })?.data,
                      let raw = String(data: bytes, encoding: .utf8),
                      let parts = URLComponents(string: raw), parts.scheme?.lowercased() == "file",
                      parts.path.hasPrefix("/") else { continue }
                let name: String
                let url: URL?
                if parts.path.hasPrefix("/.file/id="), ["", "localhost"].contains(parts.host?.lowercased() ?? "") {
                    // Creating an absolute Foundation URL from an inode URI
                    // eagerly resolves it to today's path. A relative URL with
                    // the file root as base preserves the exact inode URI and
                    // leaves resolution to filePathURL when previewing it.
                    url = URL(string: String(parts.percentEncodedPath.dropFirst()),
                              relativeTo: URL(fileURLWithPath: "/", isDirectory: true))
                    let saved = formats.compactMap(\.sourceFilename).first
                    let label = formats.first { $0.type == NSPasteboard.PasteboardType.string.rawValue }
                        .flatMap { String(data: $0.data.prefix(4096), encoding: .utf8) }
                    name = ((saved ?? label ?? "") as NSString).lastPathComponent
                } else {
                    url = parts.url
                    name = (parts.path as NSString).lastPathComponent
                }
                guard let url else { continue }
                var item = Item(title: name.isEmpty ? L("文件") : name, source: .file(url))
                item.fallbackPDF = pdf
                return item
            }
            let rich = formats.contains { format in
                [NSPasteboard.PasteboardType.rtf.rawValue, NSPasteboard.PasteboardType.rtfd.rawValue].contains(format.type)
                    && !format.data.isEmpty
            }
            return rich ? nil : pdf.map { Item(title: L("PDF 文档"), source: .pdf($0)) }
        }
    }

    /// Call on a worker. Transfer the resulting PDFDocument to its PDFView on
    /// the main thread once, after confirming the same file is still selected.
    static func load(_ item: Item) -> Content {
        switch item.source {
        case .pdf(let data):
            return pdf(PDFDocument(data: data))
        case .file(let original):
            let content = loadFile(original)
            if case .unavailable = content, let bytes = item.fallbackPDF,
               case .pdf(let snapshot) = pdf(PDFDocument(data: bytes)) { return .pdf(snapshot) }
            return content
        }
    }

    private static func pdf(_ document: PDFDocument?) -> Content {
        guard let document else { return .unavailable(L("无法读取这份 PDF。")) }
        guard !document.isLocked else { return .unavailable(L("这份 PDF 需要密码，请在原应用中打开。")) }
        return document.pageCount > 0 ? .pdf(document) : .unavailable(L("这份 PDF 没有可预览的页面。"))
    }

    private static func loadFile(_ original: URL) -> Content {
        guard original.isFileURL, ["", "localhost"].contains(original.host?.lowercased() ?? "") else {
            return .unavailable(L("无法离线预览这个文件地址。"))
        }
        guard let path = (original as NSURL).filePathURL else { return .unavailable(L("找不到原文件。")) }
        let url = path.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .unavailable(L("找不到原文件。")) }
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { return .unavailable(L("请先在访达中下载这个文件。")) }
        guard access(url.path, R_OK) == 0 else { return .unavailable(L("没有读取这个文件的权限。")) }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFDIR { return .quickLook(url) }
        guard kind == S_IFREG else { return .unavailable(L("这个项目没有可预览的文件内容。")) }

        let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" || type?.conforms(to: .pdf) == true { return pdf(PDFDocument(url: url)) }
        guard markdownExtensions.contains(ext) || type?.identifier == "net.daringfireball.markdown" else {
            return .quickLook(url)
        }
        // Bound the read even if the file grows or is replaced after inspection.
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return .unavailable(L("无法读取这个文件。")) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { return .unavailable(L("文件尚未在本机可用。")) }
        guard let data = try? file.read(upToCount: markdownByteLimit + 1) ?? Data() else {
            return .unavailable(L("无法读取这个文件。"))
        }
        let partial = data.count > markdownByteLimit
        guard let source = decodedMarkdown(data.prefix(markdownByteLimit), partial: partial),
              !source.utf8.contains(0) else { return .unavailable(L("无法识别这份 Markdown 文件的文字编码。")) }
        if partial {
            let preview = NSMutableAttributedString(string: source, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                                                                                 .foregroundColor: NSColor.labelColor])
            preview.append(NSAttributedString(string: "\n\n" + L("仅预览文件的前 1 MiB。可在原应用中阅读完整内容。"),
                attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
            return .markdown(preview)
        }
        return .markdown(markdown(source))
    }

    private static func decodedMarkdown(_ bytes: Data, partial: Bool) -> String? {
        let source: Data
        let encoding: String.Encoding
        if bytes.starts(with: [0xff, 0xfe]) || bytes.starts(with: [0xfe, 0xff]) {
            encoding = bytes.first == 0xff ? .utf16LittleEndian : .utf16BigEndian
            source = bytes.dropFirst(2)
        } else {
            encoding = .utf8
            source = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? bytes.dropFirst(3) : bytes
        }
        // A byte cap may split the last UTF-8 scalar or UTF-16 surrogate pair.
        let maxSuffix = partial ? min(3, source.count) : 0
        for count in 0...maxSuffix {
            let candidate = source.dropLast(count)
            if encoding != .utf8 && !candidate.count.isMultiple(of: 2) { continue }
            if let value = String(data: candidate, encoding: encoding) { return value }
        }
        return nil
    }

    private struct Block {
        var id: Int?
        var heading = 0
        var isCode = false
        var isQuote = false
        var isTableHeader = false
        var column = 0
        var listItem: Int?
        var marker = ""

        init(_ intent: PresentationIntent?) {
            guard let parts = intent?.components else { return }
            id = parts.first?.identity
            var listDepth = 0
            for (index, part) in parts.enumerated() {
                switch part.kind {
                case .header(let level): heading = level
                case .codeBlock: isCode = true
                case .blockQuote: isQuote = true
                case .tableCell(let index): column = index
                case .tableHeaderRow: isTableHeader = true
                case .listItem(let ordinal):
                    listDepth += 1
                    if listItem == nil {
                        listItem = part.identity
                        if index + 1 < parts.count, case .orderedList = parts[index + 1].kind {
                            marker = "\(ordinal). "
                        } else {
                            marker = "• "
                        }
                    }
                default: break
                }
            }
            if listDepth > 1 { marker = String(repeating: "  ", count: listDepth - 1) + marker }
        }
    }

    private static func markdown(_ source: String) -> NSAttributedString {
        // Foundation supplies semantic text and inline intents. Copy only text
        // and display attributes into TextKit, so image URLs and raw HTML never
        // become resource requests or file-backed text attachments.
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]
        guard let parsed = try? AttributedString(markdown: source, options: .init(allowsExtendedAttributes: false),
                                                 baseURL: nil) else { return NSAttributedString(string: source, attributes: plain) }
        let output = NSMutableAttributedString()
        var previous = Block(nil)
        for run in parsed.runs {
            let block = Block(run.presentationIntent)
            let inline = run.inlinePresentationIntent ?? []
            if previous.id != block.id || output.length == 0 {
                if output.length > 0 {
                    if block.column > 0 {
                        output.append(NSAttributedString(string: "\t", attributes: plain))
                    } else if output.mutableString.character(at: output.length - 1) != 10 {
                        output.append(NSAttributedString(string: "\n", attributes: plain))
                    }
                }
                if block.listItem != previous.listItem, !block.marker.isEmpty {
                    output.append(NSAttributedString(string: block.marker, attributes: plain))
                }
            }
            previous = block
            let size: CGFloat = block.heading > 0 ? max(16, 29 - CGFloat(block.heading) * 2) : 15
            let weight: NSFont.Weight = block.heading > 0 || block.isTableHeader || inline.contains(.stronglyEmphasized) ? .bold : .regular
            var font = block.isCode || inline.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
                                                              : NSFont.systemFont(ofSize: size, weight: weight)
            if inline.contains(.emphasized) {
                font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.italic)),
                              size: size) ?? font
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = block.isCode || block.listItem != nil ? 2 : 6
            paragraph.headIndent = block.isQuote ? 16 : 0
            paragraph.firstLineHeadIndent = paragraph.headIndent
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: block.isQuote ? NSColor.secondaryLabelColor : .labelColor,
                                                              .paragraphStyle: paragraph]
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, ["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                attributes[.link] = link
                attributes[.foregroundColor] = NSColor.linkColor
            }
            var value = String(parsed.characters[run.range])
            if inline.contains(.softBreak) || inline.contains(.lineBreak) { value = "\n" }
            if run.imageURL != nil, value == "\u{fffc}" { value = L("［图片］") }
            output.append(NSAttributedString(string: value, attributes: attributes))
        }
        return output.length == 0 ? NSAttributedString(string: source, attributes: plain) : NSAttributedString(attributedString: output)
    }
}
