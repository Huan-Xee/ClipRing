import AppKit
import XCTest
@testable import PasteBack

final class ShortcutStatusTests: XCTestCase {
    func testOpenGuideRefreshesItsPermissionActionInEveryLanguage() throws {
        let previousLanguage = AppLanguage.selected
        defer { AppLanguage.selected = previousLanguage }
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        let guide = GuideWindow { false }
        let window = try XCTUnwrap(app.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.title == "PasteBack" })
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap(descendants)
        }
        let controls = descendants(content).compactMap { $0 as? NSButton }
        guide.update(.needsPermission)
        for (language, title) in [(AppLanguage.english, "Open Accessibility Settings…"),
                                  (.traditional, "開啟輔助使用設定…"), (.simplified, L("打开辅助功能设置…"))] {
            AppLanguage.selected = language
            guide.refreshLanguage()
            content.layoutSubtreeIfNeeded()
            XCTAssertTrue(controls.contains { $0.title == title })
            for button in controls {
                XCTAssertTrue(content.bounds.contains(button.convert(button.bounds, to: content)))
            }
        }
        withExtendedLifetime(guide) {}
    }

    func testPollChecksConnectionAgainAfterSuccessAndRecoversAfterFailure() {
        var connects = 0
        var disconnects = 0
        func poll(trusted: Bool, enabled: Bool) -> ShortcutStatus {
            ShortcutStatus.refresh(trusted: trusted, connect: {
                connects += 1
                return enabled
            }, disconnect: { disconnects += 1 })
        }

        XCTAssertEqual(poll(trusted: true, enabled: true), .ready)
        XCTAssertEqual(poll(trusted: true, enabled: false), .reconnecting)
        XCTAssertEqual(poll(trusted: true, enabled: true), .ready)
        XCTAssertEqual(poll(trusted: false, enabled: true), .needsPermission)
        XCTAssertEqual(poll(trusted: true, enabled: true), .ready)
        XCTAssertEqual(connects, 4)
        XCTAssertEqual(disconnects, 1)
    }

    func testReadyGuideButtonRechecksAndExposesRecoveryAction() throws {
        let app = NSApplication.shared
        let existing = Set(app.windows.map(ObjectIdentifier.init))
        var checks = 0
        var onCheck: () -> Bool = { false }
        let guide = GuideWindow { checks += 1; return onCheck() }
        onCheck = { [weak guide] in guide?.update(.reconnecting); return false }
        let window = try XCTUnwrap(app.windows.first { !existing.contains(ObjectIdentifier($0)) && $0.title == "PasteBack" })
        defer { window.close() }
        func descendants(of view: NSView) -> [NSView] {
            view.subviews + view.subviews.flatMap { descendants(of: $0) }
        }
        let content = try XCTUnwrap(window.contentView)
        let views = descendants(of: content)
        let labels = views.compactMap { $0 as? NSTextField }
        XCTAssertTrue(labels.contains { $0.stringValue == "PasteBack" })
        guide.update(.ready)
        let button = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == L("开始使用") })
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(button.title, L("立即重试"))
        guide.update(.needsPermission)
        XCTAssertEqual(button.title, L("打开辅助功能设置…"))
        XCTAssertTrue(labels.contains { $0.stringValue.contains("PasteBack") && $0.stringValue != "PasteBack" })
        content.layoutSubtreeIfNeeded()
        for control in views.compactMap({ $0 as? NSButton }) {
            XCTAssertTrue(content.bounds.contains(control.convert(control.bounds, to: content)))
        }
    }
}
