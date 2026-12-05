import AppKit
import XCTest
@testable import PasteBack

final class RetentionSettingsViewTests: XCTestCase {
    private func store() throws -> HistoryAppearance {
        let name = "PasteBack.RetentionUI." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return HistoryAppearance(defaults: defaults)
    }

    private func views<T: NSView>(_ type: T.Type, _ root: NSView) -> [T] {
        root.subviews.compactMap { $0 as? T } + root.subviews.flatMap { views(type, $0) }
    }

    private func stage(_ choice: HistoryRetentionChoice, in popup: NSPopUpButton) {
        XCTAssertTrue(popup.selectItem(withTag: choice.rawValue))
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target))
    }

    private func key(_ code: UInt16, _ string: String, on wheel: RetentionWheel, in window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: string, charactersIgnoringModifiers: string, isARepeat: false, keyCode: code))
        wheel.keyDown(with: event)
    }

    func testPresetChangesAreStagedAndOnlyApplyNotifiesRetentionObserver() throws {
        _ = NSApplication.shared
        let settings = try store()
        var changes = 0
        let section = RetentionSettingsView(appearance: settings) { changes += 1 }
        let popup = try XCTUnwrap(views(NSPopUpButton.self, section).first)
        let apply = try XCTUnwrap(views(NSButton.self, section).first { $0.title == "应用" })
        let note = try XCTUnwrap(views(NSTextField.self, section).first { $0.accessibilityIdentifier() == "historyRetentionEffect" })
        XCTAssertEqual(popup.itemTitles, ["不限时间", "10 分钟", "30 分钟", "1 小时", "12 小时", "1 天", "2 天", "7 天", "其他…"])
        XCTAssertEqual(popup.selectedTag(), HistoryRetentionChoice.unlimited.rawValue)
        XCTAssertFalse(apply.isEnabled)
        for choice in HistoryRetentionChoice.allCases {
            stage(choice, in: popup)
            XCTAssertEqual(settings.retentionChoice, .unlimited)
            XCTAssertEqual(changes, 0)
        }
        stage(.tenMinutes, in: popup)
        XCTAssertTrue(apply.isEnabled)
        XCTAssertTrue(note.stringValue.contains("立即删除"))
        XCTAssertTrue(note.stringValue.contains("收藏记录不受"))
        XCTAssertTrue(apply.sendAction(apply.action, to: apply.target))
        XCTAssertEqual(settings.retentionChoice, .tenMinutes)
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(apply.isEnabled)
        stage(.sevenDays, in: popup)
        XCTAssertFalse(note.stringValue.contains("立即删除"))
        section.reloadSaved()
        XCTAssertEqual(popup.selectedTag(), HistoryRetentionChoice.tenMinutes.rawValue)
        XCTAssertFalse(apply.isEnabled)
        XCTAssertEqual(changes, 1)
    }

    func testCustomWheelKeyboardWheelDragAndBoundaryValidation() throws {
        _ = NSApplication.shared
        let settings = try store()
        var changes = 0
        let section = RetentionSettingsView(appearance: settings) { changes += 1 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 432, height: 290), styleMask: .titled,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = section
        let popup = try XCTUnwrap(views(NSPopUpButton.self, section).first)
        stage(.custom, in: popup)
        section.layoutSubtreeIfNeeded()
        let wheels = views(RetentionWheel.self, section)
        let day = try XCTUnwrap(wheels.first { $0.accessibilityIdentifier() == "historyRetentionDays" })
        let hour = try XCTUnwrap(wheels.first { $0.accessibilityIdentifier() == "historyRetentionHours" })
        let minute = try XCTUnwrap(wheels.first { $0.accessibilityIdentifier() == "historyRetentionMinutes" })
        let apply = try XCTUnwrap(views(NSButton.self, section).first { $0.title == "应用" })
        XCTAssertEqual(day.value, 3)
        try key(18, "1", on: day, in: window)
        try key(19, "2", on: day, in: window)
        XCTAssertEqual(day.value, 12)
        let scroll = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0))
        hour.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scroll)))
        XCTAssertGreaterThan(hour.value, 0)
        func mouse(_ type: NSEvent.EventType, y: CGFloat) throws -> NSEvent {
            let point = minute.convert(NSPoint(x: minute.bounds.midX, y: y), to: nil)
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        minute.mouseDown(with: try mouse(.leftMouseDown, y: 12))
        minute.mouseDragged(with: try mouse(.leftMouseDragged, y: 58))
        minute.mouseUp(with: try mouse(.leftMouseUp, y: 58))
        XCTAssertEqual(minute.value, 2)
        XCTAssertTrue(minute.accessibilityPerformIncrement())
        XCTAssertEqual(minute.value, 3)
        XCTAssertEqual(changes, 0)
        for wheel in wheels { try key(115, "\u{F729}", on: wheel, in: window) }
        XCTAssertFalse(apply.isEnabled)
        XCTAssertEqual(settings.retentionChoice, .unlimited)
        try key(125, "\u{F701}", on: minute, in: window)
        XCTAssertTrue(apply.isEnabled)
        XCTAssertTrue(apply.sendAction(apply.action, to: apply.target))
        XCTAssertEqual(settings.customRetentionMinutes, 1)
        for wheel in wheels { try key(119, "\u{F72B}", on: wheel, in: window) }
        XCTAssertTrue(apply.sendAction(apply.action, to: apply.target))
        XCTAssertEqual(settings.customRetentionMinutes, HistoryAppearance.customRetentionRange.upperBound)
        XCTAssertEqual(changes, 2)
        section.reloadSaved()
        XCTAssertEqual(wheels.map(\.value).sorted(), [23, 59, 365])
        XCTAssertFalse(apply.isEnabled)
    }

    func testSmallWindowScrollsEachTabAndKeepsPracticeOnAppearanceTab() throws {
        _ = NSApplication.shared
        let settings = try store()
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        var retentionUpdates = 0, appearanceUpdates = 0
        let owner = AppearanceWindow(appearance: settings, onRetentionChange: { retentionUpdates += 1 }) { appearanceUpdates += 1 }
        defer { withExtendedLifetime(owner) {} }
        let window = try XCTUnwrap(NSApp.windows.compactMap { $0 as? HoldPracticeWindow }.first { !before.contains(ObjectIdentifier($0)) })
        let tabs = try XCTUnwrap(window.contentView as? NSTabView)
        XCTAssertEqual(tabs.tabViewItems.map(\.label), ["外观与快捷键", "历史记录"])
        XCTAssertNotNil(window.practice)
        tabs.layoutSubtreeIfNeeded()
        let practice = try XCTUnwrap(window.practice)
        let exerciseFrame = practice.convert(practice.bounds, to: tabs)
        let firstScroll = try XCTUnwrap(tabs.tabViewItems[0].view as? NSScrollView)
        XCTAssertTrue(tabs.bounds.contains(exerciseFrame),
                      "practice \(exerciseFrame) root \(tabs.bounds) document \(String(describing: firstScroll.documentView?.frame)) clip \(firstScroll.contentView.bounds)")
        window.setContentSize(NSSize(width: 342, height: 225))
        tabs.layoutSubtreeIfNeeded()
        let generalScroll = try XCTUnwrap(tabs.tabViewItems[0].view as? NSScrollView)
        let general = try XCTUnwrap(generalScroll.documentView)
        let reset = try XCTUnwrap(views(NSButton.self, general).first { $0.title == "恢复默认值" })
        XCTAssertGreaterThan(general.bounds.height, generalScroll.contentView.bounds.height)
        _ = reset.scrollToVisible(reset.bounds)
        XCTAssertFalse(reset.visibleRect.isEmpty)
        tabs.selectTabViewItem(at: 1)
        XCTAssertNil(window.practice)
        let historyScroll = try XCTUnwrap(tabs.tabViewItems[1].view as? NSScrollView)
        let history = try XCTUnwrap(historyScroll.documentView)
        let popup = try XCTUnwrap(views(NSPopUpButton.self, history).first)
        stage(.custom, in: popup)
        tabs.layoutSubtreeIfNeeded()
        let apply = try XCTUnwrap(views(NSButton.self, history).first { $0.title == "应用" })
        _ = apply.scrollToVisible(apply.bounds)
        XCTAssertFalse(apply.visibleRect.isEmpty)
        let applyFrame = apply.convert(apply.bounds, to: history)
        XCTAssertTrue(history.bounds.contains(applyFrame), "button \(applyFrame) in page \(history.bounds)")
        XCTAssertTrue(apply.sendAction(apply.action, to: apply.target))
        XCTAssertEqual(retentionUpdates, 1)
        XCTAssertEqual(appearanceUpdates, 0)
        tabs.selectTabViewItem(at: 0)
        XCTAssertNotNil(window.practice)
    }
}
