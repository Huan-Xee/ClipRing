import XCTest
@testable import PasteBack

final class RetentionPreferenceTests: XCTestCase {
    func testUpgradeAndPresetDurationsSurviveRelaunch() throws {
        let suite = "PasteBackTests.Retention." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let settings = HistoryAppearance(defaults: store)
        XCTAssertNil(settings.retentionDuration)

        let presetMinutes: [(HistoryRetentionChoice, Int)] = [
            (.tenMinutes, 10), (.thirtyMinutes, 30), (.oneHour, 60), (.twelveHours, 720),
            (.oneDay, 1440), (.twoDays, 2880), (.sevenDays, 10080)
        ]
        for (choice, minutes) in presetMinutes {
            settings.setRetention(choice)
            let reopened = HistoryAppearance(defaults: store)
            XCTAssertEqual(reopened.retentionChoice, choice)
            XCTAssertEqual(reopened.retentionDuration, TimeInterval(minutes * 60))
        }
        settings.setRetention(.custom, customMinutes: 2 * 1440 + 3 * 60 + 8)
        settings.setRetention(.unlimited)
        XCTAssertNil(settings.retentionDuration)
        settings.setRetention(.custom)
        XCTAssertEqual(HistoryAppearance(defaults: store).retentionDuration, 184080)
    }

    func testCustomBoundsAndUnrecognizedPreferences() throws {
        let suite = "PasteBackTests.Retention." + UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let settings = HistoryAppearance(defaults: store)
        settings.setRetention(.custom, customMinutes: Int.min)
        XCTAssertEqual(settings.retentionDuration, 60)
        settings.setRetention(.custom, customMinutes: Int.max)
        XCTAssertEqual(settings.customRetentionMinutes, 365 * 1440 + 23 * 60 + 59)
        store.set(["choice": 12345], forKey: "historyRetention")
        XCTAssertNil(settings.retentionDuration)
    }
}
