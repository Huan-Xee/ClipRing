import AppKit
import Carbon.HIToolbox

/// Runs the clipboard chooser’s key transitions on the main run loop.
final class GestureMonitor {
    private enum Phase {
        case idle, pending, choosing, awaitingRelease
    }

    private static let eventMarker: Int64 = 0x434C495052494E47
    private let holdDuration: () -> TimeInterval
    private let canCapture: () -> Bool
    private let onOpen: () -> Bool
    private let onNext: () -> Void
    private let onCommit: () -> Void
    private let onCancel: () -> Void
    private let onShortPaste: () -> Bool

    private let onSearch: (() -> Void)?

    private var phase = Phase.idle
    private var timer: Timer?
    private var heldPaste: CGEvent?
    private var commandDown = false
    private var heldChooserKey: CGKeyCode?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var layoutObserver: NSObjectProtocol?
    private var plainFindCode = CGKeyCode(kVK_ANSI_F)
    private var commandFindCode = CGKeyCode(kVK_ANSI_F)
    private(set) var pasteCode = CGKeyCode(kVK_ANSI_V)

    init(onOpen: @escaping () -> Bool, onNext: @escaping () -> Void,
         onCommit: @escaping () -> Void, onCancel: @escaping () -> Void,
         onSearch: (() -> Void)? = nil,
         holdDuration: @escaping () -> TimeInterval = { Double(HistoryAppearance.defaultHoldMilliseconds) / 1000 },
         canCapture: @escaping () -> Bool = { true },
         onShortPaste: @escaping () -> Bool = { false }) {
        self.onOpen = onOpen
        self.onNext = onNext
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onSearch = onSearch
        self.holdDuration = holdDuration
        self.canCapture = canCapture
        self.onShortPaste = onShortPaste
    }

    deinit { stop() }

    private var isRunning: Bool {
        guard let tap, CFMachPortIsValid(tap), let source, CFRunLoopSourceIsValid(source) else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }
        if tap != nil { stop() }
        let mask = [CGEventType.keyDown, .keyUp, .flagsChanged].reduce(CGEventMask(0)) {
            $0 | (CGEventMask(1) << $1.rawValue)
        }
        guard let newTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { proxy, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GestureMonitor>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    monitor.cancelGesture()
                    if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                let consumed = monitor.handle(type, event: event) { down in
                    GestureMonitor.sendPasteChord(down) { $0.tapPostEvent(proxy) }
                }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        guard let newSource = CFMachPortCreateRunLoopSource(nil, newTap, 0) else {
            CFMachPortInvalidate(newTap)
            return false
        }
        tap = newTap
        source = newSource
        CFRunLoopAddSource(CFRunLoopGetMain(), newSource, .commonModes)
        CGEvent.tapEnable(tap: newTap, enable: true)
        guard isRunning else {
            stop()
            return false
        }
        refreshLayout()
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in self?.refreshLayout() }
        return true
    }

    func stop() {
        cancelGesture()
        reset()
        heldChooserKey = nil
        if let layoutObserver {
            DistributedNotificationCenter.default().removeObserver(layoutObserver)
            self.layoutObserver = nil
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func cancelGesture() {
        timer?.invalidate()
        timer = nil
        let wasChoosing = phase == .choosing
        if phase != .idle { phase = .awaitingRelease }
        if wasChoosing { onCancel() }
    }

    func refreshLayout() {
        pasteCode = Self.shortcutCode(for: 0x76, fallback: kVK_ANSI_V)
        commandFindCode = Self.shortcutCode(for: 0x66, fallback: kVK_ANSI_F)
        plainFindCode = Self.shortcutCode(for: 0x66, fallback: kVK_ANSI_F, withCommand: false)
    }

    // Tests drive the same transitions with in-memory CGEvents and a paste recorder.
    func handle(_ type: CGEventType, event: CGEvent, replay: (CGEvent) -> Void) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != Self.eventMarker else { return false }
        let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isCommand = event.flags.contains(.maskCommand)
        let disallowed = event.flags.intersection([.maskAlternate, .maskShift, .maskControl, .maskSecondaryFn])
        let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if type == .flagsChanged {
            if phase == .pending && (!isCommand || !disallowed.isEmpty) {
                resolvePaste(replay, allowFinderImage: !isCommand && disallowed.isEmpty)
            } else if phase == .choosing {
                if !disallowed.isEmpty {
                    cancelGesture()
                } else if isCommand && !commandDown {
                    onNext()
                }
            }
            commandDown = isCommand
            return false
        }

        guard type == .keyDown || type == .keyUp else { return false }
        if key == heldChooserKey {
            if type == .keyUp { heldChooserKey = nil; return true }
            if repeated { return true }
            heldChooserKey = nil  // A key-up may have been lost during secure input.
        }

        if let heldPaste, key == CGKeyCode(heldPaste.getIntegerValueField(.keyboardEventKeycode)) {
            if type == .keyUp {
                let commit = phase == .choosing
                if phase == .pending { resolvePaste(replay, allowFinderImage: disallowed.isEmpty) }
                reset()
                if commit { onCommit() }
                return true
            }
            if repeated { return true }
            // A fresh down after an interrupted event stream starts a fresh chord.
            cancelGesture()
            reset()
        }
        guard type == .keyDown else { return false }

        if phase == .choosing {
            let findCode = isCommand ? commandFindCode : plainFindCode
            if key == findCode, disallowed.isEmpty, !repeated, let onSearch {
                // The search window takes focus. Neither held key may type or commit there.
                phase = .awaitingRelease
                heldChooserKey = key
                onSearch()
                return true
            }
            cancelGesture()
            if key == kVK_Escape {
                heldChooserKey = key
                return true
            }
        } else if phase == .pending {
            resolvePaste(replay)
        }

        guard phase == .idle, key == pasteCode, isCommand, disallowed.isEmpty, !repeated, canCapture(),
              let down = event.copy() else { return false }
        heldPaste = down
        commandDown = true
        phase = .pending
        let timer = Timer(fire: Date(timeIntervalSinceNow: holdDuration()), interval: 0, repeats: false) { [weak self] _ in
            self?.holdElapsed()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        return true
    }

    func holdElapsed() {
        timer?.invalidate()
        timer = nil
        guard phase == .pending else { return }
        // With no available history, release still performs a normal paste.
        if onOpen(), phase == .pending { phase = .choosing }
    }

    private func resolvePaste(_ replay: (CGEvent) -> Void, allowFinderImage: Bool = false) {
        timer?.invalidate()
        timer = nil
        phase = .awaitingRelease
        if let heldPaste, !(allowFinderImage && onShortPaste()) { replay(heldPaste) }
    }

    private func reset() {
        timer?.invalidate()
        timer = nil
        phase = .idle
        heldPaste = nil
        commandDown = false
    }

    /// Both ordinary short pastes and confirmed history entries use one marked event pair.
    static func sendPasteChord(_ down: CGEvent, post: (CGEvent) -> Void) {
        guard let up = down.copy() else { return }
        up.type = .keyUp
        for event in [down, up] {
            event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
            post(event)
        }
    }

    static func paste() {
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: shortcutCode(for: 0x76, fallback: kVK_ANSI_V), keyDown: true) else { return }
        // Flags on V preserve any real Command key still held by the user.
        down.flags = .maskCommand
        sendPasteChord(down) { $0.post(tap: .cgSessionEventTap) }
    }

    /// The unmodified and Command layers can map a letter to different keys (Dvorak-QWERTY).
    private static func shortcutCode(for lowercase: UniChar, fallback: Int, withCommand: Bool = true) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return CGKeyCode(fallback) }
        let data = Unmanaged<CFData>.fromOpaque(rawData).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return CGKeyCode(fallback) }
        return withExtendedLifetime(source) {
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            let keyboardType = UInt32(LMGetKbdType())
            let modifiers = withCommand ? UInt32(cmdKey >> 8) : 0
            for code in UInt16(0)..<UInt16(128) {
                var state: UInt32 = 0
                var length = 0
                var character: UniChar = 0
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown),
                                            modifiers, keyboardType,
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &state,
                                            1, &length, &character)
                if status == noErr && length == 1 && (character == lowercase || character == lowercase - 32) {
                    return code
                }
            }
            return CGKeyCode(fallback)
        }
    }
}
