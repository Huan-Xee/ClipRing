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
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 38),
            icon.heightAnchor.constraint(equalToConstant: 38),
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
        timestamp.stringValue = time
        icon.display(entry, cache: thumbnails)
        let secondary: NSColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        icon.selected = selected
        title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = secondary
        timestamp.textColor = secondary
        setAccessibilityLabel([entry.title, entry.subtitle, time].joined(separator: "，"))
    }
}

final class HistoryPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let window = ChooserWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                       backing: .buffered, defer: false)
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let counter = NSTextField(labelWithString: "")
    private let emptyState = NSStackView()
    private let footerLine = NSBox()
    private let footer = NSStackView()
    private var thumbnails = ClipboardThumbnailCache()
    private var entries: [ClipboardEntry] = []
    private var selectedIndex = -1
    private let rowHeight: CGFloat = 52
    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    override init() {
        super.init()
        window.title = "剪贴板历史"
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

        let surface = NSVisualEffectView()
        surface.material = .hudWindow
        surface.blendingMode = .behindWindow
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 16
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.borderWidth = 1
        surface.layer?.borderColor = NSColor.gray.withAlphaComponent(0.4).cgColor
        window.contentView = surface

        let heading = NSTextField(labelWithString: "剪贴板历史")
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
        table.rowHeight = rowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.selectionHighlightStyle = .regular
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("最近拷贝的记录")
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.documentView = table

        footerLine.boxType = .separator
        for view in [hint("⌘", "切换"), hint("V", "松开粘贴"), hint("F", "松开 ⌘ 后搜索"), NSView(), hint("esc", "取消")] {
            footer.addArrangedSubview(view)
        }
        footer.orientation = .horizontal
        footer.spacing = 14
        footer.alignment = .centerY

        let emptyTitle = NSTextField(labelWithString: "还没有拷贝记录")
        emptyTitle.font = .systemFont(ofSize: 15, weight: .medium)
        let emptyHint = NSTextField(labelWithString: "先用 ⌘C 拷贝一段内容，再长按 ⌘V 查看。")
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

    func show(entries: [ClipboardEntry], selected: Int) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            hide()
            return
        }
        self.entries = entries
        selectedIndex = -1
        for view in [counter, scroll, footerLine, footer] { view.isHidden = entries.isEmpty }
        emptyState.isHidden = !entries.isEmpty
        let screenFrame = screen.visibleFrame
        let width = min(460, max(1, screenFrame.width - 32))
        let chrome: CGFloat = 106
        let visibleRows = min(entries.count, 7, max(1, Int((screenFrame.height - chrome - 32) / rowHeight)))
        let height = entries.isEmpty ? 160 : chrome + CGFloat(visibleRows) * rowHeight
        let frame = NSRect(x: (screenFrame.midX - width / 2).rounded(),
                           y: (screenFrame.midY - height / 2).rounded(), width: width, height: height)
        window.setFrame(frame, display: false)
        window.contentView?.layoutSubtreeIfNeeded()
        table.tableColumns.first?.width = scroll.contentSize.width
        table.reloadData()
        window.orderFrontRegardless()
        if entries.isEmpty {
            announce("还没有拷贝记录。请先用 Command C 拷贝内容，再长按 Command V 查看。")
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
        announce("第 \(index + 1) 项，\(entries[index].title)")
    }

    private func announce(_ message: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }

    func hide() {
        window.orderOut(nil)
        thumbnails = ClipboardThumbnailCache()
        entries.removeAll()
        selectedIndex = -1
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        ClipboardRowView()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("entry")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? EntryCell ?? EntryCell(frame: .zero)
        cell.identifier = id
        configure(cell, at: row)
        return cell
    }

    private func configure(_ cell: EntryCell, at index: Int) {
        let entry = entries[index]
        let formatter = Calendar.current.isDateInToday(entry.date) ? Self.time : Self.day
        cell.configure(entry, time: formatter.string(from: entry.date), selected: index == selectedIndex, thumbnails: thumbnails)
    }
}
