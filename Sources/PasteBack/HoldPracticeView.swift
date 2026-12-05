import AppKit

/// Receives the original shortcut locally even before Accessibility permission is granted.
final class HoldPracticeWindow: NSWindow {
    weak var practice: HoldPracticeView?
    private var keyReleaseMonitor: Any?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if practice?.handle(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if practice?.handle(event) == true { return }
        super.sendEvent(event)
    }

    override func becomeKey() {
        super.becomeKey()
        guard keyReleaseMonitor == nil else { return }
        // AppKit may route a Command shortcut's key-up around the window.
        keyReleaseMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, self.isKeyWindow, self.practice?.handle(event) == true else { return event }
            return nil
        }
    }

    override func resignKey() {
        if let keyReleaseMonitor { NSEvent.removeMonitor(keyReleaseMonitor); self.keyReleaseMonitor = nil }
        practice?.resetPractice()
        super.resignKey()
    }

    deinit {
        if let keyReleaseMonitor { NSEvent.removeMonitor(keyReleaseMonitor) }
    }
}

final class HoldPracticeView: NSView {
    private let settings: HistoryAppearance
    private let instruction = NSTextField(labelWithString: "")
    private let feedback = NSTextField(labelWithString: "")
    private var feedbackKey = "等待试按"
    private var mouseKey: CGKeyCode?
    private lazy var recognizer = GestureMonitor(
        onOpen: { [weak self] in self?.display("长按 · 打开历史列表"); return true },
        onNext: {}, onCommit: {}, onCancel: { [weak self] in self?.display("已取消") },
        holdDuration: { [settings] in settings.holdDuration }
    )

    init(settings: HistoryAppearance) {
        self.settings = settings
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        instruction.font = .systemFont(ofSize: 13, weight: .medium)
        feedback.font = .systemFont(ofSize: 12)
        feedback.textColor = .secondaryLabelColor
        feedback.setAccessibilityIdentifier("holdPracticeFeedback")
        let stack = NSStackView(views: [instruction, feedback])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        refreshLanguage()
        setAccessibilityIdentifier("holdPracticeArea")
        updateBackground()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.09).cgColor
        }
    }

    // The labels are decorative hit targets. A press anywhere in the box starts the trial.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func handle(_ event: NSEvent) -> Bool {
        guard mouseKey == nil, [.keyDown, .keyUp, .flagsChanged].contains(event.type),
              let keyEvent = event.cgEvent else { return false }
        if event.type == .keyDown, !event.isARepeat, event.modifierFlags.contains(.command) {
            recognizer.refreshLayout()
        }
        return route(keyEvent)
    }

    override func mouseDown(with event: NSEvent) {
        resetPractice()
        recognizer.refreshLayout()
        mouseKey = recognizer.pasteCode
        mousePress(down: true)
    }

    override func mouseUp(with event: NSEvent) {
        mousePress(down: false)
        mouseKey = nil
    }

    private func mousePress(down: Bool) {
        guard let mouseKey, let event = CGEvent(keyboardEventSource: nil, virtualKey: mouseKey, keyDown: down) else { return }
        event.flags = .maskCommand
        _ = route(event)
    }

    private func route(_ event: CGEvent) -> Bool {
        // Short-paste replay is rendered as feedback. This recognizer never installs an event tap.
        let consumed = recognizer.handle(event.type, event: event) { [weak self] _ in self?.display("短按 · 普通粘贴") }
        if consumed, event.type == .keyDown, event.flags.contains(.maskCommand),
           event.getIntegerValueField(.keyboardEventKeycode) == Int64(recognizer.pasteCode),
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            display("按住中…")
        }
        return consumed
    }

    func resetPractice() {
        recognizer.stop()
        mouseKey = nil
        display("等待试按")
    }

    func refreshLanguage() {
        instruction.stringValue = L("按住 ⌘V，或在此按住鼠标")
        feedback.stringValue = L(feedbackKey)
        setAccessibilityLabel(L("长按试按区"))
    }

    private func display(_ key: String) {
        feedbackKey = key
        feedback.stringValue = L(key)
        if NSWorkspace.shared.isVoiceOverEnabled { NSAccessibility.post(element: feedback, notification: .valueChanged) }
    }
}
