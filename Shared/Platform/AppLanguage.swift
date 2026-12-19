import Foundation

/// アプリの表示言語（システム設定に従う / 日本語 / English）
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case japanese = "ja"
    case english = "en"

    var id: String { rawValue }

    var locale: Locale {
        switch self {
        case .system: .autoupdatingCurrent
        case .japanese: Locale(identifier: "ja")
        case .english: Locale(identifier: "en")
        }
    }

    var effectiveCode: String {
        switch self {
        case .japanese: return "ja"
        case .english: return "en"
        case .system:
            let pref = Locale.preferredLanguages.first?.lowercased() ?? "ja"
            return pref.hasPrefix("en") ? "en" : "ja"
        }
    }

    static var current: AppLanguage {
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system
    }

    static func apply(_ lang: AppLanguage) {
        UserDefaults.standard.set(lang.rawValue, forKey: "appLanguage")
        switch lang {
        case .system:
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .japanese:
            UserDefaults.standard.set(["ja"], forKey: "AppleLanguages")
        case .english:
            UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
    }

    static var activeBundle: Bundle {
        let code = current.effectiveCode
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        return .main
    }
}

/// 動的に組み立てる文字列・モデル・エラー表示向けのローカライズ関数
func L(_ key: String) -> String {
    AppLanguage.activeBundle.localizedString(forKey: key, value: key, table: nil)
}

func L(_ key: String, _ args: CVarArg...) -> String {
    let format = AppLanguage.activeBundle.localizedString(forKey: key, value: key, table: nil)
    return String(format: format, locale: AppLanguage.current.locale, arguments: args)
}
