import XCTest
@testable import CoveyChatCore

final class ChatPreferencesTests: XCTestCase {
    @MainActor
    func testReadoutVoiceDefaultsAndSurvivesModelReload() {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        XCTAssertEqual(preferences.readoutVoice, .stella)
        XCTAssertTrue(defaults.storedValues.isEmpty)
        let model = AppModel(preferences: preferences, credentials: MemoryCredentials(), client: TestURLProtocol.client())
        for voice in SpeechVoice.allCases {
            model.readoutVoice = voice
            let reloaded = AppModel(preferences: ChatPreferences(defaults: defaults), credentials: MemoryCredentials(), client: TestURLProtocol.client())
            XCTAssertEqual(reloaded.readoutVoice, voice)
        }
        defaults.set("unavailable-voice", forKey: "chat.readoutVoice")
        XCTAssertEqual(preferences.readoutVoice, .stella)
    }

    @MainActor
    func testAutomaticReadoutDefaultsOffAndPersistsWithoutChangingLanguage() {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        XCTAssertFalse(preferences.autoReadReplies)
        XCTAssertEqual(preferences.language, .system)
        XCTAssertTrue(defaults.storedValues.isEmpty)
        let model = AppModel(preferences: preferences, credentials: MemoryCredentials(), client: TestURLProtocol.client())
        model.autoReadReplies = true
        let reloaded = AppModel(preferences: ChatPreferences(defaults: defaults), credentials: MemoryCredentials(), client: TestURLProtocol.client())
        XCTAssertTrue(reloaded.autoReadReplies)
        XCTAssertEqual(reloaded.language, .system)
        reloaded.autoReadReplies = false
        XCTAssertFalse(preferences.autoReadReplies)
    }

    func testFreshInstallFollowsSystemAppearanceWithoutWritingAnOverride() {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        XCTAssertEqual(preferences.appearance, .system)
        XCTAssertNil(defaults.string(forKey: "chat.appearance"))
        XCTAssertTrue(defaults.storedValues.isEmpty)
    }

    func testExplicitAppearanceChoicesSurviveReload() {
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        for choice in AppAppearance.allCases {
            preferences.appearance = choice
            XCTAssertEqual(ChatPreferences(defaults: defaults).appearance, choice)
            XCTAssertEqual(defaults.string(forKey: "chat.appearance"), choice.rawValue)
        }
    }

    func testUnknownAppearanceFallsBackToSystemWithoutOverwritingStoredPreference() {
        let defaults = MemoryDefaults(suiteName: nil)!
        defaults.set("future-appearance", forKey: "chat.appearance")
        XCTAssertEqual(ChatPreferences(defaults: defaults).appearance, .system)
        XCTAssertEqual(defaults.string(forKey: "chat.appearance"), "future-appearance")
    }

    @MainActor
    func testAppModelInitializationDoesNotOverrideAnExplicitAppearance() {
        for choice in AppAppearance.allCases {
            let defaults = MemoryDefaults(suiteName: nil)!
            let preferences = ChatPreferences(defaults: defaults)
            preferences.appearance = choice
            let model = AppModel(preferences: preferences, credentials: MemoryCredentials(), client: TestURLProtocol.client())
            XCTAssertEqual(model.appearance, choice)
            XCTAssertEqual(ChatPreferences(defaults: defaults).appearance, choice)
            XCTAssertEqual(defaults.string(forKey: "chat.appearance"), choice.rawValue)
        }
    }
}
