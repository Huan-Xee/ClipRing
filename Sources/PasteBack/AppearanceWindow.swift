import AppKit

/// Contrasting bands make the effect visible without reading the desktop or pasteboard.
private final class AppearancePreviewBackdrop: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let sea = dark
            ? NSColor(srgbRed: 0.14, green: 0.29, blue: 0.37, alpha: 1)
            : NSColor(srgbRed: 0.51, green: 0.75, blue: 0.80, alpha: 1)
        let sand = dark
            ? NSColor(srgbRed: 0.37, green: 0.25, blue: 0.30, alpha: 1)
            : NSColor(srgbRed: 0.98, green: 0.82, blue: 0.68, alpha: 1)
        let ridge = dark
            ? NSColor(srgbRed: 0.19, green: 0.42, blue: 0.41, alpha: 1)
            : NSColor(srgbRed: 0.62, green: 0.84, blue: 0.77, alpha: 1)
        NSGradient(starting: sea, ending: sand)?.draw(in: bounds, angle: 18)
        let width = bounds.width
        let height = bounds.height
        let shape = NSBezierPath()
        shape.move(to: .zero)
        shape.line(to: NSPoint(x: 0, y: 0.64 * height))
        shape.curve(to: NSPoint(x: width, y: 0.44 * height),
                    controlPoint1: NSPoint(x: 0.42 * width, y: 1.04 * height),
                    controlPoint2: NSPoint(x: 0.60 * width, y: -0.10 * height))
        shape.line(to: NSPoint(x: width, y: 0))
        shape.close()
        ridge.setFill()
        shape.fill()
    }
}

private final class AppearanceSettingsPage: NSView {
    override var isFlipped: Bool { true }
}

final class AppearanceWindow: NSObject, NSTabViewDelegate {
    private let appearance: HistoryAppearance
    private let onChange: () -> Void
    private let window = HoldPracticeWindow(contentRect: NSRect(x: 0, y: 0, width: 468, height: 556),
                                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let preview = HistoryGlassBackground(frame: .zero, blendingMode: .withinWindow)
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let percentage = NSTextField(labelWithString: "")
    private let frostedSwitch = NSSwitch()
    private let holdSlider = NSSlider(value: Double(HistoryAppearance.defaultHoldMilliseconds),
                                      minValue: Double(HistoryAppearance.holdRange.lowerBound),
                                      maxValue: Double(HistoryAppearance.holdRange.upperBound), target: nil, action: nil)
    private let holdValue = NSTextField(labelWithString: "")
    private let practice: HoldPracticeView
    private let retention: RetentionSettingsView
    private let resetButton = NSButton(title: "", target: nil, action: nil)
    private let tabs = NSTabView()
    private let language = NSPopUpButton()
    private var labels: [(NSTextField, String)] = []
    private let stage = AppearancePreviewBackdrop()
    private var materialHelpKey: String {
        if #available(macOS 26.0, *) { return "开启使用磨砂材质，关闭使用液态玻璃。" }
        return "开启使用磨砂材质，关闭使用通透材质。"
    }

    init(appearance: HistoryAppearance, onRetentionChange: @escaping () -> Void = {}, onChange: @escaping () -> Void) {
        self.appearance = appearance
        self.onChange = onChange
        practice = HoldPracticeView(settings: appearance)
        retention = RetentionSettingsView(appearance: appearance, onApply: onRetentionChange)
        super.init()
        window.practice = practice
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 340, height: 220)
        let content = AppearanceSettingsPage()
        let root = NSView()
        window.contentView = root
        let languageLabel = localizedLabel("界面语言")
        languageLabel.font = .systemFont(ofSize: 13, weight: .medium)
        for option in AppLanguage.allCases {
            language.addItem(withTitle: option.displayName)
            language.lastItem?.representedObject = option.rawValue
        }
        language.target = self
        language.action = #selector(changeLanguage)
        language.setAccessibilityIdentifier("settingsLanguage")
        for view in [languageLabel, language, tabs] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        NSLayoutConstraint.activate([
            languageLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            languageLabel.centerYAnchor.constraint(equalTo: language.centerYAnchor),
            language.leadingAnchor.constraint(greaterThanOrEqualTo: languageLabel.trailingAnchor, constant: 8),
            language.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
            language.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            tabs.topAnchor.constraint(equalTo: language.bottomAnchor, constant: 7),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabs.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        root.layoutSubtreeIfNeeded()
        for (id, title, page, height) in [("appearance", "外观与快捷键", content as NSView, CGFloat(466)),
                                           ("retention", "历史记录", retention as NSView, CGFloat(270))] {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            page.frame = NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: height)
            page.autoresizingMask = [.width]
            scroll.documentView = page
            let tab = NSTabViewItem(identifier: id)
            tab.label = L(title)
            tab.view = scroll
            tabs.addTabViewItem(tab)
        }
        tabs.delegate = self
        stage.wantsLayer = true
        stage.layer?.cornerRadius = 12
        stage.layer?.cornerCurve = .continuous
        stage.layer?.masksToBounds = true
        stage.setAccessibilityRole(.group)

        preview.setAccessibilityIdentifier("historyTransparencyPreview")
        stage.addSubview(preview)
        let heading = localizedLabel("剪贴板历史")
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let rows = NSStackView(views: [heading, sampleRow("text.alignleft", "会议笔记"),
                                      sampleRow("photo", "山间晨雾.jpg")])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 9
        stage.addSubview(rows)

        let label = localizedLabel("玻璃透明度")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        percentage.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        percentage.alignment = .right
        percentage.textColor = .secondaryLabelColor
        slider.target = self
        slider.action = #selector(changeTransparency)
        slider.isContinuous = true
        slider.altIncrementValue = 10
        slider.setAccessibilityIdentifier("historyTransparencySlider")
        let frostedLabel = localizedLabel("毛玻璃")
        frostedLabel.font = .systemFont(ofSize: 13, weight: .medium)
        let frostedHelp = localizedLabel(materialHelpKey)
        frostedHelp.font = .systemFont(ofSize: 11)
        frostedHelp.textColor = .secondaryLabelColor
        frostedSwitch.target = self
        frostedSwitch.action = #selector(changeFrostedGlass)
        frostedSwitch.setAccessibilityIdentifier("historyFrostedGlassSwitch")
        let separator = NSBox()
        separator.boxType = .separator
        let holdLabel = localizedLabel("长按 ⌘V 的时长")
        holdLabel.font = .systemFont(ofSize: 13, weight: .medium)
        holdValue.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        holdValue.textColor = .secondaryLabelColor
        holdSlider.numberOfTickMarks = (HistoryAppearance.holdRange.upperBound - HistoryAppearance.holdRange.lowerBound)
            / HistoryAppearance.holdStep + 1
        holdSlider.allowsTickMarkValuesOnly = true
        holdSlider.altIncrementValue = Double(HistoryAppearance.holdStep)
        holdSlider.isContinuous = true
        holdSlider.target = self
        holdSlider.action = #selector(changeHoldDuration)
        holdSlider.setAccessibilityIdentifier("holdDurationSlider")
        resetButton.target = self
        resetButton.action = #selector(resetAppearance)
        resetButton.bezelStyle = .rounded
        resetButton.controlSize = .small
        resetButton.setAccessibilityIdentifier("resetHistoryTransparency")

        for view in [stage, frostedLabel, frostedHelp, frostedSwitch, label, percentage, slider,
                     separator, holdLabel, holdValue, holdSlider, practice, resetButton] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        preview.translatesAutoresizingMaskIntoConstraints = false
        rows.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stage.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            stage.heightAnchor.constraint(equalToConstant: 150),
            preview.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 44),
            preview.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -44),
            preview.topAnchor.constraint(equalTo: stage.topAnchor, constant: 17),
            preview.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -17),
            rows.leadingAnchor.constraint(equalTo: preview.leadingAnchor, constant: 18),
            rows.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            frostedLabel.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            frostedLabel.topAnchor.constraint(equalTo: stage.bottomAnchor, constant: 16),
            frostedHelp.leadingAnchor.constraint(equalTo: frostedLabel.leadingAnchor),
            frostedHelp.topAnchor.constraint(equalTo: frostedLabel.bottomAnchor, constant: 3),
            frostedSwitch.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            frostedSwitch.centerYAnchor.constraint(equalTo: frostedLabel.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            label.topAnchor.constraint(equalTo: frostedHelp.bottomAnchor, constant: 18),
            percentage.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            percentage.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
            slider.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            slider.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            slider.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            separator.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            separator.topAnchor.constraint(equalTo: slider.bottomAnchor, constant: 14),
            holdLabel.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            holdLabel.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            holdValue.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            holdValue.firstBaselineAnchor.constraint(equalTo: holdLabel.firstBaselineAnchor),
            holdSlider.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            holdSlider.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            holdSlider.topAnchor.constraint(equalTo: holdLabel.bottomAnchor, constant: 4),
            practice.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            practice.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            practice.topAnchor.constraint(equalTo: holdSlider.bottomAnchor, constant: 6),
            practice.heightAnchor.constraint(equalToConstant: 52),
            resetButton.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            resetButton.topAnchor.constraint(equalTo: practice.bottomAnchor, constant: 10)
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshLanguage),
                                               name: .pasteBackLanguageChanged, object: nil)
        window.initialFirstResponder = slider
        window.center()
        refreshLanguage()
    }

    private func localizedLabel(_ key: String) -> NSTextField {
        let label = NSTextField(labelWithString: L(key))
        labels.append((label, key))
        return label
    }

    @objc private func changeLanguage() {
        guard let rawValue = language.selectedItem?.representedObject as? String,
              let option = AppLanguage(rawValue: rawValue) else { return }
        AppLanguage.selected = option
    }

    @objc private func refreshLanguage() {
        window.title = L("设置")
        tabs.tabViewItems[0].label = L("外观与快捷键")
        tabs.tabViewItems[1].label = L("历史记录")
        for (label, key) in labels { label.stringValue = L(key) }
        for item in language.itemArray {
            if let value = item.representedObject as? String, let option = AppLanguage(rawValue: value) {
                item.title = option.displayName
            }
        }
        language.selectItem(at: language.indexOfItem(withRepresentedObject: AppLanguage.selected.rawValue))
        resetButton.title = L("恢复默认值")
        stage.setAccessibilityLabel(L("历史面板预览"))
        language.setAccessibilityLabel(L("界面语言"))
        slider.setAccessibilityLabel(L("历史列表玻璃透明度"))
        frostedSwitch.setAccessibilityLabel(L("毛玻璃"))
        frostedSwitch.setAccessibilityHelp(L(materialHelpKey))
        holdSlider.setAccessibilityLabel(L("长按 ⌘V 的时长"))
        practice.refreshLanguage()
        retention.refreshLanguage()
        display()
    }

    private func sampleRow(_ symbol: String, _ title: String) -> NSStackView {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let label = localizedLabel(title)
        label.font = .systemFont(ofSize: 13)
        let row = NSStackView(views: [icon, label])
        row.spacing = 8
        row.alignment = .centerY
        return row
    }

    func show() {
        if !window.isVisible { retention.reloadSaved() }
        display()
        if let usable = (window.screen ?? NSScreen.main)?.visibleFrame {
            let width = min(window.frame.width, usable.width)
            let height = min(window.frame.height, usable.height)
            window.setFrame(NSRect(x: min(max(window.frame.minX, usable.minX), usable.maxX - width),
                                   y: min(max(window.frame.minY, usable.minY), usable.maxY - height),
                                   width: width, height: height), display: false)
        }
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        window.makeKeyAndOrderFront(nil)
    }

    func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        practice.resetPractice()
        window.practice = tabViewItem?.identifier as? String == "appearance" ? practice : nil
    }

    @objc private func changeTransparency() {
        save(transparency: Int(slider.doubleValue.rounded()), frosted: appearance.usesFrostedGlass)
    }

    @objc private func changeFrostedGlass() {
        save(transparency: appearance.transparency, frosted: frostedSwitch.state == .on)
    }

    @objc private func changeHoldDuration() {
        save(transparency: appearance.transparency, frosted: appearance.usesFrostedGlass, hold: holdSlider.integerValue)
    }

    @objc private func resetAppearance() {
        save(transparency: HistoryAppearance.defaultTransparency, frosted: HistoryAppearance.defaultUsesFrostedGlass,
             hold: HistoryAppearance.defaultHoldMilliseconds)
    }

    private func save(transparency: Int, frosted: Bool, hold: Int? = nil) {
        let duration = hold ?? appearance.holdMilliseconds
        if transparency != appearance.transparency || frosted != appearance.usesFrostedGlass || duration != appearance.holdMilliseconds {
            appearance.transparency = transparency
            appearance.usesFrostedGlass = frosted
            appearance.holdMilliseconds = duration
            onChange()
        }
        display()
    }

    private func display() {
        let value = appearance.transparency
        let frosted = appearance.usesFrostedGlass
        slider.doubleValue = Double(value)
        frostedSwitch.state = frosted ? .on : .off
        percentage.stringValue = "\(value)%"
        slider.setAccessibilityValueDescription(percentage.stringValue)
        holdSlider.integerValue = appearance.holdMilliseconds
        holdValue.stringValue = L("%.2f 秒", appearance.holdDuration)
        holdSlider.setAccessibilityValueDescription(holdValue.stringValue)
        resetButton.isEnabled = value != HistoryAppearance.defaultTransparency || frosted != HistoryAppearance.defaultUsesFrostedGlass
            || appearance.holdMilliseconds != HistoryAppearance.defaultHoldMilliseconds
        preview.setFrostedGlass(frosted)
        preview.setTransparency(value)
    }
}
