import AppKit

enum ClipboardTextPreview {
    static func content(for entry: ClipboardEntry) -> NSAttributedString? {
        content(for: entry, cancelled: { false })
    }

    /// Call on a preview worker. Native RTF/RTFD and DOM parsing each finish
    /// their current input before cancellation; the caller also checks the
    /// selected entry before handing the immutable result to AppKit on main.
    static func content(for entry: ClipboardEntry, cancelled: () -> Bool) -> NSAttributedString? {
        let output = NSMutableAttributedString()
        for item in entry.items {
            guard !cancelled() else { return nil }
            guard let part = content(of: item, cancelled: cancelled), part.length > 0 else { continue }
            if output.length > 0 { output.append(plain("\n")) }
            output.append(part)
        }
        guard !cancelled(), output.length > 0 else { return nil }
        return NSAttributedString(attributedString: output)
    }

    fileprivate static var base: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor]
    }

    private static func plain(_ string: String) -> NSAttributedString {
        NSAttributedString(string: string, attributes: base)
    }

    private static func content(of item: [ClipboardEntry.Representation], cancelled: () -> Bool) -> NSAttributedString? {
        func bytes(_ type: NSPasteboard.PasteboardType) -> Data? { item.first { $0.type == type.rawValue }?.data }
        if let data = bytes(.rtfd), let text = NSAttributedString(rtfd: data, documentAttributes: nil), text.length > 0 {
            return text
        }
        guard !cancelled() else { return nil }
        if let data = bytes(.rtf), let text = NSAttributedString(rtf: data, documentAttributes: nil), text.length > 0 {
            return text
        }
        guard !cancelled() else { return nil }
        if let data = bytes(.html), let text = OfflineHTML().render(data, cancelled: cancelled) { return text }
        for type in [NSPasteboard.PasteboardType.string, .tabularText, .URL] {
            if let data = bytes(type), let text = String(data: data, encoding: .utf8), !text.isEmpty {
                if type == .URL, URL(string: text)?.isFileURL == true { continue }
                return plain(text)
            }
        }
        if let name = ClipboardImage.fileName(item), !name.isEmpty { return plain(name) }
        return nil
    }
}

// Walk text nodes and convert an allowlist of presentation attributes directly
// into TextKit attributes. Nothing here resolves a resource URL or imports HTML
// with WebKit. Stylesheets, scripts, frames, objects and images cannot load.
private final class OfflineHTML {
    private typealias Attributes = [NSAttributedString.Key: Any]
    private let text = NSMutableAttributedString()
    private var pendingSpace = false
    private var pendingLine = false
    private var listNumbers: [Int?] = []
    private var rowCells: [Int] = []
    private struct Rule {
        let order: Int
        let declarations: String
    }
    private var rules: [String: [Rule]] = [:]
    private enum Step {
        case node(XMLNode, Attributes, Bool)
        case close(String)
    }
    private static let hidden: Set<String> = ["head", "style", "script", "iframe", "frame", "object", "embed", "svg", "math", "template", "noscript"]
    private static let blocks: Set<String> = ["p", "div", "section", "article", "header", "footer", "blockquote", "pre",
        "ul", "ol", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6"]

    func render(_ data: Data, cancelled: () -> Bool) -> NSAttributedString? {
        let options: XMLNode.Options = [.documentTidyHTML, .nodeLoadExternalEntitiesNever, .nodePreserveWhitespace]
        let document: XMLDocument?
        if let utf8 = String(data: data, encoding: .utf8) {
            document = try? XMLDocument(xmlString: utf8, options: options)
        } else {
            document = try? XMLDocument(data: data, options: options)
        }
        guard let root = document?.rootElement(), !cancelled() else { return nil }
        // Keep styles local to this document. Match tags, classes, tag.class and
        // IDs directly, never evaluating imports, URLs or external selectors.
        let sheets = (try? document?.nodes(forXPath: "//*[local-name()='style']")) ?? []
        var order = 0
        for sheet in sheets {
            guard !cancelled() else { return nil }
            let css = (sheet.stringValue ?? "").replacingOccurrences(of: #"/\*[\s\S]*?\*/"#,
                                                                     with: "", options: .regularExpression)
            for rule in css.split(separator: "}") {
                let pair = rule.split(separator: "{", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let declarations = String(pair[1])
                for selector in pair[0].split(separator: ",") {
                    let key = selector.trimmingCharacters(in: .whitespacesAndNewlines)
                    rules[key, default: []].append(Rule(order: order, declarations: declarations))
                }
                order += 1
            }
        }
        var stack: [Step] = [.node(root, ClipboardTextPreview.base, false)]
        while let step = stack.popLast() {
            guard !cancelled() else { return nil }
            switch step {
            case .close(let tag):
                if Self.blocks.contains(tag) { pendingLine = true }
                if tag == "ol" || tag == "ul" { listNumbers.removeLast() }
                if tag == "tr" { rowCells.removeLast() }
            case .node(let node, let attributes, let preformatted):
                if let sibling = node.nextSibling { stack.append(.node(sibling, attributes, preformatted)) }
                if node.kind == .text, let value = node.stringValue {
                    append(value, attributes: attributes, preformatted: preformatted)
                    continue
                }
                guard let element = node as? XMLElement, let tag = element.localName?.lowercased(),
                      !Self.hidden.contains(tag) else { continue }
                if tag == "br" {
                    text.append(NSAttributedString(string: "\n", attributes: attributes))
                    pendingLine = false
                    pendingSpace = false
                    continue
                }
                if tag == "img" {
                    if let alt = element.attribute(forName: "alt")?.stringValue {
                        append(alt, attributes: attributes, preformatted: false)
                    }
                    continue
                }
                if Self.blocks.contains(tag) { pendingLine = true }
                let styled = style(tag, element: element, inherited: attributes)
                if tag == "ol" || tag == "ul" {
                    listNumbers.append(tag == "ol" ? Int(element.attribute(forName: "start")?.stringValue ?? "") ?? 1 : nil)
                } else if tag == "li" {
                    if let index = listNumbers.indices.last, let next = listNumbers[index] {
                        let number = Int(element.attribute(forName: "value")?.stringValue ?? "") ?? next
                        append("\(number). ", attributes: styled, preformatted: false)
                        listNumbers[index] = number < Int.max ? number + 1 : number
                    } else {
                        append("• ", attributes: styled, preformatted: false)
                    }
                } else if tag == "tr" {
                    rowCells.append(0)
                } else if tag == "td" || tag == "th", let index = rowCells.indices.last {
                    if rowCells[index] > 0 {
                        pendingSpace = false
                        pendingLine = false
                        append("\t", attributes: styled, preformatted: true)
                    }
                    rowCells[index] += 1
                }
                stack.append(.close(tag))
                if element.childCount > 0, let first = element.child(at: 0) {
                    stack.append(.node(first, styled, preformatted || tag == "pre"))
                }
            }
        }
        return cancelled() || text.length == 0 ? nil : text
    }

    private func declarations(_ tag: String, element: XMLElement) -> String {
        var parts: [String] = []
        if !rules.isEmpty {
            let classes = (element.attribute(forName: "class")?.stringValue ?? "").split(whereSeparator: { $0.isWhitespace })
            var groups = [["*"], [tag], classes.map { "." + $0 }, classes.map { tag + "." + $0 }]
            if let id = element.attribute(forName: "id")?.stringValue { groups.append(["#" + id]) }
            for group in groups {
                let matches = group.flatMap { rules[$0] ?? [] }.sorted { $0.order < $1.order }
                parts.append(contentsOf: matches.map(\.declarations))
            }
        }
        if let inline = element.attribute(forName: "style")?.stringValue { parts.append(inline) }
        return parts.joined(separator: ";")
    }

    private func append(_ value: String, attributes: Attributes, preformatted: Bool) {
        guard !value.isEmpty else { return }
        let whitespace: CharacterSet = CharacterSet(charactersIn: " \n\r\t\u{000C}")
        let string: String
        if preformatted {
            string = value
        } else {
            let words = value.split { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{000C}" }
            guard !words.isEmpty else { pendingSpace = true; return }
            pendingSpace = pendingSpace || value.unicodeScalars.first.map(whitespace.contains) == true
            string = words.joined(separator: " ")
        }
        if text.length > 0, text.mutableString.character(at: text.length - 1) != 10 {
            if pendingLine { text.append(NSAttributedString(string: "\n", attributes: attributes)) }
            else if pendingSpace { text.append(NSAttributedString(string: " ", attributes: attributes)) }
        }
        text.append(NSAttributedString(string: string, attributes: attributes))
        pendingLine = false
        pendingSpace = !preformatted && value.unicodeScalars.last.map(whitespace.contains) == true
    }

    private func style(_ tag: String, element: XMLElement, inherited: Attributes) -> Attributes {
        var result = inherited
        var font = inherited[.font] as? NSFont ?? .systemFont(ofSize: 15)
        let emphasis: NSFontDescriptor.SymbolicTraits = [.bold, .italic]
        var traits = font.fontDescriptor.symbolicTraits.intersection(emphasis)
        var size = font.pointSize
        switch tag {
        case "strong", "b", "th": traits.insert(.bold)
        case "i", "em": traits.insert(.italic)
        case "u": result[.underlineStyle] = NSUnderlineStyle.single.rawValue
        case "s", "del", "strike": result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        case "pre", "code", "kbd": font = .monospacedSystemFont(ofSize: size, weight: .regular)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            traits.insert(.bold)
            size = [28, 24, 21, 18, 16, 15][(Int(tag.suffix(1)) ?? 6) - 1]
        case "a":
            if let href = element.attribute(forName: "href")?.stringValue, let url = URL(string: href),
               ["https", "http", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                result[.link] = url
                result[.foregroundColor] = NSColor.linkColor
                result[.underlineStyle] = NSUnderlineStyle.single.rawValue
            }
        case "font":
            if let value = element.attribute(forName: "color")?.stringValue, let color = Self.color(value) {
                result[.foregroundColor] = color
            }
        default: break
        }
        let css = declarations(tag, element: element)
        for declaration in css.split(separator: ";") {
            let pair = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pair.count == 2 else { continue }
            let value = pair[1].lowercased()
            let property = pair[0].lowercased()
            switch property {
            case "font-weight" where value == "bold" || (Int(value) ?? 0) >= 600: traits.insert(.bold)
            case "font-weight" where value == "normal" || (Int(value) ?? 999) < 600: traits.remove(.bold)
            case "font-style" where value == "italic" || value == "oblique": traits.insert(.italic)
            case "font-style" where value == "normal": traits.remove(.italic)
            case "font-family":
                for token in pair[1].split(separator: ",") {
                    let family = token.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                    let matching: NSFont?
                    switch family.lowercased() {
                    case "monospace": matching = .monospacedSystemFont(ofSize: size, weight: .regular)
                    case "sans-serif", "system-ui", "-apple-system": matching = .systemFont(ofSize: size)
                    case "serif": matching = NSFont(name: "Times", size: size)
                    default: matching = NSFont(name: family, size: size)
                    }
                    if let matching { font = matching; break }
                }
            case "font-size":
                if value.hasSuffix("px") || value.hasSuffix("pt"), let number = Double(value.dropLast(2)), number.isFinite {
                    size = min(128, max(6, number * (value.hasSuffix("px") ? 0.75 : 1)))
                }
            case "color", "background-color":
                if let color = Self.color(value) { result[property == "color" ? .foregroundColor : .backgroundColor] = color }
            case "text-decoration":
                if value.contains("underline") { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if value.contains("line-through") { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            case "text-align":
                let alignment: [String: NSTextAlignment] = ["left": .left, "right": .right, "center": .center, "justify": .justified]
                if let match = alignment[value] {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = match
                    result[.paragraphStyle] = paragraph.copy()
                }
            default: break
            }
        }
        let desired = font.fontDescriptor.symbolicTraits.subtracting(emphasis).union(traits)
        if desired != font.fontDescriptor.symbolicTraits || size != font.pointSize {
            font = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(desired), size: size) ?? font
        }
        result[.font] = font
        return result
    }

    private static func color(_ css: String) -> NSColor? {
        let value = css.lowercased()
        let named = ["black": "000000", "white": "ffffff", "red": "ff0000", "green": "008000",
                     "blue": "0000ff", "yellow": "ffff00", "gray": "808080", "orange": "ffa500", "purple": "800080"]
        if value.hasPrefix("rgb("), value.hasSuffix(")") {
            let channels = value.dropFirst(4).dropLast().split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard channels.count == 3, channels.allSatisfy({ (0...255).contains($0) }) else { return nil }
            return NSColor(srgbRed: CGFloat(channels[0])/255, green: CGFloat(channels[1])/255, blue: CGFloat(channels[2])/255, alpha: 1)
        }
        guard var hex = named[value] ?? (value.hasPrefix("#") ? String(value.dropFirst()) : nil) else { return nil }
        if hex.count == 3 { hex = hex.map { String(repeating: $0, count: 2) }.joined() }
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(rgb >> 16)/255, green: CGFloat((rgb >> 8) & 255)/255, blue: CGFloat(rgb & 255)/255, alpha: 1)
    }
}
