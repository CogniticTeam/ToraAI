import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case englishUK = "en-GB", englishUS = "en-US", simplifiedChinese = "zh"
    case traditionalHongKong = "zh-HK", traditionalTaiwan = "zh-TW"

    var id: String { rawValue }
    var nativeName: String {
        switch self {
        case .system: L10n.text("跟随系统")
        case .englishUK: "English (UK)"
        case .englishUS: "English (US)"
        case .simplifiedChinese: "简体中文"
        case .traditionalHongKong: "繁體中文（中國香港）"
        case .traditionalTaiwan: "繁體中文（中國台灣）"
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
    var isRTL: Bool { Locale.Language(identifier: resolved().localeIdentifier).characterDirection == .rightToLeft }
    func resolved(preferred: [String] = Locale.preferredLanguages) -> AppLanguage {
        guard self == .system else { return self }
        for language in preferred {
            let code = language.replacingOccurrences(of: "_", with: "-").lowercased()
            if ["zh-hk", "zh-mo", "zh-hant-hk", "zh-hant-mo"].contains(where: { code == $0 || code.hasPrefix($0 + "-") }) { return .traditionalHongKong }
            if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") { return .traditionalTaiwan }
            if code == "zh" || code.hasPrefix("zh-") { return .simplifiedChinese }
            if code.hasPrefix("en-gb") || code.hasPrefix("en-uk") { return .englishUK }
            if code == "en" || code.hasPrefix("en-") { return .englishUS }
        }
        return .englishUS
    }
}
