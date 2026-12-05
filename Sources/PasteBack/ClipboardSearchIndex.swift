import AppKit
import ImageIO
import Vision

struct ClipboardSearchResult {
    let entry: ClipboardEntry
    let detail: String
    var highlightRegions: [CGRect] = []
    var previewItemIndex = 0
}

private struct SearchField {
    enum Kind { case content, filename, link, ocr }
    let value: NSString
    let kind: Kind
    let imageLine: ImageLine?

    struct ImageLine {
        let itemIndex: Int
        let bounds: CGRect
    }

    init(_ value: String, _ kind: Kind, imageLine: ImageLine? = nil) {
        self.value = value as NSString
        self.kind = kind
        self.imageLine = imageLine
    }

    func snippet(around match: NSRange) -> String {
        let start = max(0, match.location - 25)
        let end = min(value.length, max(start + 100, match.location + min(match.length, 100)))
        let range = value.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let fragment = value.substring(with: range).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let snippet = (range.location > 0 ? "…" : "") + fragment + (NSMaxRange(range) < value.length ? "…" : "")
        return kind == .ocr ? L("图片文字 · %@", snippet) : snippet
    }
}

// The application owns this index on its main thread. Only rich-text extraction,
// file-reference resolution, and Vision recognition run on the background queue.
final class ClipboardSearchIndex {
    var onUpdate: (() -> Void)?
    var isIndexing: Bool { !pending.isEmpty }

    private var entries: [ClipboardEntry] = []
    private var fields: [UUID: [SearchField]] = [:]
    private var pending: [UUID: ExtractionOperation] = [:]
    private var queryWork: BlockOperation?
    private let queryQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.search-matching"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "PasteBack.search-extraction"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    func update(_ latest: [ClipboardEntry]) {
        invalidateQuery()
        let old = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let live = Set(latest.map(\.id))
        for id in old.keys where !live.contains(id) {
            pending.removeValue(forKey: id)?.cancel()
            fields.removeValue(forKey: id)
        }
        entries = latest.sorted { $0.date > $1.date }
        for entry in entries {
            if let prior = old[entry.id], prior.items == entry.items { continue }
            pending.removeValue(forKey: entry.id)?.cancel()
            fields[entry.id] = Self.immediateFields(entry)
            guard ExtractionOperation.isNeeded(entry) else { continue }
            let operation = ExtractionOperation(entry: entry) { [weak self] work, extra in
                DispatchQueue.main.async {
                    guard let self, self.pending[work.id] === work else { return }
                    self.pending.removeValue(forKey: work.id)
                    self.invalidateQuery()
                    self.fields[work.id, default: []].append(contentsOf: extra)
                    self.onUpdate?()
                }
            }
            pending[entry.id] = operation
            workers.addOperation(operation)
        }
        onUpdate?()
    }

    deinit {
        workers.cancelAllOperations()
        queryQueue.cancelAllOperations()
    }

    private func invalidateQuery() {
        queryWork?.cancel()
        queryWork = nil
    }

    private static func immediateFields(_ entry: ClipboardEntry) -> [SearchField] {
        var result: [SearchField] = []
        for item in entry.items {
            let filename = ClipboardImage.fileName(item) ?? ""
            if !filename.isEmpty { result.append(SearchField(filename, .filename)) }
            var content: String?
            for type in [NSPasteboard.PasteboardType.string, .tabularText] {
                guard let data = item.first(where: { $0.type == type.rawValue })?.data,
                      let text = String(data: data, encoding: .utf8), !text.isEmpty else { continue }
                content = text
                if text != filename { result.append(SearchField(text, .content)) }
                break
            }
            if let data = item.first(where: { $0.type == NSPasteboard.PasteboardType.URL.rawValue })?.data,
               ClipboardImage.fileReference(item) == nil, let link = String(data: data, encoding: .utf8),
               !link.isEmpty, link != content {
                result.append(SearchField(link, .link))
            }
        }
        return result
    }

    func search(_ query: String, completion: @escaping ([ClipboardSearchResult]) -> Void) {
        invalidateQuery()
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if tokens.isEmpty {
            completion(entries.map { ClipboardSearchResult(entry: $0, detail: $0.subtitle) })
            return
        }
        // Copy-on-write snapshots isolate background matching from the next
        // clipboard copy, OCR completion, or clear. Never wait on the event tap.
        let records = entries
        let documents = fields
        let work = BlockOperation()
        work.addExecutionBlock { [weak self, weak work] in
            guard let work, !work.isCancelled else { return }
            let matches = Self.match(tokens, in: records, fields: documents, cancelled: { work.isCancelled })
            DispatchQueue.main.async {
                guard let self, self.queryWork === work, !work.isCancelled else { return }
                self.queryWork = nil
                completion(matches)
            }
        }
        queryWork = work
        queryQueue.addOperation(work)
    }

    func results(for query: String) -> [ClipboardSearchResult] {
        Self.match(query.split(whereSeparator: { $0.isWhitespace }).map(String.init),
                   in: entries, fields: fields, cancelled: { false })
    }

    private static func match(_ tokens: [String], in records: [ClipboardEntry],
                              fields: [UUID: [SearchField]], cancelled: () -> Bool) -> [ClipboardSearchResult] {
        if tokens.isEmpty { return records.map { ClipboardSearchResult(entry: $0, detail: $0.subtitle) } }
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var matches: [ClipboardSearchResult] = []
        for entry in records {
            let values = fields[entry.id] ?? []
            var detail: String?
            var allFound = true
            for token in tokens {
                if cancelled() { return [] }
                var found = false
                for field in values {
                    if cancelled() { return [] }
                    let range = field.value.range(of: token, options: options)
                    if range.location != NSNotFound {
                        if detail == nil { detail = field.snippet(around: range) }
                        found = true
                        break
                    }
                }
                if !found, entry.title.range(of: token, options: options) == nil {
                    allFound = false
                    break
                }
            }
            guard allFound else { continue }
            var result = ClipboardSearchResult(entry: entry, detail: detail ?? entry.subtitle)
            for field in values {
                if cancelled() { return [] }
                guard let line = field.imageLine,
                      result.highlightRegions.isEmpty || result.previewItemIndex == line.itemIndex,
                      tokens.contains(where: { field.value.range(of: $0, options: options).location != NSNotFound })
                else { continue }
                result.previewItemIndex = line.itemIndex
                result.highlightRegions.append(line.bounds)
            }
            matches.append(result)
        }
        return matches
    }
}

private final class ExtractionOperation: Operation, @unchecked Sendable {
    let id: UUID
    private let lock = NSLock()
    private var input: ClipboardEntry?
    private var activeRequest: VNRecognizeTextRequest?
    private let finish: (ExtractionOperation, [SearchField]) -> Void

    init(entry: ClipboardEntry, finish: @escaping (ExtractionOperation, [SearchField]) -> Void) {
        id = entry.id
        input = entry
        self.finish = finish
    }

    private static let richTypes = Set([NSPasteboard.PasteboardType.rtf, .rtfd, .html].map(\.rawValue))

    static func isNeeded(_ entry: ClipboardEntry) -> Bool {
        entry.items.contains { item in
            item.contains { ClipboardImage.isImageType($0.type) || $0.type == NSPasteboard.PasteboardType.fileURL.rawValue }
                || richFormat(item) != nil || ClipboardImage.fileReference(item) != nil
        }
    }

    private static func richFormat(_ item: [ClipboardEntry.Representation]) -> ClipboardEntry.Representation? {
        if item.contains(where: { $0.type == NSPasteboard.PasteboardType.string.rawValue }) { return nil }
        return item.first { richTypes.contains($0.type) }
    }

    override func cancel() {
        super.cancel()
        lock.lock()
        input = nil
        let request = activeRequest
        lock.unlock()
        request?.cancel()
    }

    override func main() {
        lock.lock()
        let entry = input
        input = nil
        lock.unlock()
        guard let entry, !isCancelled else { return }
        var extra: [SearchField] = []
        for (itemIndex, item) in entry.items.enumerated() {
            guard !isCancelled else { return }
            autoreleasepool {
                if let file = ClipboardImage.fileReference(item),
                   let url = URL(dataRepresentation: file.data, relativeTo: nil),
                   url.host == nil || url.host == "" || url.host == "localhost",
                   url.path.hasPrefix("/.file/id="), let name = (url as NSURL).filePathURL?.lastPathComponent,
                   !name.isEmpty, name != ClipboardImage.fileName(item) {
                    extra.append(SearchField(name, .filename))
                }
                if let format = Self.richFormat(item), let rich = Self.richText(format), !rich.isEmpty {
                    extra.append(SearchField(rich, .content))
                }
                let image = ClipboardImage.bitmap(item) ?? (entry.items.count == 1 ? ClipboardImage.snapshotFile([item])?.first?.first : nil)
                if let image, !isCancelled, let lines = recognize(image.data, itemIndex: itemIndex) {
                    extra.append(contentsOf: lines)
                }
            }
        }
        if !isCancelled { finish(self, extra) }
    }

    private static func richText(_ format: ClipboardEntry.Representation) -> String? {
        switch NSPasteboard.PasteboardType(format.type) {
        case .rtf:
            return NSAttributedString(rtf: format.data, documentAttributes: nil)?.string
        case .rtfd:
            return NSAttributedString(rtfd: format.data, documentAttributes: nil)?.string
        case .html:
            // XMLDocument's HTML parser reads text nodes without running scripts,
            // loading linked images, or invoking the WebKit HTML importer.
            let options: XMLNode.Options = [.documentTidyHTML, .nodeLoadExternalEntitiesNever]
            let doc: XMLDocument?
            if let html = String(data: format.data, encoding: .utf8) {
                doc = try? XMLDocument(xmlString: html, options: options)
            } else {
                doc = try? XMLDocument(data: format.data, options: options)
            }
            let visible = "//text()[not(ancestor::*[local-name()='script' or local-name()='style' or local-name()='head'])]"
            guard let nodes = try? doc?.nodes(forXPath: visible) else { return nil }
            return nodes.compactMap(\.stringValue).joined(separator: " ")
        default:
            return nil
        }
    }

    private func recognize(_ data: Data, itemIndex: Int) -> [SearchField]? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary), !isCancelled else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.005
        if let supported = try? request.supportedRecognitionLanguages() {
            let wanted = ["zh-Hans", "en-US", "zh-Hant"].filter { supported.contains($0) }
            if !wanted.isEmpty { request.recognitionLanguages = wanted }
        }
        lock.lock()
        guard !isCancelled else { lock.unlock(); return nil }
        activeRequest = request
        lock.unlock()
        defer {
            lock.lock()
            activeRequest = nil
            lock.unlock()
        }
        do { try VNImageRequestHandler(cgImage: image).perform([request]) }
        catch { return nil }
        return request.results?.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            return SearchField(text, .ocr, imageLine: .init(itemIndex: itemIndex, bounds: observation.boundingBox))
        }
    }
}
