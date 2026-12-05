import AppKit
import XCTest
@testable import PasteBack

final class HistoryAppearanceTests: XCTestCase {
    private let key = "historyGlassTransparency"

    private func isolatedDefaults() throws -> UserDefaults {
        let domain = "PasteBackTests.Appearance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { defaults.removePersistentDomain(forName: domain) }
        return defaults
    }

    func testFreshDefaultAndPersistedPercentagesIncludingZero() throws {
        let defaults = try isolatedDefaults()
        let appearance = HistoryAppearance(defaults: defaults)
        XCTAssertEqual(HistoryAppearance.defaultTransparency, 50)
        XCTAssertEqual(appearance.transparency, 50)
        for (input, expected) in [(-1, 0), (27, 27), (100, 100), (130, 100), (0, 0)] {
            appearance.transparency = input
            XCTAssertEqual(defaults.object(forKey: key) as? Int, expected)
            XCTAssertEqual(HistoryAppearance(defaults: defaults).transparency, expected)
        }
        XCTAssertEqual(HistoryAppearance(defaults: try isolatedDefaults()).transparency, 50)
    }

    func testFrostedPreferenceCoexistsWithExistingTransparency() throws {
        let defaults = try isolatedDefaults()
        defaults.set(76, forKey: key)
        let appearance = HistoryAppearance(defaults: defaults)
        XCTAssertFalse(appearance.usesFrostedGlass)
        appearance.usesFrostedGlass = true
        let reopened = HistoryAppearance(defaults: defaults)
        XCTAssertTrue(reopened.usesFrostedGlass)
        XCTAssertEqual(reopened.transparency, 76)
        reopened.usesFrostedGlass = false
        XCTAssertFalse(appearance.usesFrostedGlass)
        XCTAssertEqual(appearance.transparency, 76)
    }

    func testReadsAnInvalidOrOutOfRangeStoredPreference() throws {
        let defaults = try isolatedDefaults()
        let appearance = HistoryAppearance(defaults: defaults)
        defaults.set(280, forKey: key)
        XCTAssertEqual(appearance.transparency, 100)
        defaults.set(-9, forKey: key)
        XCTAssertEqual(appearance.transparency, 0)
        defaults.set("invalid", forKey: key)
        XCTAssertEqual(appearance.transparency, HistoryAppearance.defaultTransparency)
    }

    private func views<T: NSView>(_ type: T.Type, in root: NSView) -> [T] {
        ([root as? T].compactMap { $0 }) + root.subviews.flatMap { views(type, in: $0) }
    }

    private func identified(_ view: NSView, by name: String) -> Bool {
        view.identifier?.rawValue == name || view.accessibilityIdentifier() == name
    }

    private func checkBackground(_ glass: HistoryGlassBackground, percentage: Int,
                                 file: StaticString = #filePath, line: UInt = #line) throws {
        let backing = try XCTUnwrap(views(NSView.self, in: glass).first { identified($0, by: "history-backing") },
                                    file: file, line: line)
        let material = try XCTUnwrap(views(NSView.self, in: glass).first { identified($0, by: "history-material") },
                                     file: file, line: line)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let expectedAlpha: CGFloat = reduced ? 1 : 1 - CGFloat(percentage) / 100
        XCTAssertEqual(backing.alphaValue, expectedAlpha, accuracy: 0.01, file: file, line: line)
        XCTAssertEqual(material.alphaValue, expectedAlpha, accuracy: 0.001, file: file, line: line)
        XCTAssertEqual(material.isHidden, reduced || percentage == 0, file: file, line: line)
    }

    func testVisibleHistoryChangesItsBackgroundAndKeepsContentOpaqueAndSelected() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let labels = ["第一个测试样本", "选中的测试样本"]
        let entries = labels.map { ClipboardEntry(items: [[.init(type: "public.utf8-plain-text", data: Data($0.utf8))]]) }
        let panel = HistoryPanel()
        defer { panel.hide() }
        panel.show(entries: entries, selected: 1)

        let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.title == L("剪贴板历史") })
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let glass = try XCTUnwrap(views(HistoryGlassBackground.self, in: content).first)
        let table = try XCTUnwrap(views(NSTableView.self, in: content).first)

        for percentage in [0, 65, 100] {
            panel.setGlassTransparency(percentage)
            try checkBackground(glass, percentage: percentage)
            XCTAssertTrue(window.isVisible)
            XCTAssertEqual(window.alphaValue, 1, accuracy: 0.001)
            XCTAssertEqual(table.numberOfRows, 2)
            XCTAssertEqual(table.selectedRow, 1)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: true))
            let label = try XCTUnwrap(views(NSTextField.self, in: cell).first { $0.stringValue == labels[1] })
            XCTAssertTrue(label.window === window)
            XCTAssertFalse(label.isDescendant(of: glass))
            XCTAssertFalse(label.isHiddenOrHasHiddenAncestor)
            var ancestor: NSView? = label
            while let view = ancestor {
                XCTAssertEqual(view.alphaValue, 1, accuracy: 0.001)
                ancestor = view.superview
            }
        }
    }

    func testSliderAndResetUpdatePreviewPreferenceAndCallbackImmediately() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("An active macOS display is required.") }
        let defaults = try isolatedDefaults()
        let appearance = HistoryAppearance(defaults: defaults)
        appearance.transparency = 21
        var changes: [Int] = []
        var frostedChanges: [Bool] = []
        let settings = AppearanceWindow(appearance: appearance) {
            changes.append(appearance.transparency)
            frostedChanges.append(appearance.usesFrostedGlass)
        }
        settings.show()
        let window = try XCTUnwrap(NSApp.windows.first { window in
            guard window.isVisible, let root = window.contentView else { return false }
            return views(NSSlider.self, in: root).contains { identified($0, by: "historyTransparencySlider") }
        })
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        let slider = try XCTUnwrap(views(NSSlider.self, in: content).first { identified($0, by: "historyTransparencySlider") })
        let reset = try XCTUnwrap(views(NSButton.self, in: content).first { identified($0, by: "resetHistoryTransparency") })
        let toggle = try XCTUnwrap(views(NSSwitch.self, in: content).first { identified($0, by: "historyFrostedGlassSwitch") })
        let preview = try XCTUnwrap(views(HistoryGlassBackground.self, in: content).first { identified($0, by: "historyTransparencyPreview") })
        XCTAssertEqual(slider.minValue, 0)
        XCTAssertEqual(slider.maxValue, 100)
        XCTAssertEqual(slider.integerValue, 21)
        XCTAssertTrue(slider.isContinuous)
        XCTAssertEqual(toggle.state, .off)
        XCTAssertEqual(toggle.accessibilityLabel(), L("毛玻璃"))
        toggle.state = .on
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        XCTAssertEqual(frostedChanges.last, true)
        XCTAssertTrue(HistoryAppearance(defaults: defaults).usesFrostedGlass)
        XCTAssertEqual(slider.integerValue, 21)
        let frost = try XCTUnwrap(preview.subviews.first { identified($0, by: "history-material") } as? NSVisualEffectView)
        XCTAssertEqual(frost.material, .sidebar)
        XCTAssertEqual(frost.blendingMode, .withinWindow)
        try checkBackground(preview, percentage: 21)

        slider.doubleValue = 72.8
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(changes.last, 73)
        XCTAssertEqual(slider.accessibilityValueDescription(), "73%")
        XCTAssertEqual(HistoryAppearance(defaults: defaults).transparency, 73)
        try checkBackground(preview, percentage: 73)

        XCTAssertTrue(reset.sendAction(reset.action, to: reset.target))
        XCTAssertEqual(changes.last, HistoryAppearance.defaultTransparency)
        XCTAssertEqual(slider.integerValue, HistoryAppearance.defaultTransparency)
        XCTAssertEqual(HistoryAppearance(defaults: defaults).transparency, HistoryAppearance.defaultTransparency)
        XCTAssertFalse(HistoryAppearance(defaults: defaults).usesFrostedGlass)
        XCTAssertEqual(toggle.state, .off)
        XCTAssertEqual(frostedChanges.last, false)
        XCTAssertFalse(reset.isEnabled)
        let resetMaterial = try XCTUnwrap(preview.subviews.first { identified($0, by: "history-material") })
        if #available(macOS 26, *) {
            XCTAssertTrue(resetMaterial.isKind(of: try XCTUnwrap(NSClassFromString("NSGlassEffectView"))))
        } else {
            XCTAssertEqual((resetMaterial as? NSVisualEffectView)?.material, .popover)
        }
        try checkBackground(preview, percentage: HistoryAppearance.defaultTransparency)
    }
}
