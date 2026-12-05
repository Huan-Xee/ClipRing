import XCTest
import CoreGraphics
@testable import PasteBack

final class GestureMonitorTests: XCTestCase {
    private final class Harness {
        var historyAvailable = true
        var actions: [String] = []
        lazy var monitor = GestureMonitor(
            onOpen: { [unowned self] in actions.append("open"); return historyAvailable },
            onNext: { [unowned self] in actions.append("next") },
            onCommit: { [unowned self] in actions.append("commit") },
            onCancel: { [unowned self] in actions.append("cancel") },
            onSearch: { [unowned self] in actions.append("search") }
        )

        @discardableResult
        func key(_ type: CGEventType, _ code: CGKeyCode, flags: CGEventFlags = [], repeated: Bool = false) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type == .keyDown)!
            event.type = type
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeated ? 1 : 0)
            return monitor.handle(type, event: event) { replay in
                XCTAssertEqual(replay.getIntegerValueField(.keyboardEventKeycode), 9)
                XCTAssertTrue(replay.flags.contains(.maskCommand))
                actions.append("paste")
            }
        }
    }

    func testShortChordPastesOnceWithEitherReleaseOrder() {
        for commandFirst in [true, false] {
            let h = Harness()
            XCTAssertTrue(h.key(.keyDown, 9, flags: .maskCommand))
            if commandFirst { XCTAssertFalse(h.key(.flagsChanged, 55)) }
            XCTAssertTrue(h.key(.keyUp, 9, flags: commandFirst ? [] : .maskCommand))
            h.monitor.holdElapsed()
            XCTAssertEqual(h.actions, ["paste"])
        }
    }

    func testFinderImageHookReceivesOneShortPasteForEitherReleaseOrder() {
        for releaseCommandFirst in [false, true] {
            var handled = 0
            let monitor = GestureMonitor(onOpen: { false }, onNext: {}, onCommit: {}, onCancel: {},
                onShortPaste: { handled += 1; return true })
            func send(_ type: CGEventType, _ key: CGKeyCode, _ flags: CGEventFlags) {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
                event.type = type
                event.flags = flags
                _ = monitor.handle(type, event: event) { _ in XCTFail("Duplicate native paste") }
            }
            send(.keyDown, 9, .maskCommand)
            if releaseCommandFirst { send(.flagsChanged, 55, []) }
            send(.keyUp, 9, releaseCommandFirst ? [] : .maskCommand)
            XCTAssertEqual(handled, 1)
        }
    }

    func testHoldSuppressesRepeatsAndAdvancesOncePerCommandPress() {
        let h = Harness()
        h.key(.keyDown, 9, flags: .maskCommand)
        h.monitor.holdElapsed()
        XCTAssertTrue(h.key(.keyDown, 9, flags: .maskCommand, repeated: true))
        for _ in 0..<3 {
            h.key(.flagsChanged, 55)
            h.key(.flagsChanged, 55, flags: .maskCommand)
            h.key(.flagsChanged, 54, flags: .maskCommand)
        }
        XCTAssertTrue(h.key(.keyUp, 9, flags: .maskCommand))
        XCTAssertEqual(h.actions, ["open", "next", "next", "next", "commit"])
    }

    func testCanReleaseCommandBeforeVToCommit() {
        let h = Harness()
        h.key(.keyDown, 9, flags: .maskCommand)
        h.monitor.holdElapsed()
        h.key(.flagsChanged, 55)
        h.key(.keyUp, 9)
        XCTAssertEqual(h.actions, ["open", "commit"])
    }

    func testEscapeAndExternalCancellationSwallowVRelease() {
        for escape in [true, false] {
            let h = Harness()
            h.key(.keyDown, 9, flags: .maskCommand)
            h.monitor.holdElapsed()
            if escape {
                XCTAssertTrue(h.key(.keyDown, 53))
                XCTAssertTrue(h.key(.keyUp, 53))
            } else { h.monitor.cancelGesture() }
            XCTAssertTrue(h.key(.keyUp, 9))
            XCTAssertEqual(h.actions, ["open", "cancel"])
        }
    }

    func testPassThroughAndOverlappingShortcuts() {
        let h = Harness()
        XCTAssertFalse(h.key(.keyDown, 9))
        XCTAssertFalse(h.key(.keyUp, 9))
        XCTAssertFalse(h.key(.keyDown, 9, flags: [.maskCommand, .maskShift]))
        XCTAssertFalse(h.key(.keyUp, 9))
        h.key(.keyDown, 9, flags: .maskCommand)
        XCTAssertFalse(h.key(.keyDown, 17, flags: .maskCommand)) // T before V-up
        XCTAssertTrue(h.key(.keyUp, 9, flags: .maskCommand))
        XCTAssertEqual(h.actions, ["paste"])
    }

    func testCommandCAlwaysReachesCopyingApplication() {
        let h = Harness()
        XCTAssertFalse(h.key(.keyDown, 8, flags: .maskCommand))
        h.monitor.holdElapsed()
        XCTAssertFalse(h.key(.keyDown, 8, flags: .maskCommand, repeated: true))
        XCTAssertFalse(h.key(.keyUp, 8, flags: .maskCommand))
        XCTAssertEqual(h.actions, [])
    }

    func testSyntheticPastePairPassesThroughWithoutOpeningHistory() throws {
        let h = Harness()
        let down = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true))
        down.flags = .maskCommand
        var delivered: [CGEventType] = []
        GestureMonitor.sendPasteChord(down) { event in
            XCTAssertEqual(event.getIntegerValueField(.keyboardEventKeycode), 9)
            XCTAssertTrue(event.flags.contains(.maskCommand))
            XCTAssertFalse(h.monitor.handle(event.type, event: event) { _ in XCTFail("Replayed synthetic paste") })
            delivered.append(event.type)
        }
        h.monitor.holdElapsed()
        XCTAssertEqual(delivered, [.keyDown, .keyUp])
        XCTAssertEqual(h.actions, [])
    }

    func testSearchConsumesHeldKeysInEitherReleaseOrderAndAcceptsTyping() {
        for vFirst in [true, false] {
            let h = Harness()
            h.key(.keyDown, 9, flags: .maskCommand)
            h.monitor.holdElapsed()
            XCTAssertTrue(h.key(.keyDown, 3, flags: .maskCommand))
            h.monitor.cancelGesture() // Search window activated.
            h.key(.flagsChanged, 55)
            XCTAssertTrue(h.key(.keyDown, 9, repeated: true))
            XCTAssertTrue(h.key(.keyDown, 3, repeated: true))
            XCTAssertFalse(h.key(.keyDown, 0))
            XCTAssertFalse(h.key(.keyUp, 0))
            for key: CGKeyCode in vFirst ? [9, 3] : [3, 9] {
                XCTAssertTrue(h.key(.keyUp, key))
                XCTAssertFalse(h.key(.keyDown, key))
                XCTAssertFalse(h.key(.keyUp, key))
            }
            XCTAssertFalse(h.key(.keyDown, 53))
            XCTAssertFalse(h.key(.keyUp, 53))
            XCTAssertEqual(h.actions, ["open", "search"])
        }
    }

    func testPlainFAfterCommandReleaseSearchesWithoutPastingOrTypingAnF() {
        let h = Harness()
        h.key(.keyDown, 9, flags: .maskCommand)
        h.monitor.holdElapsed()
        XCTAssertFalse(h.key(.flagsChanged, 55))
        XCTAssertTrue(h.key(.keyDown, 3))
        XCTAssertTrue(h.key(.keyDown, 3, repeated: true))
        XCTAssertTrue(h.key(.keyUp, 9))
        XCTAssertTrue(h.key(.keyUp, 3))
        XCTAssertFalse(h.key(.keyDown, 3))
        XCTAssertFalse(h.key(.keyUp, 3))
        XCTAssertEqual(h.actions, ["open", "search"])
    }

    func testFindRemainsNativeOutsideChooserAndModifiedFindIsNotCaptured() {
        let h = Harness()
        XCTAssertFalse(h.key(.keyDown, 3))
        XCTAssertFalse(h.key(.keyUp, 3))
        XCTAssertFalse(h.key(.keyDown, 3, flags: .maskCommand))
        XCTAssertFalse(h.key(.keyUp, 3, flags: .maskCommand))
        XCTAssertEqual(h.actions, [])
        h.key(.keyDown, 9, flags: .maskCommand)
        h.monitor.holdElapsed()
        XCTAssertFalse(h.key(.keyDown, 3, flags: [.maskCommand, .maskShift]))
        XCTAssertFalse(h.key(.keyUp, 3, flags: .maskCommand))
        XCTAssertTrue(h.key(.keyUp, 9))
        XCTAssertEqual(h.actions, ["open", "cancel"])
    }

    func testEmptyHistoryFallsBackToPaste() {
        let h = Harness()
        h.historyAvailable = false
        h.key(.keyDown, 9, flags: .maskCommand)
        h.monitor.holdElapsed()
        h.key(.keyUp, 9, flags: .maskCommand)
        XCTAssertEqual(h.actions, ["open", "paste"])
    }
}
