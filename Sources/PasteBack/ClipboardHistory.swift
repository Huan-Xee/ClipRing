import AppKit
import ImageIO

struct ClipboardSource: Codable, Hashable {
    enum Attribution: String, Codable { case declared, inferred }
    let bundleIdentifier: String
    let displayName: String
    let attribution: Attribution
}

struct ClipboardEntry: Codable, Identifiable {
    enum ContentKind: String, CaseIterable { case text, image, file, other }
    struct Representation: Codable, Equatable {
        let type: String
        let data: Data
        // Display metadata is never written as an additional pasteboard flavor.
        var sourceFilename: String? = nil
    }

    let id: UUID
    let date: Date
    private let titleLabel: Label
    private let subtitleLabel: Label
    var title: String { titleLabel.display }
    var subtitle: String { subtitleLabel.display }
    let symbolName: String
    let items: [[Representation]]
    let source: ClipboardSource?
    let contentKind: ContentKind
    fileprivate(set) var isFavorite: Bool

    var byteCount: Int { items.reduce(0) { $0 + $1.reduce(0) { $0 + $1.data.count } } }

    // Keep captured content separate from interface labels. Existing entries can
    // change language without parsing their bitmap or rewriting their payload.
    private enum Label {
        case verbatim(String)
        case interface(String)
        case images(name: String?, count: Int)
        case files(name: String?, count: Int)
        case size(bytes: Int, width: Int?, height: Int?)

        var display: String {
            switch self {
            case .verbatim(let value): return value
            case .interface(let key): return L(key)
            case let .images(name, count):
                if count == 1 { return name ?? L("图片") }
                if let name { return L("%@ 等 %lld 张图片", name, Int64(count)) }
                return L("%lld 张图片", Int64(count))
            case let .files(name, count):
                if count == 1 { return name ?? L("文件") }
                if let name { return L("%@ 等 %lld 个文件", name, Int64(count)) }
                return L("%lld 个文件", Int64(count))
            case let .size(bytes, width, height):
                let size = Int64(bytes).formatted(.byteCount(style: .file).locale(AppLanguage.currentLocale))
                if let width, let height {
                    return L("%lld × %lld · %@", Int64(width), Int64(height), size)
                }
                return size
            }
        }
    }

    private static func kind(of items: [[Representation]], symbolName: String) -> ContentKind {
        if symbolName == "photo" { return .image }
        // A Finder selection is a file even when the owner also supplies its name as text.
        for formats in items {
            for format in formats where format.type == NSPasteboard.PasteboardType.fileURL.rawValue || format.type == NSPasteboard.PasteboardType.URL.rawValue {
                if String(decoding: format.data.prefix(5), as: UTF8.self).lowercased() == "file:" { return .file }
            }
        }
        func has(_ type: NSPasteboard.PasteboardType) -> Bool {
            items.contains { $0.contains { $0.type == type.rawValue } }
        }
        if has(.rtf) || has(.rtfd) || has(.html) { return .text }
        if has(.pdf) { return .file }
        if has(.string) || has(.URL) || has(.tabularText) || has(.multipleTextSelection) { return .text }
        return .other
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, title, subtitle, symbolName, items, isFavorite, source
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var items = try values.decode([[Representation]].self, forKey: .items)
        // Older snapshots sometimes kept a real image filename only in the title.
        if items.count == 1, ClipboardImage.displayName(items[0]) == nil,
           let savedName = ClipboardImage.imageFilename(try values.decodeIfPresent(String.self, forKey: .title)),
           ClipboardImage.bitmap(items[0]) != nil || ClipboardImage.fileReference(items[0]) != nil {
            items[0] = ClipboardImage.savingName(savedName, in: items[0])
        }
        self.init(items: items, date: try values.decode(Date.self, forKey: .date),
                  id: try values.decode(UUID.self, forKey: .id),
                  isFavorite: try values.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
                  source: try? values.decode(ClipboardSource.self, forKey: .source))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(date, forKey: .date)
        try values.encode(items, forKey: .items)
        try values.encode(isFavorite, forKey: .isFavorite)
        try values.encodeIfPresent(source, forKey: .source)
        // Retain the established plist shape for older versions of PasteBack.
        try values.encode(title, forKey: .title)
        try values.encode(subtitle, forKey: .subtitle)
        try values.encode(symbolName, forKey: .symbolName)
    }

    init(items: [[Representation]], date: Date = Date(), id: UUID = UUID(), isFavorite: Bool = false,
         source: ClipboardSource? = nil) {
        self.id = id
        self.date = date
        self.items = items
        self.isFavorite = isFavorite
        self.source = source
        let all = items.flatMap { $0 }

        func first(_ type: NSPasteboard.PasteboardType) -> Data? {
            all.first { $0.type == type.rawValue }?.data
        }
        let bitmaps = items.compactMap(ClipboardImage.bitmap)
        if let bitmap = bitmaps.first, bitmaps.count == items.count,
           items.count == 1 || items.allSatisfy({ ClipboardImage.fileReference($0) == nil }) {
            let name = ClipboardImage.displayName(items[0])
            titleLabel = .images(name: name, count: items.count)
            let image = CGImageSourceCreateWithData(bitmap.data as CFData, nil)
            let properties = image.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
            subtitleLabel = .size(bytes: bitmap.data.count, width: properties?[kCGImagePropertyPixelWidth] as? Int,
                                  height: properties?[kCGImagePropertyPixelHeight] as? Int)
            symbolName = "photo"
        } else if items.count == 1, ClipboardImage.hasImageName(all) {
            titleLabel = .images(name: ClipboardImage.displayName(all), count: 1)
            subtitleLabel = .interface("图片文件")
            symbolName = "photo"
        } else if let name = items.compactMap(ClipboardImage.fileName).first {
            titleLabel = .files(name: name.isEmpty ? nil : name, count: items.count)
            subtitleLabel = .files(name: nil, count: items.count)
            symbolName = items.count == 1 ? "doc" : "doc.on.doc"
        } else if let data = first(.string) ?? first(.URL) ?? first(.tabularText), !data.isEmpty {
            let preview = String(decoding: data.prefix(1200), as: UTF8.self)
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            titleLabel = preview.isEmpty ? .interface("空白文本") : .verbatim(String(preview.prefix(160)))
            let isLink = first(.URL) != nil || preview.hasPrefix("https://") || preview.hasPrefix("http://")
            let rich = first(.rtf) != nil || first(.rtfd) != nil || first(.html) != nil
            subtitleLabel = .interface(isLink ? "链接" : (rich ? "富文本" : "文本"))
            symbolName = isLink ? "link" : "text.alignleft"
        } else {
            let isPDF = first(.pdf) != nil
            titleLabel = .interface(isPDF ? "PDF 文档" : "富文本")
            subtitleLabel = .size(bytes: all.reduce(0) { $0 + $1.data.count }, width: nil, height: nil)
            symbolName = isPDF ? "doc" : "textformat"
        }
        contentKind = Self.kind(of: items, symbolName: symbolName)
    }
}

final class ClipboardHistory {
    static let entryLimit = 40
    static let singleByteLimit = 8 * 1024 * 1024
    static let totalByteLimit = 32 * 1024 * 1024

    private static let allowedTypes = Set([
        NSPasteboard.PasteboardType.string, .fileURL, .URL, .html, .rtf, .rtfd,
        .pdf, .tabularText, .multipleTextSelection
    ].map(\.rawValue))

    private static let privateTypes: Set<String> = [
        "org.nspasteboard.concealedtype", "org.nspasteboard.transienttype", "org.nspasteboard.autogeneratedtype",
        "com.agilebits.onepassword", "com.agilebits.onepassword.private", "com.typeit4me.clipping", "de.petermaurer.transientpasteboardtype"
    ]
    private static let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    private static let remoteType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")

    private(set) var entries: [ClipboardEntry] = []
    var onEntriesChanged: (([ClipboardEntry]) -> Void)?
    private let board: NSPasteboard
    private let directory: URL
    private let diskQueue = DispatchQueue(label: "PasteBack.history-storage", qos: .utility)
    private let imageQueue = DispatchQueue(label: "PasteBack.image-preparation", qos: .userInitiated)
    private var timer: Timer?
    private var lastChange: Int?
    private var retryChange: Int?
    private var retryCount = 0
    private let frontmost: () -> ClipboardSource?
    private let notifications: NotificationCenter
    private let sampleTime: () -> TimeInterval
    private let retentionDuration: () -> TimeInterval?
    private var nextExpiry: TimeInterval?
    private var activationObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var previousForeground: ClipboardSource?
    private var previousPoll: TimeInterval?
    private var inferredSource: ClipboardSource?
    private let appNames = NSCache<NSString, NSString>()

    init(pasteboard: NSPasteboard = .general, directory: URL? = nil,
         frontmost: (() -> ClipboardSource?)? = nil, activationNotifications: NotificationCenter? = nil,
         sampleTime: @escaping () -> TimeInterval = { Date.timeIntervalSinceReferenceDate },
         retentionDuration: @escaping () -> TimeInterval? = { nil }) {
        board = pasteboard
        self.frontmost = frontmost ?? (pasteboard.name == .general ? Self.foregroundSource : { nil })
        notifications = activationNotifications ?? NSWorkspace.shared.notificationCenter
        self.sampleTime = sampleTime
        self.retentionDuration = retentionDuration
        appNames.countLimit = 128
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClipRing/History", isDirectory: true)
        restore()
    }

    func start() {
        guard timer == nil else { return }
        activationObserver = notifications.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.previousForeground = nil
            self.inferredSource = nil
            self.expireIfDue(at: self.sampleTime())
        }
        wakeObserver = notifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applyRetentionPolicy()
        }
        lastChange = board.changeCount
        previousForeground = frontmost()
        previousPoll = sampleTime()
        let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refresh() }
        timer = poll
        RunLoop.main.add(poll, forMode: .common)
        applyRetentionPolicy()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let activationObserver { notifications.removeObserver(activationObserver) }
        activationObserver = nil
        if let wakeObserver { notifications.removeObserver(wakeObserver) }
        wakeObserver = nil
        previousForeground = nil
        previousPoll = nil
        inferredSource = nil
        diskQueue.sync {}
    }

    deinit {
        if let activationObserver { notifications.removeObserver(activationObserver) }
        if let wakeObserver { notifications.removeObserver(wakeObserver) }
    }

    static func isPrivate(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains { privateTypes.contains($0.rawValue.lowercased()) }
    }

    func refresh() {
        let change = board.changeCount
        let active = frontmost()
        let now = sampleTime()
        expireIfDue(at: now)
        let prior = previousForeground
        let lastSample = previousPoll
        previousForeground = active
        previousPoll = now
        guard change != lastChange else { return }
        if retryChange != change {
            // Only infer within a short, uninterrupted observation; after an
            // activation, a sleep or a delayed poll the writer is ambiguous.
            if let active, Self.isExternal(active.bundleIdentifier), active.bundleIdentifier == prior?.bundleIdentifier,
               let lastSample, (0...0.75).contains(now - lastSample) {
                inferredSource = ClipboardSource(bundleIdentifier: active.bundleIdentifier, displayName: active.displayName, attribution: .inferred)
            } else {
                inferredSource = nil
            }
            retryChange = change
            retryCount = 0
        }
        if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
            lastChange = change
            return
        }
        guard let source = board.pasteboardItems, !source.isEmpty else {
            retryCount += 1
            if retryCount >= 3 { lastChange = change }
            return
        }
        lastChange = change
        guard source.count <= 256, !Self.isPrivate(board.types ?? []),
              !source.contains(where: { Self.isPrivate($0.types) }) else { return }

        let content = source.filter { $0.types.contains { $0 != Self.sourceType && $0 != Self.remoteType } }
        guard !content.isEmpty else { return }
        var captured: [[ClipboardEntry.Representation]] = []
        var bytes = 0
        // A Finder multi-selection represents one ordered set of files, even
        // when individual items also advertise a preview icon.
        let fileSelection = content.count > 1 && content.allSatisfy { $0.types.contains(.fileURL) }
        for item in content {
            guard let formats = Self.capture(item, preserveFileSelection: fileSelection,
                                             limit: Self.singleByteLimit - bytes) else { return }
            bytes += formats.reduce(0) { $0 + $1.data.count }
            captured.append(formats)
        }
        // An owner may supply data lazily. Discard a snapshot spanning two owners.
        let writer = copyingSource(source)
        guard board.changeCount == change else { return }
        record(captured, source: writer)
    }

    private static func isExternal(_ identifier: String) -> Bool {
        identifier.caseInsensitiveCompare("local.clipring.app") != .orderedSame
            && identifier.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") != .orderedSame
    }

    private static func foregroundSource() -> ClipboardSource? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              let id = app.bundleIdentifier, isExternal(id) else { return nil }
        return ClipboardSource(bundleIdentifier: id, displayName: app.localizedName ?? id, attribution: .inferred)
    }

    private func copyingSource(_ items: [NSPasteboardItem]) -> ClipboardSource? {
        let marked = items.filter { $0.types.contains(Self.sourceType) }
        if marked.isEmpty {
            guard !items.contains(where: { $0.types.contains(Self.remoteType) }),
                  let inferredSource, frontmost()?.bundleIdentifier == inferredSource.bundleIdentifier else { return nil }
            return inferredSource
        }
        // NSPasteboard.org defines an empty marker as explicitly unknown.
        // Invalid or conflicting declarations likewise cannot identify a writer.
        var declared: String?
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        for item in marked {
            guard let data = item.data(forType: Self.sourceType), (1...255).contains(data.count),
                  let id = String(data: data, encoding: .utf8), id.unicodeScalars.allSatisfy(allowed.contains),
                  Self.isExternal(id), declared == nil || declared?.caseInsensitiveCompare(id) == .orderedSame else { return nil }
            declared = id
        }
        guard let id = declared else { return nil }
        let name: String
        if let active = previousForeground, active.bundleIdentifier.caseInsensitiveCompare(id) == .orderedSame {
            name = active.displayName
        } else if let cached = appNames.object(forKey: id as NSString) {
            name = cached as String
        } else {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
            let installed = running == nil ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) : nil
            let label = installed.map { FileManager.default.displayName(atPath: $0.path) }
            name = running ?? label.map { $0.hasSuffix(".app") ? String($0.dropLast(4)) : $0 } ?? id
            appNames.setObject(name as NSString, forKey: id as NSString)
        }
        return ClipboardSource(bundleIdentifier: id, displayName: name, attribution: .declared)
    }

    private static func capture(_ item: NSPasteboardItem, preserveFileSelection: Bool,
                                limit: Int) -> [ClipboardEntry.Representation]? {
        let types = item.types
        let imageTypes = types.filter { ClipboardImage.isImageType($0.rawValue) }
        if !preserveFileSelection, !imageTypes.isEmpty {
            var hints: [ClipboardEntry.Representation] = []
            for type in [NSPasteboard.PasteboardType.fileURL, .URL] where types.contains(type) {
                if let data = item.data(forType: type), data.count < 16_384 {
                    hints.append(.init(type: type.rawValue, data: data))
                }
            }
            let reference = ClipboardImage.fileReference(hints)
            for type in [ClipboardImage.urlNameType, .string] where types.contains(type) {
                if let label = item.data(forType: type), label.count <= 4096 {
                    hints.append(.init(type: type.rawValue, data: label))
                }
            }
            let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
            if types.contains(filenames), let paths = item.propertyList(forType: filenames) as? [String],
               paths.count == 1, let name = ClipboardImage.imageFilename((paths[0] as NSString).lastPathComponent) {
                hints.insert(.init(type: ClipboardImage.urlNameType.rawValue, data: Data(name.utf8)), at: 0)
            }
            let imageLimit = limit - (reference?.data.count ?? 0)
            let ordered = imageTypes.filter { $0 != .tiff } + imageTypes.filter { $0 == .tiff }
            var oversized = false
            for type in ordered {
                guard let data = item.data(forType: type), !data.isEmpty else { continue }
                guard data.count <= imageLimit else { oversized = true; continue }
                let format = ClipboardEntry.Representation(type: type.rawValue, data: data)
                if let bitmap = ClipboardImage.bitmap([format] + hints) {
                    return ClipboardImage.storedImage(hints, bitmap: bitmap)
                }
            }
            // An oversized bitmap with a fallback label is still an oversized
            // image. A real file reference, when available, can be retained.
            if oversized && reference == nil { return nil }
        }
        var available = limit
        var formats: [ClipboardEntry.Representation] = []
        for type in types where allowedTypes.contains(type.rawValue) {
            guard let data = item.data(forType: type), !data.isEmpty else { continue }
            guard data.count <= available else { return nil }
            available -= data.count
            formats.append(.init(type: type.rawValue, data: data))
        }
        return formats.isEmpty ? nil : formats
    }

    func preparePaste(_ entry: ClipboardEntry, forFinder: Bool,
                      completion: @escaping ([[ClipboardEntry.Representation]]) -> Void) {
        expireIfDue(at: sampleTime())
        guard let current = entries.first(where: { $0.id == entry.id }) else {
            completion([])
            return
        }
        imageQueue.async { [weak self] in
            var staged: ClipboardFileDrag?
            let items = ClipboardImage.forPaste(current.items, forFinder: forFinder) { staged = $0 }
            let export = staged
            DispatchQueue.main.async { [weak self] in
                guard let self else { completion([]); return }
                self.expireIfDue(at: self.sampleTime())
                guard let latest = self.entries.first(where: { $0.id == current.id }) else { completion([]); return }
                if latest.date != current.date || latest.items != current.items {
                    self.preparePaste(latest, forFinder: forFinder, completion: completion)
                } else {
                    export?.finish(copied: true, writers: [])
                    completion(items)
                }
            }
        }
    }

    func copyToPasteboard(_ entry: ClipboardEntry, forFinder: Bool = false) -> Bool {
        let current = entries.first { $0.id == entry.id } ?? entry
        let now = sampleTime()
        expireIfDue(at: now)
        if !current.isFavorite, let duration = validRetentionDuration,
           current.date.timeIntervalSinceReferenceDate + duration <= now { return false }
        var staged: ClipboardFileDrag?
        let items = ClipboardImage.forPaste(current.items, forFinder: forFinder) { staged = $0 }
        let written = writePreparedItems(items)
        staged?.finish(copied: written, writers: [])
        return written
    }

    func writePreparedItems(_ items: [[ClipboardEntry.Representation]]) -> Bool {
        var result: [NSPasteboardItem] = []
        for formats in items {
            let item = NSPasteboardItem()
            guard !formats.isEmpty else { return false }
            for format in formats {
                guard item.setData(format.data, forType: .init(format.type)) else { return false }
            }
            result.append(item)
        }
        guard !result.isEmpty else { return false }
        let change = board.clearContents()
        let success = board.writeObjects(result)
        // clearContents acquires ownership, which advances changeCount. If another
        // app takes ownership in the meantime, leave its new count for the poller.
        lastChange = change
        return success
    }

    func clear() {
        entries.removeAll()
        nextExpiry = nil
        lastChange = board.changeCount
        let folder = directory
        diskQueue.sync {
            for file in Self.recordFiles(in: folder) { Self.removeFile(file) }
        }
        onEntriesChanged?(entries)
    }

    func toggleFavorite(_ id: UUID) {
        expireIfDue(at: sampleTime())
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isFavorite.toggle()
        persist(entries[index])
    }

    func delete(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries.remove(at: index)
        let url = fileURL(id)
        diskQueue.sync { Self.removeFile(url) }
        onEntriesChanged?(entries)
    }

    private func record(_ items: [[ClipboardEntry.Representation]], source: ClipboardSource?) {
        let reference = items.count == 1 ? ClipboardImage.fileReference(items[0]) : nil
        let existing = entries.firstIndex { entry in
            entry.items == items || (reference != nil && entry.items.count == 1 && ClipboardImage.fileReference(entry.items[0]) == reference)
        }
        let previous = existing.map { entries.remove(at: $0) }
        let entry = ClipboardEntry(items: items, date: Date(timeIntervalSinceReferenceDate: sampleTime()),
                                   id: previous?.id ?? UUID(), isFavorite: previous?.isFavorite ?? false, source: source)
        entries.insert(entry, at: 0)
        persist(entry)
        enrichImage(entry, capturePixels: true)
    }

    private func enrichImage(_ entry: ClipboardEntry, capturePixels: Bool) {
        guard entry.items.count == 1, let formats = entry.items.first else { return }
        let snapshot = capturePixels && ClipboardImage.mayReadImageFile(entry.items)
        let resolve = ClipboardImage.needsResolvedName(formats)
        guard snapshot || resolve else { return }
        imageQueue.async { [weak self] in
            let updated: [[ClipboardEntry.Representation]]
            if snapshot, let captured = ClipboardImage.snapshotFile(entry.items) {
                updated = captured
            } else if resolve, let name = ClipboardImage.resolvedName(formats) {
                updated = [ClipboardImage.savingName(name, in: formats)]
            } else { return }
            DispatchQueue.main.async {
                guard let self, let index = self.entries.firstIndex(where: { $0.id == entry.id && $0.date == entry.date }) else { return }
                let enriched = ClipboardEntry(items: updated, date: entry.date, id: entry.id,
                                              isFavorite: self.entries[index].isFavorite, source: self.entries[index].source)
                self.entries[index] = enriched
                self.persist(enriched)
            }
        }
    }

    // Apply settings immediately. File removals follow all preceding writes
    // on the same queue, before an observer can save another copy.
    func applyRetentionPolicy() {
        let removed = trimOrdinaryEntries()
        guard !removed.isEmpty else { return }
        diskQueue.sync { removed.forEach(Self.removeFile) }
        onEntriesChanged?(entries)
    }

    private func expireIfDue(at now: TimeInterval) {
        if let nextExpiry, now >= nextExpiry { applyRetentionPolicy() }
    }

    private var validRetentionDuration: TimeInterval? {
        retentionDuration().flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    // Entries are newest-first. Only unexpired, ordinary rows consume either
    // automatic capacity budget. Idle polling needs only the next deadline.
    private func trimOrdinaryEntries() -> [URL] {
        var count = 0
        var bytes = 0
        var removed: [URL] = []
        let duration = validRetentionDuration
        let now = sampleTime()
        nextExpiry = nil
        entries.removeAll { entry in
            guard !entry.isFavorite else { return false }
            let deadline = duration.map { entry.date.timeIntervalSinceReferenceDate + $0 }
            if let deadline, deadline <= now {
                removed.append(fileURL(entry.id))
                return true
            }
            count += 1
            bytes += entry.byteCount
            if count <= Self.entryLimit, bytes <= Self.totalByteLimit {
                if let deadline { nextExpiry = min(nextExpiry ?? deadline, deadline) }
                return false
            }
            removed.append(fileURL(entry.id))
            return true
        }
        return removed
    }

    private func persist(_ entry: ClipboardEntry) {
        let obsolete = trimOrdinaryEntries()
        let folder = directory
        let target = fileURL(entry.id)
        diskQueue.async {
            defer { obsolete.forEach(Self.removeFile) }
            guard !obsolete.contains(target) else { return }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try encoder.encode(entry).write(to: target, options: .atomic)
            } catch {
                NSLog("PasteBack could not persist a clipboard record (code %ld).", (error as NSError).code)
            }
        }
        onEntriesChanged?(entries)
    }

    private func fileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("plist")
    }

    private static func recordFiles(in folder: URL) -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: folder,
             includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])
        return (files ?? []).filter { $0.pathExtension == "plist" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    private static func removeFile(_ url: URL) {
        do { try FileManager.default.removeItem(at: url) }
        catch { NSLog("PasteBack could not remove a clipboard record (code %ld).", (error as NSError).code) }
    }

    private func restore() {
        for url in Self.recordFiles(in: directory) {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= Self.singleByteLimit + 256 * 1024,
                  let data = try? Data(contentsOf: url),
                  let entry = try? PropertyListDecoder().decode(ClipboardEntry.self, from: data),
                  fileURL(entry.id).lastPathComponent == url.lastPathComponent,
                  !entry.items.isEmpty, entry.byteCount <= Self.singleByteLimit else {
                Self.removeFile(url)
                continue
            }
            entries.append(entry)
        }
        entries.sort { $0.date > $1.date }
        trimOrdinaryEntries().forEach(Self.removeFile)
        for entry in entries { enrichImage(entry, capturePixels: false) }
    }
}
