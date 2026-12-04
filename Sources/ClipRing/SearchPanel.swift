import AppKit
import Carbon.HIToolbox

private final class SearchWindow: NSPanel {
    var handleKey: ((NSEvent) -> Bool)?
    var editShortcut: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, editShortcut?(event) == true || handleKey?(event) == true { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editShortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

// Clicking a result keeps the keyboard in the search field for further typing.
private final class SearchTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

private final class SearchCell: NSTableCellView {
    private let icon = ClipboardThumbnailView()
    private let name = NSTextField(labelWithString: "")
    private let excerpt = NSTextField(labelWithString: "")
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
        for child in [icon, name, excerpt] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 36),
            icon.heightAnchor.constraint(equalToConstant: 36),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 11),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            name.bottomAnchor.constraint(equalTo: centerYAnchor),
            excerpt.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            excerpt.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            excerpt.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 2)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { tint() } }

    private func tint() {
        let selected = backgroundStyle == .emphasized
        name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        excerpt.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        icon.selected = selected
    }

    func display(_ result: ClipboardSearchResult, thumbnails: ClipboardThumbnailCache) {
        let entry = result.entry
        name.stringValue = entry.title
        name.lineBreakMode = entry.symbolName == "photo" ? .byTruncatingMiddle : .byTruncatingTail
        excerpt.stringValue = result.detail.isEmpty ? entry.subtitle : result.detail
        setAccessibilityLabel("\(name.stringValue)，\(excerpt.stringValue)")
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
    private let field = NSSearchField()
    private let table = SearchTable()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private var thumbnails = ClipboardThumbnailCache()
    private let onQuery: (String) -> Void
    private let onSubmit: (ClipboardEntry) -> Void
    private let onCancel: () -> Void
    private var results: [ClipboardSearchResult] = []
    private var presented = false
    private var outsideMonitor: Any?

    init(onQuery: @escaping (String) -> Void, onSubmit: @escaping (ClipboardEntry) -> Void,
         onCancel: @escaping () -> Void) {
        self.onQuery = onQuery
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        super.init()
        window.title = "搜索剪贴板历史"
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

        let surface = NSVisualEffectView()
        surface.material = .popover
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 16
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.gray.withAlphaComponent(0.35).cgColor
        window.contentView = surface

        field.controlSize = .large
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = "搜索文字、文件名或图片中的文字"
        field.setAccessibilityLabel("搜索剪贴板历史")
        field.maximumRecents = 0
        field.delegate = self
        field.focusRingType = .none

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
        table.focusRingType = .none
        table.setAccessibilityLabel("搜索结果")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 14)
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        let keys = NSTextField(labelWithString: "↑↓ 选择    ↩ 粘贴    esc 取消")
        keys.font = .systemFont(ofSize: 11)
        keys.textColor = .secondaryLabelColor
        let rule = NSBox()
        rule.boxType = .separator
        for child in [field, scroll, empty, rule, status, keys] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14),
            field.topAnchor.constraint(equalTo: surface.topAnchor, constant: 14),
            field.heightAnchor.constraint(equalToConstant: 36),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: rule.topAnchor, constant: -5),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            rule.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            rule.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -33),
            status.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 17),
            status.centerYAnchor.constraint(equalTo: surface.bottomAnchor, constant: -17),
            keys.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -17),
            keys.centerYAnchor.constraint(equalTo: status.centerYAnchor)
        ])
    }

    func show() {
        if presented { hide() }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { onCancel(); return }
        let bounds = screen.visibleFrame
        let width = min(524, bounds.width - 20)
        let height = min(406, bounds.height - 20)
        window.setFrame(NSRect(x: (bounds.midX - width / 2).rounded(), y: (bounds.midY - height / 2).rounded(),
                               width: width, height: height), display: false)
        presented = true
        field.stringValue = ""
        window.initialFirstResponder = field
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        window.contentView?.layoutSubtreeIfNeeded()
        table.tableColumns.first?.width = scroll.contentSize.width
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            guard let self, self.presented, !self.isComposing, !self.window.frame.contains(NSEvent.mouseLocation) else { return }
            self.cancel()
        }
        onQuery("")
    }

    func update(results: [ClipboardSearchResult], isIndexing: Bool) {
        guard presented else { return }
        let selectedID = self.results.indices.contains(table.selectedRow) ? self.results[table.selectedRow].entry.id : nil
        self.results = results
        table.reloadData()
        if !results.isEmpty {
            select(selectedID.flatMap { id in results.firstIndex { $0.entry.id == id } } ?? 0)
        }
        empty.isHidden = !results.isEmpty
        empty.stringValue = field.stringValue.isEmpty ? "还没有拷贝记录" : (isIndexing ? "正在查找匹配记录…" : "没有匹配的记录")
        status.stringValue = isIndexing ? "正在索引… · \(results.count) 条结果" : "\(results.count) 条结果"
    }

    func hide() {
        presented = false
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor); self.outsideMonitor = nil }
        window.orderOut(nil)
        field.stringValue = ""
        results.removeAll()
        table.reloadData()
        thumbnails = ClipboardThumbnailCache()
    }

    private var isComposing: Bool {
        (field.currentEditor() as? NSTextView)?.hasMarkedText() == true
    }

    // Menu-bar apps have no main Edit menu to dispatch these field-editor commands.
    private func handleEditShortcut(_ event: NSEvent) -> Bool {
        guard presented, !isComposing, let editor = field.currentEditor() as? NSTextView,
              window.firstResponder === editor,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": editor.selectAll(nil)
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
        switch Int(event.keyCode) {
        case kVK_UpArrow: select(max(0, table.selectedRow - 1))
        case kVK_DownArrow: select(min(results.count - 1, table.selectedRow + 1))
        case kVK_Return, kVK_ANSI_KeypadEnter: submit()
        case kVK_Escape: cancel()
        default: return false
        }
        return true
    }

    private func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    @objc private func submit() {
        guard presented, !isComposing, results.indices.contains(table.selectedRow) else { return }
        let entry = results[table.selectedRow].entry
        hide()
        onSubmit(entry)
    }

    private func cancel() {
        guard presented else { return }
        hide()
        onCancel()
    }

    func windowDidResignKey(_ notification: Notification) { cancel() }

    func controlTextDidChange(_ obj: Notification) {
        if presented { onQuery(field.stringValue) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipboardRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("search-hit")
        let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? SearchCell ?? SearchCell(frame: .zero)
        cell.identifier = identifier
        cell.display(results[row], thumbnails: thumbnails)
        return cell
    }
}
