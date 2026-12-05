import Foundation

extension Notification.Name {
    static let pasteBackLanguageChanged = Notification.Name("PasteBackLanguageChanged")
}

enum AppLanguage: String, CaseIterable {
    case system
    case simplified = "zh-Hans"
    case traditional = "zh-Hant"
    case english = "en"

    private static let preference = "interfaceLanguage"

    static var selected: Self {
        get { UserDefaults.standard.string(forKey: preference).flatMap(Self.init(rawValue:)) ?? .system }
        set {
            guard newValue != selected else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: preference)
            NotificationCenter.default.post(name: .pasteBackLanguageChanged, object: nil)
        }
    }

    var displayName: String {
        switch self {
        case .system: return L("跟随系统")
        case .simplified: return "简体中文"
        case .traditional: return "繁體中文"
        case .english: return "English"
        }
    }

    static func matching(_ preferences: [String]) -> Self {
        for identifier in preferences {
            let language = Locale.Language(identifier: identifier)
            switch language.languageCode?.identifier {
            case "zh": return language.script?.identifier == "Hant" ? .traditional : .simplified
            case "en": return .english
            default: continue
            }
        }
        return .english
    }

    private static var current: Self {
        let choice = selected
        return choice == .system ? matching(Locale.preferredLanguages) : choice
    }

    static var currentLocale: Locale { Locale(identifier: current.rawValue) }

    private static let catalogs: [Self: Bundle] = {
        // The distributable app has standard .lproj resources. SwiftPM uses its resource bundle.
        let resources = Bundle.main.bundleIdentifier == "local.clipring.app" ? Bundle.main : Bundle.module
        var bundles: [Self: Bundle] = [:]
        for language in [Self.simplified, .traditional, .english] {
            let name = language.rawValue
            let url = resources.url(forResource: name, withExtension: "lproj")
                ?? resources.url(forResource: name.lowercased(), withExtension: "lproj")
            if let url { bundles[language] = Bundle(url: url) }
        }
        return bundles
    }()

    static func text(_ key: String, arguments: [CVarArg]) -> String {
        let language = current
        let format = catalogs[language]?.localizedString(forKey: key, value: key, table: nil) ?? key
        guard !arguments.isEmpty else { return format }
        return String(format: format, locale: Locale(identifier: language.rawValue), arguments: arguments)
    }
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    AppLanguage.text(key, arguments: arguments)
}
