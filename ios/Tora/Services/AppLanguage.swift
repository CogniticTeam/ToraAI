import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case englishUK = "en-GB", englishUS = "en-US", simplifiedChinese = "zh"
    case traditionalHongKong = "zh-HK", traditionalTaiwan = "zh-TW"
    case japanese = "ja", korean = "ko", french = "fr", german = "de", italian = "it"
    case arabic = "ar", spanish = "es", portuguese = "pt", russian = "ru", hindi = "hi"

    var id: String { rawValue }
    var nativeName: String {
        switch self {
        case .system: L10n.text("跟随系统")
        case .englishUK: "English (UK)"
        case .englishUS: "English (US)"
        case .simplifiedChinese: "简体中文"
        case .traditionalHongKong: "繁體中文（中國香港）"
        case .traditionalTaiwan: "繁體中文（中國台灣）"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .german: "Deutsch"
        case .italian: "Italiano"
        case .arabic: "العربية"
        case .spanish: "Español"
        case .portuguese: "Português"
        case .russian: "Русский"
        case .hindi: "हिन्दी"
        }
    }
    var resourceCode: String {
        switch self {
        case .system: resolved().resourceCode
        case .englishUS: "en"
        case .simplifiedChinese: "zh-Hans"
        case .traditionalTaiwan: "zh-Hant"
        default: rawValue
        }
    }
    var localeIdentifier: String {
        switch self {
        case .system: resolved().localeIdentifier
        case .simplifiedChinese: "zh-Hans-CN"
        default: rawValue
        }
    }
    var isRTL: Bool { resolved() == .arabic }
    func resolved(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        for language in preferred {
            let code = language.replacingOccurrences(of: "_", with: "-").lowercased()
            if code == "zh-hk" || code == "zh-mo" || code.hasPrefix("zh-hant-hk") || code.hasPrefix("zh-hant-mo") { return .traditionalHongKong }
            if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") { return .traditionalTaiwan }
            if code.hasPrefix("zh") { return .simplifiedChinese }
            if code.hasPrefix("en-gb") || code.hasPrefix("en-uk") { return .englishUK }
            if code == "en" || code.hasPrefix("en-") { return .englishUS }
            let base = code.components(separatedBy: "-")[0]
            if let known = AppLanguage(rawValue: base), known != .system { return known }
        }
        return .englishUS
    }
}
