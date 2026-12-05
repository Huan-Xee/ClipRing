import AppKit

private final class ChooserWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class ClipboardRowView: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill()
    }
}

private final class EntryCell: NSTableCellView {
    private let icon = ClipboardThumbnailView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let timestamp = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = .systemFont(ofSize: 14, weight: .medium)
        detail.font = .systemFont(ofSize: 11)
        timestamp.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        for label in [title, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        timestamp.setContentCompressionResistancePriority(.required, for: .horizontal)
        icon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        for view in [icon, title, detail, timestamp] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        icon.installSizeConstraints(iconSide: 38)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 11),
            title.trailingAnchor.constraint(lessThanOrEqualTo: timestamp.leadingAnchor, constant: -10),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            timestamp.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            timestamp.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        icon.reset()
    }

    func configure(_ entry: ClipboardEntry, time: String, selected: Bool, thumbnails: ClipboardThumbnailCache) {
        title.stringValue = entry.title
        title.lineBreakMode = entry.symbolName == "photo" ? .byTruncatingMiddle : .byTruncatingTail
        detail.stringValue = entry.subtitle
        timestamp.stringValue = entry.isFavorite ? "★  \(time)" : time
        icon.display(entry, cache: thumbnails)
        let secondary: NSColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        icon.selected = selected
        title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = secondary
        timestamp.textColor = secondary
        let labels = [entry.title, entry.subtitle, time] + (entry.isFavorite ? [L("已收藏")] : [])
        setAccessibilityLabel(labels.joined(separator: L("，")))
    }
}

final class HistoryPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let window = ChooserWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
    private let background = HistoryGlassBackground(frame: .zero)
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let counter = NSTextField(labelWithString: "")
    private let emptyState = NSStackView()
    private let footerLine = NSBox()
    private let footer = NSStackView()
    private let preview = ImagePreviewPanel()
    private var thumbnails = ClipboardThumbnailCache()
    private var entries: [ClipboardEntry] = []
    private var selectedIndex = -1
    private var anchor = NSPoint.zero
    var presentationFrame: NSRect? { window.isVisible ? window.frame : nil }
    private let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.currentLocale
        formatter.setLocalizedDateFormatFromTemplate("jm")
        return formatter
    }()
    private let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.currentLocale
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    override init() {
        super.init()
        window.title = L("剪贴板历史")
        window.level = .popUpMenu
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.hasShadow = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.animationBehavior = .none

        let surface = NSView()
        window.contentView = surface
        background.frame = surface.bounds
        background.autoresizingMask = [.width, .height]
        surface.addSubview(background)

        let heading = NSTextField(labelWithString: L("剪贴板历史"))
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        counter.textColor = .secondaryLabelColor
        let header = NSStackView(views: [heading, NSView(), counter])
        header.orientation = .horizontal
        header.alignment = .centerY

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.allowsColumnReordering = false
        table.intercellSpacing = .zero
        table.rowHeight = ClipboardThumbnailView.standardRowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.selectionHighlightStyle = .regular
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel(L("最近拷贝的记录"))
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.documentView = table

        footerLine.boxType = .separator
        for view in [hint("⌘", L("切换")), hint("V", L("松开粘贴")), hint("F", L("松开 ⌘ 后搜索")), NSView(), hint("esc", L("取消"))] {
            footer.addArrangedSubview(view)
        }
        footer.orientation = .horizontal
        footer.spacing = 10
        footer.alignment = .centerY

        let emptyTitle = NSTextField(labelWithString: L("还没有拷贝记录"))
        emptyTitle.font = .systemFont(ofSize: 15, weight: .medium)
        let emptyHint = NSTextField(labelWithString: L("先用 ⌘C 拷贝一段内容，再长按 ⌘V 查看。"))
        emptyHint.font = .systemFont(ofSize: 12)
        emptyHint.textColor = .secondaryLabelColor
        emptyState.orientation = .vertical
        emptyState.alignment = .centerX
        emptyState.spacing = 6
        emptyState.addArrangedSubview(emptyTitle)
        emptyState.addArrangedSubview(emptyHint)
        emptyState.isHidden = true

        for view in [header, scroll, footerLine, footer, emptyState] {
            view.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 22),
            header.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -22),
            header.topAnchor.constraint(equalTo: surface.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 55),
            scroll.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: footerLine.topAnchor, constant: -8),
            footerLine.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            footerLine.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            footerLine.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -42),
            footer.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -20),
            footer.topAnchor.constraint(equalTo: footerLine.bottomAnchor),
            footer.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            emptyState.centerXAnchor.constraint(equalTo: surface.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: surface.centerYAnchor, constant: 17)
        ])
    }

    private func hint(_ key: String, _ action: String) -> NSStackView {
        let keyLabel = NSTextField(labelWithString: key)
        keyLabel.font = .systemFont(ofSize: 11, weight: .medium)
        keyLabel.alignment = .center
        keyLabel.wantsLayer = true
        keyLabel.layer?.cornerRadius = 4
        keyLabel.layer?.borderWidth = 0.75
        keyLabel.layer?.borderColor = NSColor.gray.withAlphaComponent(0.6).cgColor
        let actionLabel = NSTextField(labelWithString: action)
        actionLabel.font = .systemFont(ofSize: 11)
        actionLabel.textColor = .secondaryLabelColor
        let group = NSStackView(views: [keyLabel, actionLabel])
        group.orientation = .horizontal
        group.alignment = .centerY
        group.spacing = 5
        keyLabel.widthAnchor.constraint(equalToConstant: key.count > 1 ? 29 : 22).isActive = true
        return group
    }

    static func screenIndex(near point: NSPoint, in frames: [NSRect]) -> Int? {
        if let index = frames.firstIndex(where: { $0.contains(point) }) { return index }
        // A pointer on the outer edge, or a display being disconnected, can lie outside all frames.
        func distanceSquared(to frame: NSRect) -> CGFloat {
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            return dx * dx + dy * dy
        }
        return frames.indices.min { distanceSquared(to: frames[$0]) < distanceSquared(to: frames[$1]) }
    }

    static func frame(near pointer: NSPoint, in visibleFrame: NSRect, rowHeights: [CGFloat]) -> NSRect {
        let gap: CGFloat = 8
        let width = min(460, visibleFrame.width)
        let chrome: CGFloat = 106
        let desired = rowHeights.isEmpty ? 160 : chrome + rowHeights.prefix(7).reduce(0, +)
        // Leave room around the cursor on short displays. A dense image history
        // scrolls within the chooser instead of growing to the full screen.
        let maxHeight = min(600, max(chrome + (rowHeights.first ?? 0), visibleFrame.height * 0.75))
        let height = min(desired, maxHeight, visibleFrame.height)
        let right = pointer.x + gap
        let left = pointer.x - gap - width
        let below = pointer.y - gap - height
        let above = pointer.y + gap
        let x = right + width <= visibleFrame.maxX ? right : left
        let y = below >= visibleFrame.minY ? below : above
        return NSRect(x: min(max(x, visibleFrame.minX), visibleFrame.maxX - width),
                      y: min(max(y, visibleFrame.minY), visibleFrame.maxY - height),
                      width: width, height: height)
    }

    func setGlassTransparency(_ percent: Int) {
        background.setTransparency(percent)
    }

    func setFrostedGlass(_ enabled: Bool) {
        background.setFrostedGlass(enabled)
    }

    func show(entries: [ClipboardEntry], selected: Int, keepAnchor: Bool = false) {
        preview.hide()
        if !keepAnchor { anchor = NSEvent.mouseLocation }
        let screens = NSScreen.screens
        guard let index = Self.screenIndex(near: anchor, in: screens.map(\.frame)) else {
            hide()
            return
        }
        self.entries = entries
        selectedIndex = -1
        for view in [counter, scroll, footerLine, footer] { view.isHidden = entries.isEmpty }
        emptyState.isHidden = !entries.isEmpty
        let heights = entries.prefix(7).map(ClipboardThumbnailView.rowHeight(for:))
        let frame = Self.frame(near: anchor, in: screens[index].visibleFrame, rowHeights: heights)
        window.setFrame(frame, display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        table.tableColumns.first?.width = scroll.contentSize.width
        table.reloadData()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: entries.indices))
        }
        window.orderFrontRegardless()
        if entries.isEmpty {
            announce(L("还没有拷贝记录。请先用 Command C 拷贝内容，再长按 Command V 查看。"))
        } else {
            select(min(max(0, selected), entries.count - 1))
        }
    }

    func select(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        let previous = selectedIndex
        selectedIndex = index
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        for i in Set([index, previous]) where entries.indices.contains(i) {
            if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? EntryCell {
                configure(cell, at: i)
            }
        }
        counter.stringValue = "\(index + 1) / \(entries.count)"
        preview.select(entry: entries[index], beside: window.frame, on: window.screen)
        announce(L("第 %ld 项，%@", index + 1, entries[index].title))
    }

    private func announce(_ message: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }

    func hide() {
        preview.hide()
        window.orderOut(nil)
        thumbnails = ClipboardThumbnailCache()
        entries.removeAll()
        selectedIndex = -1
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard entries.indices.contains(row) else { return ClipboardThumbnailView.standardRowHeight }
        return ClipboardThumbnailView.rowHeight(for: entries[row])
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipboardRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("entry")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EntryCell ?? EntryCell(frame: .zero)
        cell.identifier = id
        configure(cell, at: row)
        return cell
    }

    private func configure(_ cell: EntryCell, at index: Int) {
        let entry = entries[index]
        let formatter = Calendar.current.isDateInToday(entry.date) ? time : day
        cell.configure(entry, time: formatter.string(from: entry.date), selected: index == selectedIndex, thumbnails: thumbnails)
    }
}
