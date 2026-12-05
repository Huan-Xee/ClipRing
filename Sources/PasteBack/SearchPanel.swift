import AppKit
import Carbon.HIToolbox

private final class SearchWindow: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    var editShortcut: ((NSEvent) -> Bool)?
    var handleClick: ((NSPoint) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, editShortcut?(event) == true || handleKey?(event) == true { return }
        super.sendEvent(event)
        if event.type == .leftMouseDown { handleClick?(event.locationInWindow) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editShortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// Clicking a result keeps the keyboard in the search field for further typing.
private final class SearchTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    var entryForDrag: ((Int) -> ClipboardEntry?)?
    var dragBegan: (() -> Void)?
    var dragEnded: (() -> Void)?
    private var pressedEntry: ClipboardEntry?
    private var pressLocation: NSPoint = .zero
    private var dragEvent: NSEvent?
    private var preparation: BlockOperation?
    private var source: ClipboardFileDraggingSource?
    var isDraggingFiles: Bool { source != nil }
    var isPreparingDrag: Bool { preparation != nil }

    override func mouseDown(with event: NSEvent) {
        cancelPreparation()
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        guard event.clickCount == 1, let entry = entryForDrag?(clicked), ClipboardFileDrag.isCandidate(entry) else {
            super.mouseDown(with: event)
            return
        }
        selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        pressedEntry = entry
        pressLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let entry = pressedEntry else { super.mouseDragged(with: event); return }
        dragEvent = event
        let point = event.locationInWindow
        guard preparation == nil, hypot(point.x - pressLocation.x, point.y - pressLocation.y) >= 4 else { return }
        let task = BlockOperation()
        task.addExecutionBlock { [weak self, weak task] in
            guard let task, !task.isCancelled else { return }
            let prepared = ClipboardFileDrag.prepare(entry, cancelled: { task.isCancelled })
            DispatchQueue.main.async { [weak self, weak task] in
                guard let self, let task, !task.isCancelled, self.preparation === task,
                      let prepared, let event = self.dragEvent, self.window?.isVisible == true,
                      NSEvent.pressedMouseButtons & 1 != 0,
                      self.entryForDrag?(self.selectedRow)?.id == entry.id else { return }
                let source = ClipboardFileDraggingSource(prepared)
                self.cancelPreparation()
                self.source = source
                source.didEnd = { [weak self] in
                    self?.source = nil
                    self?.dragEnded?()
                }
                self.dragBegan?()
                source.begin(in: self, event: event)
            }
        }
        preparation = task
        ClipboardFileDrag.queue.addOperation(task)
    }

    override func mouseUp(with event: NSEvent) {
        if pressedEntry != nil { cancelPreparation() }
        else { super.mouseUp(with: event) }
    }

    func cancelPreparation() {
        preparation?.cancel()
        preparation = nil
        pressedEntry = nil
        dragEvent = nil
    }
}

private final class SearchCell: NSTableCellView {
    private let icon = ClipboardThumbnailView()
    private let name = NSTextField(labelWithString: "")
    private let excerpt = NSTextField(labelWithString: "")
    private let star = NSImageView(image: NSImage(systemSymbolName: "star.fill", accessibilityDescription: L("已收藏")) ?? NSImage())
    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 14, weight: .medium)
        excerpt.font = .systemFont(ofSize: 12)
        for label in [name, excerpt] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        icon.symbolConfiguration = .init(pointSize: 18, weight: .medium)
        icon.installSizeConstraints(iconSide: 36)
        star.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        for child in [icon, name, excerpt, star] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 11),
            name.trailingAnchor.constraint(equalTo: star.leadingAnchor, constant: -5),
            name.bottomAnchor.constraint(equalTo: centerYAnchor),
            excerpt.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            excerpt.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            excerpt.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2),
            star.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            star.centerYAnchor.constraint(equalTo: name.centerYAnchor),
            star.widthAnchor.constraint(equalToConstant: 14)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { tint() } }

    private func tint() {
        let selected = backgroundStyle == .emphasized
        name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        excerpt.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        star.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor
        icon.selected = selected
    }

    func display(_ result: ClipboardSearchResult, thumbnails: ClipboardThumbnailCache) {
        let entry = result.entry
        name.stringValue = entry.title
        name.lineBreakMode = entry.symbolName == "photo" ? .byTruncatingMiddle : .byTruncatingTail
        let detail = result.detail.isEmpty ? entry.subtitle : result.detail
        if let source = entry.source {
            excerpt.stringValue = "\(source.displayName) · \(detail)"
            excerpt.toolTip = source.attribution == .inferred ? L("来源根据复制时的前台应用推断") : L("复制来源：%@", source.displayName)
        } else {
            excerpt.stringValue = detail
            excerpt.toolTip = nil
        }
        star.isHidden = !entry.isFavorite
        setAccessibilityLabel([name.stringValue, excerpt.stringValue, entry.isFavorite ? L("已收藏") : ""]
            .filter { !$0.isEmpty }.joined(separator: L("，")))
        icon.display(entry, cache: thumbnails)
        tint()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        icon.reset()
    }
}

final class SearchPanel: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let window = SearchWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
    private let background = HistoryGlassBackground(frame: .zero)
    private let field = NSSearchField()
    private let table = SearchTable()
    private let scroll = NSScrollView()
    private let scope = NSSegmentedControl(labels: [L("全部"), L("收藏记录")], trackingMode: .selectOne, target: nil, action: nil)
    private let typeFilter = NSPopUpButton()
    private let sourceFilter = NSPopUpButton()
    private let toolbar = NSStackView()
    private var sourceNames: [String: String] = [:]
    private var includesUnknownSource = false
    private let favorite = NSButton(title: L("收藏"), target: nil, action: nil)
    private let delete = NSButton(title: L("删除"), target: nil, action: nil)
    private let preview = ImagePreviewPanel()
    private let textPreview = TextPreviewPanel()
    private let documentPreview = DocumentPreviewPanel()
    private let empty = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let keys = NSTextField(labelWithString: "")
    private var thumbnails = ClipboardThumbnailCache()
    private let onQuery: (String) -> Void
    private let onSubmit: (ClipboardEntry) -> Void
    private let onCancel: () -> Void
    private let onToggleFavorite: (UUID) -> Void
    private let onDelete: (UUID) -> Void
    private var matches: [ClipboardSearchResult] = []
    private var results: [ClipboardSearchResult] = []
    private var isIndexing = false
    private var isReloading = false
    private var initialSelection: UUID?
    private var deletedIDs: Set<UUID> = []
    private var presented = false
    private var outsideMonitor: Any?
    // Keep the AppKit field editor active in both modes so typing can start a query immediately.
    private var editingQuery = false { didSet { updateKeyHints() } }
    private var explicitPreview = false { didSet { updateKeyHints() } }
    private var suppressedImage: UUID?

    init(onQuery: @escaping (String) -> Void, onSubmit: @escaping (ClipboardEntry) -> Void,
         onCancel: @escaping () -> Void, onToggleFavorite: @escaping (UUID) -> Void = { _ in },
         onDelete: @escaping (UUID) -> Void = { _ in }) {
        self.onQuery = onQuery
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        self.onToggleFavorite = onToggleFavorite
        self.onDelete = onDelete
        super.init()
        window.title = L("搜索剪贴板历史")
        window.delegate = self
        window.level = .floating
        window.isFloatingPanel = true
        window.becomesKeyOnlyIfNeeded = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.handleKey = { [weak self] event in self?.handleKey(event) ?? false }
        window.editShortcut = { [weak self] event in self?.handleEditShortcut(event) ?? false }
        window.handleClick = { [weak self] point in self?.handleClick(at: point) }

        let surface = NSView()
        window.contentView = surface
        background.frame = surface.bounds
        background.autoresizingMask = [.width, .height]
        surface.addSubview(background)

        field.controlSize = .large
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = L("搜索文字、文件名或图片中的文字")
        field.setAccessibilityLabel(L("搜索剪贴板历史"))
        field.maximumRecents = 0
        field.delegate = self
        field.focusRingType = .none
        field.toolTip = L("Tab 或 ⌘F 编辑搜索词，↑↓ 返回列表。")

        scope.controlSize = .small
        scope.target = self
        scope.action = #selector(changeScope)
        scope.setAccessibilityLabel(L("搜索范围"))
        for (popup, label, identifier) in [(typeFilter, L("全部类型"), "historyTypeFilter"),
                                           (sourceFilter, L("全部来源"), "historySourceFilter")] {
            popup.controlSize = .small
            popup.addItem(withTitle: label)
            popup.setAccessibilityLabel(popup === typeFilter ? L("按内容类型筛选") : L("按复制来源筛选"))
            popup.identifier = .init(identifier)
            popup.target = self
            popup.action = #selector(changeScope)
            popup.cell?.lineBreakMode = .byTruncatingTail
        }
        let kinds: [(ClipboardEntry.ContentKind, String)] = [(.text, L("文字")), (.image, L("图片")), (.file, L("文件")), (.other, L("其他"))]
        for (kind, title) in kinds {
            typeFilter.addItem(withTitle: title)
            typeFilter.lastItem?.representedObject = kind.rawValue
        }
        sourceFilter.widthAnchor.constraint(lessThanOrEqualToConstant: 128).isActive = true
        sourceFilter.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, symbol, action) in [(favorite, "star", #selector(toggleFavorite)), (delete, "trash", #selector(deleteEntry))] {
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageLeading
            button.target = self
            button.action = action
            button.isEnabled = false
        }
        favorite.toolTip = L("S 收藏或取消收藏选中的记录")
        delete.toolTip = L("⌫ 从剪贴板历史中删除选中的记录")
        let filters = NSStackView(views: [scope, typeFilter, sourceFilter])
        filters.spacing = 6
        let actions = NSStackView(views: [favorite, delete])
        actions.spacing = 5
        toolbar.addArrangedSubview(filters)
        toolbar.addArrangedSubview(actions)
        toolbar.distribution = .equalSpacing
        toolbar.spacing = 6

        let column = NSTableColumn(identifier: .init("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .fullWidth
        table.rowHeight = 52
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(submit)
        table.toolTip = L("可将图片或文件记录拖到 Finder 或上传区域。")
        table.entryForDrag = { [weak self] row in
            guard let self, self.presented, self.results.indices.contains(row) else { return nil }
            return self.results[row].entry
        }
        table.dragBegan = { [weak self] in self?.hidePreviews() }
        table.dragEnded = { [weak self] in self?.cancel() }
        table.focusRingType = .none
        table.setAccessibilityLabel(L("搜索结果"))
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 14)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        keys.font = .systemFont(ofSize: 11)
        keys.textColor = .secondaryLabelColor
        keys.lineBreakMode = .byTruncatingTail
        keys.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let rule = NSBox()
        rule.boxType = .separator
        for child in [field, toolbar, scroll, empty, rule, status, keys] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            field.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            field.heightAnchor.constraint(equalToConstant: 36),
            toolbar.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 6),
            scroll.bottomAnchor.constraint(equalTo: rule.topAnchor, constant: -5),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            rule.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            rule.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -33),
            status.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 17),
            status.centerYAnchor.constraint(equalTo: surface.bottomAnchor, constant: -17),
            keys.leadingAnchor.constraint(greaterThanOrEqualTo: status.trailingAnchor, constant: 8),
            keys.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -17),
            keys.centerYAnchor.constraint(equalTo: status.centerYAnchor)
        ])
    }

    func setFrostedGlass(_ enabled: Bool) {
        background.setFrostedGlass(enabled)
    }

    func setGlassTransparency(_ percent: Int) {
        background.setTransparency(percent)
    }

    static func frame(anchoredTo anchor: NSRect?, in bounds: NSRect) -> NSRect {
        let width = min(524, bounds.width)
        let height = min(440, bounds.height)
        let x = anchor?.minX ?? (bounds.midX - width / 2).rounded()
        let top = anchor?.maxY ?? (bounds.midY + height / 2).rounded()
        return NSRect(x: min(max(x, bounds.minX), bounds.maxX - width),
                      y: min(max(top - height, bounds.minY), bounds.maxY - height),
                      width: width, height: height)
    }

    func show(anchoredTo anchor: NSRect? = nil, selecting id: UUID? = nil) {
        if presented { hide() }
        let screens = NSScreen.screens
        let anchoredScreen = anchor.flatMap { rect in
            HistoryPanel.screenIndex(near: NSPoint(x: rect.midX, y: rect.midY), in: screens.map(\.frame))
                .map { screens[$0] }
        }
        guard let screen = anchoredScreen ?? NSScreen.main ?? screens.first else { onCancel(); return }
        let frame = Self.frame(anchoredTo: anchor, in: screen.visibleFrame)
        let compact = frame.width < 450
        toolbar.orientation = compact ? .vertical : .horizontal
        toolbar.alignment = compact ? .leading : .centerY
        window.setFrame(frame, display: false)
        presented = true
        editingQuery = false
        explicitPreview = false
        suppressedImage = nil
        initialSelection = id
        scope.selectedSegment = 0
        typeFilter.selectItem(at: 0)
        sourceFilter.selectItem(at: 0)
        field.stringValue = ""
        window.initialFirstResponder = field
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        window.contentView?.layoutSubtreeIfNeeded()
        table.tableColumns.first?.width = scroll.contentSize.width
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            let point = NSEvent.mouseLocation
            guard let self, self.presented, !self.isComposing, !self.window.frame.contains(point),
                  self.preview.visibleFrame?.contains(point) != true,
                  self.textPreview.visibleFrame?.contains(point) != true,
                  self.documentPreview.visibleFrame?.contains(point) != true else { return }
            self.cancel()
        }
        reloadResults()
        onQuery("")
    }

    func update(results: [ClipboardSearchResult], isIndexing: Bool, allEntries: [ClipboardEntry]? = nil) {
        guard presented else { return }
        matches = results.filter { !deletedIDs.contains($0.entry.id) }
        if let allEntries {
            updateSources(allEntries)
        } else if field.stringValue.isEmpty {
            updateSources(matches.map(\.entry))
        }
        self.isIndexing = isIndexing
        reloadResults()
    }

    // A keyword search can complete on a later run-loop turn. Remove expired
    // rows and their previews as soon as the underlying history changes.
    func removeUnavailableEntries(_ live: Set<UUID>) {
        guard presented, matches.contains(where: { !live.contains($0.entry.id) }) else { return }
        if let id = selectedResult?.entry.id, !live.contains(id) { table.cancelPreparation() }
        matches.removeAll { !live.contains($0.entry.id) }
        reloadResults()
    }

    private func updateSources(_ entries: [ClipboardEntry]) {
        var names: [String: String] = [:]
        var unknown = false
        for entry in entries {
            if let source = entry.source {
                names[source.bundleIdentifier.lowercased()] = source.displayName
            } else {
                unknown = true
            }
        }
        // Keep an active filter even after its last record is removed. A delete
        // should never select a record from another app as a side effect.
        let active = sourceFilter.selectedItem?.representedObject as? String
        if let active, names[active] == nil {
            if active.isEmpty { unknown = true } else { names[active] = sourceNames[active] }
        }
        guard names != sourceNames || unknown != includesUnknownSource else { return }
        sourceNames = names
        includesUnknownSource = unknown
        sourceFilter.removeAllItems()
        sourceFilter.addItem(withTitle: L("全部来源"))
        let sorted = names.sorted {
            let order = $0.value.localizedStandardCompare($1.value)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
        for (id, title) in sorted {
            // NSMenu accepts duplicate display names; the bundle ID selects the application.
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = id
            item.toolTip = id
            sourceFilter.menu?.addItem(item)
        }
        if unknown {
            sourceFilter.addItem(withTitle: L("来源未知"))
            sourceFilter.lastItem?.representedObject = ""
        }
        if let active { sourceFilter.selectItem(at: sourceFilter.indexOfItem(withRepresentedObject: active)) }
        else { sourceFilter.selectItem(at: 0) }
    }

    private var selectedResult: ClipboardSearchResult? {
        results.indices.contains(table.selectedRow) ? results[table.selectedRow] : nil
    }

    private func reloadResults() {
        let oldRow = table.selectedRow
        let selectedID = initialSelection ?? selectedResult?.entry.id
        let favoritesOnly = scope.selectedSegment == 1
        let kind = typeFilter.selectedItem?.representedObject as? String
        let sourceID = sourceFilter.selectedItem?.representedObject as? String
        results = matches.filter {
            let entry = $0.entry
            return (!favoritesOnly || entry.isFavorite)
                && (kind == nil || entry.contentKind.rawValue == kind)
                && (sourceID == nil || (entry.source?.bundleIdentifier.lowercased() ?? "") == sourceID)
        }
        isReloading = true
        table.reloadData()
        if !results.isEmpty {
            initialSelection = nil
            let neighbor = min(max(oldRow, 0), results.count - 1)
            select(selectedID.flatMap { id in results.firstIndex { $0.entry.id == id } } ?? neighbor)
        }
        isReloading = false
        syncSelection()
        empty.isHidden = !results.isEmpty
        if !field.stringValue.isEmpty {
            empty.stringValue = isIndexing ? L("正在查找匹配记录…") : L("没有匹配的记录")
        } else if kind != nil || sourceID != nil {
            empty.stringValue = L("没有符合筛选条件的记录")
        } else {
            empty.stringValue = favoritesOnly ? L("还没有收藏的记录") : L("还没有拷贝记录")
        }
        status.stringValue = isIndexing ? L("正在索引… · %ld 条结果", results.count) : L("%ld 条结果", results.count)
    }

    private func syncSelection() {
        // An OCR refresh must not reopen a side preview over the external drop target.
        guard !table.isDraggingFiles else { return }
        let result = selectedResult
        favorite.isEnabled = result != nil
        delete.isEnabled = result != nil
        let saved = result?.entry.isFavorite == true
        favorite.title = saved ? L("取消收藏") : L("收藏")
        favorite.image = NSImage(systemSymbolName: saved ? "star.fill" : "star", accessibilityDescription: nil)
        guard let result else {
            hidePreviews()
            if !isIndexing { explicitPreview = false }
            return
        }
        if suppressedImage != result.entry.id { suppressedImage = nil }
        if result.entry.symbolName == "photo" {
            textPreview.hide()
            documentPreview.hide()
            if suppressedImage == nil || explicitPreview {
                preview.select(entry: result.entry, beside: window.frame, on: window.screen,
                               highlights: result.highlightRegions, itemIndex: result.previewItemIndex, immediate: explicitPreview)
            } else {
                preview.hide()
            }
        } else if explicitPreview {
            preview.hide()
            let documents = ClipboardDocumentPreview.items(for: result.entry)
            if documents.isEmpty {
                documentPreview.hide()
                textPreview.show(entry: result.entry, beside: window.frame, on: window.screen)
            } else {
                textPreview.hide()
                documentPreview.show(items: documents, selectionID: result.entry.id, beside: window.frame, on: window.screen)
            }
        } else {
            hidePreviews()
        }
    }

    private func hidePreviews() {
        preview.hide()
        textPreview.hide()
        documentPreview.hide()
    }

    private func togglePreview() {
        guard explicitPreview || selectedResult != nil else { return }
        explicitPreview.toggle()
        let entry = selectedResult?.entry
        suppressedImage = !explicitPreview && entry?.symbolName == "photo" ? entry?.id : nil
        syncSelection()
    }

    private func updateKeyHints() {
        if editingQuery {
            keys.stringValue = explicitPreview ? L("↑↓ 回到列表    ↩ 粘贴    esc 收起预览") : L("↑↓ 回到列表    ↩ 粘贴    esc 退出")
        } else if explicitPreview {
            keys.stringValue = L("↑↓ 切换    空格 / esc 收起预览    ↩ 粘贴")
        } else {
            keys.stringValue = L("Tab 搜索    S 收藏    ⌫ 删除    空格 预览    ↩ 粘贴")
        }
        keys.toolTip = keys.stringValue
    }

    private func handleClick(at point: NSPoint) {
        guard presented else { return }
        if field.bounds.contains(field.convert(point, from: nil)) {
            editingQuery = true
        } else if scroll.bounds.contains(scroll.convert(point, from: nil)),
                  table.row(at: table.convert(point, from: nil)) >= 0 {
            editingQuery = false
            window.makeFirstResponder(field)
        }
    }

    @objc private func changeScope() {
        initialSelection = nil
        reloadResults()
        window.makeFirstResponder(field)
    }

    @objc private func toggleFavorite() {
        guard !isComposing, let result = selectedResult else { return }
        onToggleFavorite(result.entry.id)
        window.makeFirstResponder(field)
    }

    @objc private func deleteEntry() {
        guard !isComposing, let id = selectedResult?.entry.id else { return }
        deletedIDs.insert(id)
        matches.removeAll { $0.entry.id == id }
        reloadResults()
        onDelete(id)
        window.makeFirstResponder(field)
    }

    var isDraggingFiles: Bool { table.isDraggingFiles }

    func hide() {
        table.cancelPreparation()
        presented = false
        hidePreviews()
        explicitPreview = false
        suppressedImage = nil
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        window.orderOut(nil)
        field.stringValue = ""
        matches.removeAll()
        results.removeAll()
        deletedIDs.removeAll()
        initialSelection = nil
        isIndexing = false
        table.reloadData()
        thumbnails = ClipboardThumbnailCache()
    }

    private var isComposing: Bool {
        (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }

    // Menu-bar apps have no main Edit menu to dispatch these field-editor commands.
    private func handleEditShortcut(_ event: NSEvent) -> Bool {
        guard presented, !isComposing,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return false }
        if event.charactersIgnoringModifiers?.lowercased() == "f" {
            editingQuery = true
            window.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
            return true
        }
        guard let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a":
            editingQuery = true
            editor.selectAll(nil)
        case "x": editor.cut(nil)
        case "c": editor.copy(nil)
        case "v": editor.paste(nil)
        default: return false
        }
        return true
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        // Send composition keys to the input method before interpreting chooser shortcuts.
        guard presented, !isComposing,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        if Int(event.keyCode) == kVK_Escape {
            if !event.isARepeat {
                if explicitPreview { togglePreview() } else { cancel() }
            }
            return true
        }
        guard let editor = field.currentEditor(), window.firstResponder === editor else { return false }
        switch Int(event.keyCode) {
        case kVK_Tab where !editingQuery:
            editingQuery = true
        case kVK_UpArrow:
            editingQuery = false
            select(max(0, table.selectedRow - 1))
        case kVK_DownArrow:
            editingQuery = false
            select(min(results.count - 1, table.selectedRow + 1))
        case kVK_Delete where !editingQuery:
            if !event.isARepeat { deleteEntry() }
        case kVK_Space where !editingQuery:
            if !event.isARepeat { togglePreview() }
        case kVK_Return, kVK_ANSI_KeypadEnter: submit()
        default:
            guard !editingQuery, event.charactersIgnoringModifiers?.lowercased() == "s" else { return false }
            if !event.isARepeat { toggleFavorite() }
        }
        return true
    }

    private func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    @objc private func submit() {
        guard presented, !table.isDraggingFiles, !table.isPreparingDrag, !isComposing, results.indices.contains(table.selectedRow) else { return }
        let entry = results[table.selectedRow].entry
        hide()
        onSubmit(entry)
    }

    private func cancel() {
        guard presented, !table.isDraggingFiles else { return }
        hide()
        onCancel()
    }

    func windowDidResignKey(_ notification: Notification) { cancel() }

    func controlTextDidChange(_ obj: Notification) {
        if presented {
            editingQuery = true
            initialSelection = nil
            onQuery(field.stringValue)
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if presented, !isReloading { syncSelection() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard results.indices.contains(row) else { return ClipboardThumbnailView.standardRowHeight }
        return ClipboardThumbnailView.rowHeight(for: results[row].entry)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipboardRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard results.indices.contains(row) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("search-hit")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchCell ?? SearchCell(frame: .zero)
        cell.identifier = identifier
        cell.display(results[row], thumbnails: thumbnails)
        return cell
    }
}
