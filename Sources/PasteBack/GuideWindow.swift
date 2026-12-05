import AppKit

final class GuideWindow {
    private let window: NSWindow
    private let action: () -> Bool
    private let message = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let indicator = NSImageView()
    private var labels: [(NSTextField, String)] = []
    private let path = NSTextField(labelWithString: "")
    private let reveal = NSButton()
    private var status: ShortcutStatus?
    private let location: URL

    init(requestAccess: @escaping () -> Bool) {
        action = requestAccess
        let bundle = Bundle.main
        location = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL : (bundle.executableURL ?? bundle.bundleURL)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 482),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "PasteBack"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 52).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 52).isActive = true
        let title = NSTextField(labelWithString: "PasteBack")
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        let desc = label("在当前光标处，粘贴之前拷贝的内容。")
        desc.font = .systemFont(ofSize: 12)
        desc.textColor = .secondaryLabelColor
        let titles = NSStackView(views: [title, desc])
        titles.orientation = .vertical
        titles.alignment = .leading
        titles.spacing = 4
        let header = NSStackView(views: [icon, titles])
        header.spacing = 12

        let steps = NSGridView(views: [
            [key("⌘ V"), label("长按打开最近记录，可在「设置」调整时长。")],
            [key("⌘"), label("按住 V，松开 ⌘ 后，每点一次 ⌘ 就下移一项。")],
            [key("V ↑"), label("松开 V，将选中内容粘贴到原应用。")]
        ])
        steps.columnSpacing = 12
        steps.rowSpacing = 10
        steps.yPlacement = .center
        let tip = label("松开 ⌘，按住 V 点 F 搜索。松开 V 后，按 Tab 输入，回车粘贴。\n选中结果时，S 收藏，⌫ 删除，空格预览。\n⌘C 照常复制，短按 ⌘V 照常粘贴。按 Esc 可取消。")
        tip.preferredMaxLayoutWidth = 386
        tip.font = .systemFont(ofSize: 12)
        tip.textColor = .secondaryLabelColor

        let rule = NSBox()
        rule.boxType = .separator
        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.preferredMaxLayoutWidth = 343
        indicator.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        indicator.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let state = NSStackView(views: [indicator, message])
        state.alignment = .centerY
        state.spacing = 9
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.target = self
        button.action = #selector(performAction)
        path.stringValue = location.path
        path.font = .systemFont(ofSize: 11)
        path.textColor = .secondaryLabelColor
        path.lineBreakMode = .byTruncatingMiddle
        path.toolTip = location.path
        path.isSelectable = true
        path.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reveal.target = self
        reveal.action = #selector(revealApp)
        reveal.bezelStyle = .rounded
        reveal.controlSize = .small
        reveal.setContentHuggingPriority(.required, for: .horizontal)
        let locationRow = NSStackView(views: [path, reveal])
        locationRow.spacing = 8
        let root = NSStackView(views: [header, steps, tip, rule, state, locationRow, button])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.setCustomSpacing(23, after: header)
        root.setCustomSpacing(18, after: tip)
        let content = NSView()
        window.contentView = content
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            rule.widthAnchor.constraint(equalTo: root.widthAnchor),
            state.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor),
            locationRow.widthAnchor.constraint(equalTo: root.widthAnchor)
        ])
        refreshLanguage()
        window.center()
    }

    private func key(_ text: String) -> NSView {
        let field = NSTextField(labelWithString: text)
        field.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        field.alignment = .center
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = NSColor.systemTeal.withAlphaComponent(0.12).cgColor
        box.layer?.cornerRadius = 6
        field.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(field)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 48),
            box.heightAnchor.constraint(equalToConstant: 27),
            field.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            field.centerYAnchor.constraint(equalTo: box.centerYAnchor)
        ])
        return box
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: L(text))
        labels.append((field, text))
        field.font = .systemFont(ofSize: 13)
        field.preferredMaxLayoutWidth = 322
        return field
    }

    func refreshLanguage() {
        for (field, key) in labels { field.stringValue = L(key) }
        path.setAccessibilityLabel(L("当前运行位置"))
        reveal.title = L("在访达中显示")
        if let lastStatus = status {
            status = nil
            update(lastStatus)
        }
    }

    func update(_ status: ShortcutStatus) {
        guard self.status != status else { return }
        self.status = status
        let symbol: String
        switch status {
        case .ready:
            symbol = "checkmark.circle.fill"
            button.title = L("开始使用")
            message.stringValue = L("快捷键已启用。点击「开始使用」，切回要粘贴的应用，再长按 ⌘V。若系统询问是否允许读取剪贴板，请选择允许。")
        case .reconnecting:
            symbol = "arrow.clockwise.circle"
            button.title = L("立即重试")
            message.stringValue = L("已获得辅助功能权限，快捷键连接中。PasteBack 会每两秒重试。")
        case .needsPermission:
            symbol = "hand.raised.fill"
            button.title = L("打开辅助功能设置…")
            message.stringValue = L("请在「隐私与安全性 → 辅助功能」中启用下方位置的「PasteBack」。")
        }
        indicator.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        indicator.contentTintColor = status == .ready ? .systemGreen : .systemOrange
    }

    @objc private func revealApp() {
        NSWorkspace.shared.activateFileViewerSelecting([location])
    }

    @objc private func performAction() {
        let wasReady = status == .ready
        if action() && wasReady {
            window.orderOut(nil)
            NSApp.deactivate()
        }
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
