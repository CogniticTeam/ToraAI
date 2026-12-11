import Foundation
import XCTest
@testable import CoveyChatCore

final class LocalizationTests: XCTestCase {
    override func tearDown() { L10n.use(.system); super.tearDown() }

    func testDesktopLanguageCatalogAndSystemFallbacks() {
        XCTAssertEqual(Set(AppLanguage.allCases), [.system, .englishUK, .englishUS, .simplifiedChinese, .traditionalHongKong, .traditionalTaiwan])
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["en_AU"]), .englishUS)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["en-GB"]), .englishUK)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["zh-Hant-HK"]), .traditionalHongKong)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["zh-Hant-TW"]), .traditionalTaiwan)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fi-FI", "ja-JP", "zh-Hant-HK"]), .traditionalHongKong)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["fi-FI"]), .englishUS)
        XCTAssertEqual(AppLanguage.system.resolved(preferred: ["ar-SA", "ja-JP"]), .englishUS)
        XCTAssertFalse(AppLanguage.englishUS.isRTL)
    }

    func testLanguageChoicePersistsWithoutChangingAuthenticationOrModelPreference() {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        preferences.selectModel("kept-model", owner: "kept-owner")
        XCTAssertEqual(preferences.language, .system)
        for language in AppLanguage.allCases {
            preferences.language = language
            XCTAssertEqual(ChatPreferences(defaults: defaults).language, language)
            XCTAssertEqual(preferences.selectedModel(owner: "kept-owner"), "kept-model")
        }
        defaults.set("ja", forKey: "chat.language")
        XCTAssertEqual(preferences.language, .system)
    }

    func testNativeBundlesResolveAllLanguagesAndFallbackToEnglish() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Covey/Resources")
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".bundle")
        let resources = root.appending(path: "Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info: [String: Any] = ["CFBundleIdentifier": "tora.localization-fixture", "CFBundlePackageType": "BNDL", "CFBundleDevelopmentRegion": "en"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: root.appending(path: "Contents/Info.plist"))
        for language in AppLanguage.allCases where language != .system {
            try FileManager.default.copyItem(at: source.appending(path: language.resourceCode + ".lproj"),
                                            to: resources.appending(path: language.resourceCode + ".lproj"))
        }
        let englishFile = resources.appending(path: "en.lproj/Localizable.strings")
        let english = try String(contentsOf: englishFile, encoding: .utf8)
        try (english + "\n\"fallback.fixture\" = \"English fallback\";\n").write(to: englishFile, atomically: true, encoding: .utf8)
        let bundle = try XCTUnwrap(Bundle(url: root))
        let pageKeys = [
            "订阅与额度", "设备管理", "导入与导出", "iCloud 私有同步", "准备语音资源",
            "第三方 AI 数据授权", "Covey 全球用户数据跨境传输协议", "分享提示", "API 密钥"
        ]
        let missing = "missing-localization-fixture"
        for language in AppLanguage.allCases where language != .system {
            let localizedBundle = try XCTUnwrap(Bundle(url: resources.appending(path: language.resourceCode + ".lproj")))
            for key in pageKeys {
                let translation = localizedBundle.localizedString(forKey: key, value: missing, table: "Localizable")
                XCTAssertNotEqual(translation, missing, "Missing \(key) in \(language.resourceCode)")
                XCTAssertEqual(L10n.runtime(key, language: language, bundle: bundle), translation)
            }
            let value = L10n.runtime("输入文字或按住说话", language: language, bundle: bundle)
            XCTAssertFalse(value.isEmpty)
            if language != .simplifiedChinese { XCTAssertNotEqual(value, "输入文字或按住说话") }
        }
        XCTAssertEqual(L10n.runtime("新对话", language: .englishUS, bundle: bundle), "New chat")
        XCTAssertEqual(L10n.runtime("thinking.off", language: .englishUK, bundle: bundle), "Off")
        XCTAssertEqual(L10n.runtime("fallback.fixture", language: .traditionalHongKong, bundle: bundle), "English fallback")
    }

    func testInterpolatedUserContentIsNotTranslatedOrTreatedAsAFormatString() {
        L10n.use(.simplifiedChinese)
        let text = "100% %@ 世界 مرحبا"
        let phrase: LocalizedPhrase = "你：\(text)，\(2) 个文件"
        XCTAssertEqual(phrase.key, "你：%1$@，%2$@ 个文件")
        XCTAssertEqual(L10n.text(phrase), "你：100% %@ 世界 مرحبا，2 个文件")
        XCTAssertTrue(L10n.validFormat("%2$@ / %1$@", arguments: 2))
        XCTAssertFalse(L10n.validFormat("%1$@ %n", arguments: 1))
        XCTAssertFalse(L10n.validFormat("%2$@", arguments: 1))
    }

    func testLocalizedVerificationDigitsStayASCIIOnTheWire() {
        XCTAssertEqual(AuthInputPolicy.verificationCode("١٢٣٤٥٦"), "123456")
        XCTAssertEqual(AuthInputPolicy.verificationCode("१२३४५६"), "123456")
        XCTAssertEqual(AuthInputPolicy.verificationCode("１２３４５６７"), "123456")
        XCTAssertEqual(AuthInputPolicy.verificationCode("Ⅳ①½abc1"), "1")
    }
}
