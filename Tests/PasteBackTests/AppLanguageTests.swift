import XCTest
@testable import PasteBack

final class AppLanguageTests: XCTestCase {
    func testSystemLanguageUsesScriptsRegionsAndPreferenceOrder() {
        XCTAssertEqual(AppLanguage.matching(["zh-TW"]), .traditional)
        XCTAssertEqual(AppLanguage.matching(["zh-HK"]), .traditional)
        XCTAssertEqual(AppLanguage.matching(["zh-Hant-CN"]), .traditional)
        XCTAssertEqual(AppLanguage.matching(["zh-Hans-TW"]), .simplified)
        XCTAssertEqual(AppLanguage.matching(["zh-CN"]), .simplified)
        XCTAssertEqual(AppLanguage.matching(["fr-FR", "en-GB", "zh-TW"]), .english)
        XCTAssertEqual(AppLanguage.matching(["ja", "zh-Hant"]), .traditional)
        XCTAssertEqual(AppLanguage.matching(["ja"]), .english)
    }

    func testStoredChoiceLoadsCatalogAndFormatsValues() {
        let previous = AppLanguage.selected
        defer { AppLanguage.selected = previous }
        let cases: [(AppLanguage, String, String)] = [
            (.simplified, "界面语言", "已保存 3 条记录"),
            (.traditional, "介面語言", "已儲存 3 筆記錄"),
            (.english, "Language", "Saved items: 3")
        ]
        for (choice, title, count) in cases {
            AppLanguage.selected = choice
            XCTAssertEqual(UserDefaults.standard.string(forKey: "interfaceLanguage"), choice.rawValue)
            XCTAssertEqual(L("界面语言"), title)
            XCTAssertEqual(L("已保存 %ld 条记录", 3), count)
        }
    }
}
