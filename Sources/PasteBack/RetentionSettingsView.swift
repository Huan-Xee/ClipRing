import AppKit
import Carbon.HIToolbox

/// A continuous drum for trackpads and mouse drags. The nearest row is the staged value.
final class RetentionWheel: NSControl {
    private let range: ClosedRange<Int>
    private let unit: String
    let caption = NSTextField(labelWithString: "")
    private let rowHeight: CGFloat = 23
    private var position: CGFloat = 0
    private var dragOrigin: (y: CGFloat, position: CGFloat)?
    private var dragged = false
    private var snapTimer: Timer?
    private var digits = ""
    private var lastDigitTime: TimeInterval = 0
    var didChange: (() -> Void)?

    init(maximum: Int, unit: String, id: String) {
        range = 0...maximum
        self.unit = unit
        super.init(frame: .zero)
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
        refreshLanguage()
        setAccessibilityIdentifier(id)
        setAccessibilityMinValue(NSNumber(value: 0))
        setAccessibilityMaxValue(NSNumber(value: maximum))
        setAccessibilityValue(NSNumber(value: 0))
    }

    func refreshLanguage() {
        caption.stringValue = L(unit)
        setAccessibilityLabel(caption.stringValue)
        toolTip = L("滚动或拖动选择，也可点击后用方向键或输入数字。")
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override var intrinsicContentSize: NSSize { NSSize(width: 78, height: 3 * rowHeight) }
    var value: Int { Int(position.rounded()) }

    override func resignFirstResponder() -> Bool {
        digits = ""
        return super.resignFirstResponder()
    }

    func setValue(_ value: Int) {
        snapTimer?.invalidate()
        digits = ""
        move(to: CGFloat(value), notify: false)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
        let band = NSRect(x: 2, y: bounds.midY - rowHeight / 2, width: bounds.width - 4, height: rowHeight)
        NSColor.controlAccentColor.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: band, xRadius: 4, yRadius: 4).fill()
        for number in max(range.lowerBound, value - 2)...min(range.upperBound, value + 2) {
            let selected = number == value
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: selected ? 15 : 12, weight: selected ? .semibold : .regular),
                .foregroundColor: selected ? NSColor.labelColor : NSColor.secondaryLabelColor
            ]
            let text = String(number) as NSString
            let size = text.size(withAttributes: attributes)
            let center = bounds.midY - (CGFloat(number) - position) * rowHeight
            text.draw(at: NSPoint(x: (bounds.midX - size.width / 2).rounded(), y: (center - size.height / 2).rounded()), withAttributes: attributes)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        snapTimer?.invalidate()
        digits = ""
        dragOrigin = (convert(event.locationInWindow, from: nil).y, position)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let distance = convert(event.locationInWindow, from: nil).y - origin.y
        if abs(distance) > 2 { dragged = true }
        if dragged { move(to: origin.position + distance / rowHeight) }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragOrigin != nil else { return }
        dragOrigin = nil
        let y = convert(event.locationInWindow, from: nil).y
        let offset = dragged ? 0 : ((bounds.midY - y) / rowHeight).rounded()
        move(to: CGFloat(value) + offset)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard delta != 0 else { return }
        digits = ""
        if event.hasPreciseScrollingDeltas {
            move(to: position - delta / rowHeight)
            snapTimer?.invalidate()
            let timer = Timer(fire: Date(timeIntervalSinceNow: 0.14), interval: 0, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.move(to: CGFloat(self.value))
            }
            snapTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            let ticks = max(1, abs(delta).rounded())
            move(to: CGFloat(value) + (delta < 0 ? ticks : -ticks))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { super.keyDown(with: event); return }
        snapTimer?.invalidate()
        let next: Int
        switch Int(event.keyCode) {
        case kVK_UpArrow: next = value - 1
        case kVK_DownArrow: next = value + 1
        case kVK_PageUp: next = value - 10
        case kVK_PageDown: next = value + 10
        case kVK_Home: next = range.lowerBound
        case kVK_End: next = range.upperBound
        default:
            guard let chars = event.characters, chars.count == 1, let digit = chars.first?.wholeNumberValue else {
                super.keyDown(with: event)
                return
            }
            if event.timestamp - lastDigitTime > 1 { digits = "" }
            lastDigitTime = event.timestamp
            digits += String(digit)
            if digits.count > 3 || (Int(digits) ?? Int.max) > range.upperBound { digits = String(digit) }
            move(to: CGFloat(Int(digits) ?? digit))
            return
        }
        digits = ""
        move(to: CGFloat(next))
    }

    override func accessibilityPerformIncrement() -> Bool { move(to: CGFloat(value + 1)); return true }
    override func accessibilityPerformDecrement() -> Bool { move(to: CGFloat(value - 1)); return true }

    private func move(to next: CGFloat, notify: Bool = true) {
        let previous = value
        position = min(CGFloat(range.upperBound), max(CGFloat(range.lowerBound), next))
        needsDisplay = true
        guard value != previous else { return }
        setAccessibilityValue(NSNumber(value: value))
        NSAccessibility.post(element: self, notification: .valueChanged)
        if notify { didChange?() }
    }

    deinit { snapTimer?.invalidate() }
}

final class RetentionSettingsView: NSView {
    private let settings: HistoryAppearance
    private let onApply: () -> Void
    private let choices = NSPopUpButton()
    private let days = RetentionWheel(maximum: 365, unit: "天", id: "historyRetentionDays")
    private let hours = RetentionWheel(maximum: 23, unit: "小时", id: "historyRetentionHours")
    private let minutes = RetentionWheel(maximum: 59, unit: "分钟", id: "historyRetentionMinutes")
    private let customEditor = NSStackView()
    private let note = NSTextField(wrappingLabelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let apply = NSButton(title: "", target: nil, action: nil)

    init(appearance: HistoryAppearance, onApply: @escaping () -> Void) {
        self.settings = appearance
        self.onApply = onApply
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        for choice in HistoryRetentionChoice.allCases {
            choices.addItem(withTitle: choice.title)
            choices.lastItem?.tag = choice.rawValue
        }
        choices.target = self
        choices.action = #selector(choiceChanged)
        choices.setAccessibilityIdentifier("historyRetentionChoice")
        let wheels = NSStackView()
        wheels.alignment = .top
        wheels.spacing = 12
        for wheel in [days, hours, minutes] {
            wheel.caption.font = .systemFont(ofSize: 12, weight: .medium)
            let column = NSStackView(views: [wheel.caption, wheel])
            column.orientation = .vertical
            column.spacing = 5
            wheels.addArrangedSubview(column)
            wheel.didChange = { [weak self] in self?.refresh() }
        }
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        customEditor.orientation = .vertical
        customEditor.alignment = .leading
        customEditor.spacing = 5
        customEditor.addArrangedSubview(wheels)
        customEditor.addArrangedSubview(hint)
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.maximumNumberOfLines = 0
        note.setAccessibilityIdentifier("historyRetentionEffect")
        apply.target = self
        apply.action = #selector(applyRetention)
        apply.bezelStyle = .rounded
        apply.setAccessibilityIdentifier("applyHistoryRetention")
        let stack = NSStackView(views: [title, choices, customEditor, note, apply])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 13
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            choices.widthAnchor.constraint(greaterThanOrEqualToConstant: 138)
        ])
        reloadSaved()
        refreshLanguage()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        guard enclosingScrollView?.documentView === self else { return }
        let height = ceil(apply.convert(apply.bounds, to: self).maxY) + 20
        if frame.height != height { setFrameSize(NSSize(width: frame.width, height: height)) }
    }

    func refreshLanguage() {
        title.stringValue = L("历史记录保留时间")
        choices.setAccessibilityLabel(title.stringValue)
        for choice in HistoryRetentionChoice.allCases {
            choices.menu?.item(withTag: choice.rawValue)?.title = choice.title
        }
        choices.synchronizeTitleAndSelectedItem()
        for wheel in [days, hours, minutes] { wheel.refreshLanguage() }
        hint.stringValue = L("滚动或拖动调整时间，也可点击后直接输入数字。")
        apply.title = L("应用")
        refresh()
        needsLayout = true
    }

    func reloadSaved() {
        choices.selectItem(withTag: settings.retentionChoice.rawValue)
        let total = settings.customRetentionMinutes
        days.setValue(total / 1440)
        hours.setValue(total / 60 % 24)
        minutes.setValue(total % 60)
        refresh()
    }

    private var choice: HistoryRetentionChoice { HistoryRetentionChoice(rawValue: choices.selectedTag()) ?? .unlimited }
    private var customMinutes: Int { days.value * 1440 + hours.value * 60 + minutes.value }

    @objc private func choiceChanged() { refresh() }

    private func refresh() {
        let selection = choice
        customEditor.isHidden = selection != .custom
        let invalid = selection == .custom && customMinutes == 0
        let changed = selection != settings.retentionChoice || (selection == .custom && customMinutes != settings.customRetentionMinutes)
        apply.isEnabled = changed && !invalid
        let proposed = selection == .custom ? customMinutes : selection.rawValue
        if invalid {
            note.stringValue = L("保留时间至少为 1 分钟。")
        } else if selection == .unlimited {
            note.stringValue = L("历史记录不会因存放时间而清理。")
        } else if Double(proposed * 60) < (settings.retentionDuration ?? .infinity) {
            note.stringValue = L("应用后，已超过该时长的未收藏记录会立即删除。收藏记录不受此时限影响。")
        } else {
            note.stringValue = L("未收藏记录会按保留时间自动清理。收藏记录不受此时限影响。")
        }
    }

    @objc private func applyRetention() {
        guard apply.isEnabled else { return }
        settings.setRetention(choice, customMinutes: choice == .custom ? customMinutes : nil)
        refresh()
        onApply()
    }
}
