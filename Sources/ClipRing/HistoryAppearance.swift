import Foundation

final class HistoryAppearance {
    static let defaultTransparency = 50
    static let defaultUsesFrostedGlass = false
    static let holdRange = 200...1000
    static let holdStep = 50
    static let defaultHoldMilliseconds = 400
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

    private static func normalizedHold(_ value: Int) -> Int {
        let bounded = min(max(value, holdRange.lowerBound), holdRange.upperBound)
        return ((bounded + holdStep / 2) / holdStep) * holdStep
    }
}
