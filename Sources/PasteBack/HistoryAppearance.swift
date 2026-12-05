import Foundation

enum HistoryRetentionChoice: Int, CaseIterable {
    case unlimited = 0, tenMinutes = 10, thirtyMinutes = 30, oneHour = 60
    case twelveHours = 720, oneDay = 1440, twoDays = 2880, sevenDays = 10080, custom = -1

    var title: String {
        switch self {
        case .unlimited: return L("不限时间")
        case .tenMinutes: return L("10 分钟")
        case .thirtyMinutes: return L("30 分钟")
        case .oneHour: return L("1 小时")
        case .twelveHours: return L("12 小时")
        case .oneDay: return L("1 天")
        case .twoDays: return L("2 天")
        case .sevenDays: return L("7 天")
        case .custom: return L("其他…")
        }
    }
}

final class HistoryAppearance {
    static let defaultTransparency = 50
    static let defaultUsesFrostedGlass = false
    static let holdRange = 200...1000
    static let holdStep = 50
    static let defaultHoldMilliseconds = 400
    static let customRetentionRange = 1...(366 * 24 * 60 - 1)
    static let defaultCustomRetentionMinutes = 3 * 24 * 60
    private let defaults: UserDefaults
    private let key = "historyGlassTransparency"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var transparency: Int {
        get {
            guard let stored = defaults.object(forKey: key) as? Int else { return Self.defaultTransparency }
            return min(100, max(0, stored))
        }
        set { defaults.set(min(100, max(0, newValue)), forKey: key) }
    }

    var usesFrostedGlass: Bool {
        get { defaults.object(forKey: "historyUsesFrostedGlass") as? Bool ?? Self.defaultUsesFrostedGlass }
        set { defaults.set(newValue, forKey: "historyUsesFrostedGlass") }
    }

    var holdMilliseconds: Int {
        get {
            guard let stored = defaults.object(forKey: "holdMilliseconds") as? Int else { return Self.defaultHoldMilliseconds }
            return Self.normalizedHold(stored)
        }
        set { defaults.set(Self.normalizedHold(newValue), forKey: "holdMilliseconds") }
    }

    var holdDuration: TimeInterval { Double(holdMilliseconds) / 1000 }

    private var retention: [String: Int] {
        defaults.dictionary(forKey: "historyRetention") as? [String: Int] ?? [:]
    }

    var retentionChoice: HistoryRetentionChoice {
        retention["choice"].flatMap(HistoryRetentionChoice.init(rawValue:)) ?? .unlimited
    }

    var customRetentionMinutes: Int {
        guard let minutes = retention["customMinutes"], Self.customRetentionRange.contains(minutes) else {
            return Self.defaultCustomRetentionMinutes
        }
        return minutes
    }

    var retentionDuration: TimeInterval? {
        let choice = retentionChoice
        guard choice != .unlimited else { return nil }
        return TimeInterval(choice == .custom ? customRetentionMinutes : choice.rawValue) * 60
    }

    func setRetention(_ choice: HistoryRetentionChoice, customMinutes: Int? = nil) {
        let range = Self.customRetentionRange
        let minutes = min(range.upperBound, max(range.lowerBound, customMinutes ?? customRetentionMinutes))
        defaults.set(["choice": choice.rawValue, "customMinutes": minutes], forKey: "historyRetention")
    }

    private static func normalizedHold(_ value: Int) -> Int {
        let bounded = min(max(value, holdRange.lowerBound), holdRange.upperBound)
        return ((bounded + holdStep / 2) / holdStep) * holdStep
    }
}
