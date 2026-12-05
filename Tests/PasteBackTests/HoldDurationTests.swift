import AppKit
import XCTest
@testable import PasteBack

final class HoldDurationTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let suite = "PasteBackTests.HoldDuration." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { store.removePersistentDomain(forName: suite) }
        return store
    }

    func testThresholdDefaultsRoundsToFiftyMillisecondsAndPersists() throws {
        let store = try defaults()
        let settings = HistoryAppearance(defaults: store)
        XCTAssertEqual(settings.holdDuration, 0.40)
        for (provided, expected) in [(Int.min, 200), (224, 200), (225, 250), (941, 950), (Int.max, 1000)] {
            settings.holdMilliseconds = provided
            XCTAssertEqual(HistoryAppearance(defaults: store).holdMilliseconds, expected)
        }
        store.set("bad", forKey: "holdMilliseconds")
        XCTAssertEqual(settings.holdMilliseconds, 400)
    }

    func testNewChordsUseTheCurrentThresholdAndPracticeCanBypassGlobalCapture() throws {
        let settings = HistoryAppearance(defaults: try defaults())
        settings.holdMilliseconds = 1000
        var allowCapture = false
        var actions: [String] = []
        let longPress = expectation(description: "a new chord opens at the shorter preference")
        let monitor = GestureMonitor(onOpen: {
            actions.append("open")
            longPress.fulfill()
            return true
        }, onNext: {}, onCommit: { actions.append("commit") }, onCancel: {},
        holdDuration: { settings.holdDuration }, canCapture: { allowCapture })
        @discardableResult func key(_ down: Bool) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: monitor.pasteCode, keyDown: down)!
            event.flags = .maskCommand
            return monitor.handle(event.type, event: event) { _ in actions.append("paste") }
        }
        XCTAssertFalse(key(true))
        XCTAssertFalse(key(false))
        XCTAssertTrue(actions.isEmpty)
        allowCapture = true
        XCTAssertTrue(key(true))
        settings.holdMilliseconds = 200
        RunLoop.main.run(until: Date().addingTimeInterval(0.32))
        XCTAssertTrue(actions.isEmpty, "An in-flight chord keeps the threshold it started with.")
        XCTAssertTrue(key(false))
        XCTAssertEqual(actions, ["paste"])
        let started = ProcessInfo.processInfo.systemUptime
        XCTAssertTrue(key(true))
        wait(for: [longPress], timeout: 1)
        XCTAssertGreaterThanOrEqual(ProcessInfo.processInfo.systemUptime - started, 0.18)
        XCTAssertTrue(key(false))
        XCTAssertEqual(actions, ["paste", "open", "commit"])
    }

    func testKeyboardAndMouseTrialsUseSavedSettingAndRenderFeedbackLocally() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let settings = HistoryAppearance(defaults: try defaults())
        let prior = Set(NSApp.windows.map(ObjectIdentifier.init))
        let panel = AppearanceWindow(appearance: settings) {}
        defer { withExtendedLifetime(panel) {} }
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? HoldPracticeWindow }.first { !prior.contains(ObjectIdentifier($0)) })
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let controls = descendants(content)
        let slider = try XCTUnwrap(controls.compactMap { $0 as? NSSlider }.first { $0.accessibilityIdentifier() == "holdDurationSlider" })
        let feedback = try XCTUnwrap(controls.compactMap { $0 as? NSTextField }.first { $0.accessibilityIdentifier() == "holdPracticeFeedback" })
        let practice = try XCTUnwrap(window.practice)
        let reset = try XCTUnwrap(controls.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "resetHistoryTransparency" })
        XCTAssertTrue(content.bounds.contains(practice.convert(practice.bounds, to: content)))
        XCTAssertEqual(slider.numberOfTickMarks, 17)
        slider.integerValue = 1000
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(slider.accessibilityValueDescription(), L("%.2f 秒", 1.0))
        let layout = GestureMonitor(onOpen: { false }, onNext: {}, onCommit: {}, onCancel: {})
        layout.refreshLayout()
        func keyboard(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .command,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: layout.pasteCode))
        }
        XCTAssertTrue(window.performKeyEquivalent(with: try keyboard(.keyDown)))
        XCTAssertEqual(feedback.stringValue, L("按住中…"))
        window.sendEvent(try keyboard(.keyUp))
        XCTAssertEqual(feedback.stringValue, L("短按 · 普通粘贴"))
        slider.integerValue = 200
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        let mouse = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero,
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        practice.mouseDown(with: mouse)
        XCTAssertEqual(feedback.stringValue, L("按住中…"))
        let deadline = Date().addingTimeInterval(1)
        while feedback.stringValue == L("按住中…"), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(feedback.stringValue, L("长按 · 打开历史列表"))
        practice.mouseUp(with: mouse)
        XCTAssertEqual(feedback.stringValue, L("长按 · 打开历史列表"))
        XCTAssertTrue(reset.sendAction(reset.action, to: reset.target))
        XCTAssertEqual(settings.holdDuration, 0.40)
        XCTAssertEqual(slider.accessibilityValueDescription(), L("%.2f 秒", 0.4))
    }
}
