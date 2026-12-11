import Foundation
import CryptoKit

final class ChatPreferences: AIDataConsentStorage, @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var deviceID: String {
        if let value = defaults.string(forKey: "chat.deviceID") { return value }
        let value = UUID().uuidString; defaults.set(value, forKey: "chat.deviceID"); return value
    }
    func cloudSyncEnabled(owner: String) -> Bool { defaults.bool(forKey: "chat.cloud." + Self.scope(owner)) }
    func setCloudSyncEnabled(_ enabled: Bool, owner: String) { defaults.set(enabled,forKey:"chat.cloud." + Self.scope(owner)) }
    func aiDataConsents(owner: String) -> Set<String> { Set(defaults.stringArray(forKey: key("aiDataConsent.v1", owner)) ?? []) }
    func setAIDataConsents(_ consents: Set<String>, owner: String) { defaults.set(consents.sorted(), forKey: key("aiDataConsent.v1", owner)) }
    var appearance: AppAppearance {
        get { AppAppearance(rawValue: defaults.string(forKey: "chat.appearance") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "chat.appearance") }
    }

    var serviceEdition: CoveyServiceEdition? {
        get { defaults.string(forKey: "chat.serviceEdition").flatMap(CoveyServiceEdition.init(rawValue:)) }
        set { defaults.set(newValue?.rawValue, forKey: "chat.serviceEdition") }
    }

    var hidesCloudflareNotice: Bool {
        get { defaults.bool(forKey: "region.cloudflareNotice.hidden") }
        set { defaults.set(newValue, forKey: "region.cloudflareNotice.hidden") }
    }

    var acceptedMainlandTransfer: Bool {
        get { defaults.bool(forKey: "region.mainlandTransfer.v1") }
        set { defaults.set(newValue, forKey: "region.mainlandTransfer.v1") }
    }

    var acceptedGlobalTransfer: Bool {
        get { defaults.bool(forKey: "region.globalTransfer.v1") }
        set { defaults.set(newValue, forKey: "region.globalTransfer.v1") }
    }

    var serviceURL: String {
        get { defaults.string(forKey: "chat.serviceURL") ?? "https://api.cogniticteam.com" }
        set { defaults.set(newValue, forKey: "chat.serviceURL") }
    }

    var language: AppLanguage {
        get { AppLanguage(rawValue: defaults.string(forKey: "chat.language") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "chat.language") }
    }

    var autoReadReplies: Bool {
        get { defaults.object(forKey: "chat.autoReadReplies") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "chat.autoReadReplies") }
    }

    var speechInputProvider: SpeechInputProvider {
        get { SpeechInputProvider(rawValue: defaults.string(forKey: "chat.speechInputProvider") ?? "") ?? .deepSeek }
        set { defaults.set(newValue.rawValue, forKey: "chat.speechInputProvider") }
    }
    var speechOutputProvider: SpeechOutputProvider {
        get { SpeechOutputProvider(rawValue: defaults.string(forKey: "chat.speechOutputProvider") ?? "") ?? .deepSeek }
        set { defaults.set(newValue.rawValue, forKey: "chat.speechOutputProvider") }
    }
    var systemVoiceID: String {
        get { defaults.string(forKey: "chat.systemVoiceID") ?? "" }
        set { defaults.set(newValue, forKey: "chat.systemVoiceID") }
    }
    var speechLocale: String {
        get { defaults.string(forKey: "chat.speechLocale") ?? Locale.current.identifier }
        set { defaults.set(newValue, forKey: "chat.speechLocale") }
    }
    var readoutVoice: SpeechVoice {
        get { SpeechVoice(rawValue: defaults.string(forKey: "chat.readoutVoice") ?? "") ?? .stella }
        set { defaults.set(newValue.rawValue, forKey: "chat.readoutVoice") }
    }

    func models(owner: String) throws -> [CustomModel] {
        guard let data = defaults.data(forKey: key("models", owner)) else { return [] }
        var models = try JSONDecoder().decode([CustomModel].self, from: data)
        var migrated = false
        for index in models.indices {
            if models[index].providerID == nil { models[index].providerID = "custom"; migrated = true }
            if models[index].enabled == nil { models[index].enabled = true; migrated = true }
            if models[index].credentialID == nil { models[index].credentialID = models[index].id; migrated = true }
        }
        if migrated { try saveModels(models, owner: owner) }
        return models
    }

    func saveModels(_ models: [CustomModel], owner: String) throws {
        defaults.set(try JSONEncoder().encode(models), forKey: key("models", owner))
    }

    func personalMemory(owner: String) -> PersonalMemory {
        guard let data = defaults.data(forKey: key("personalMemory.v1", owner)),
              let value = try? JSONDecoder().decode(PersonalMemory.self, from: data) else { return PersonalMemory() }
        return value
    }

    func setPersonalMemory(_ memory: PersonalMemory, owner: String) {
        defaults.set(try? JSONEncoder().encode(memory), forKey: key("personalMemory.v1", owner))
    }

    var dismissedPromotionNotices: Set<String> {
        get { Set(defaults.stringArray(forKey: "promotionNotice.dismissed.v1") ?? []) }
        set { defaults.set(newValue.sorted(), forKey: "promotionNotice.dismissed.v1") }
    }

    func selectedModel(owner: String) -> String? {
        defaults.string(forKey: key("selectedModel", owner))
    }

    func selectModel(_ id: String?, owner: String) {
        defaults.set(id, forKey: key("selectedModel", owner))
    }

    static func scope(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func key(_ prefix: String, _ owner: String) -> String {
        "chat.\(prefix).\(Self.scope(owner))"
    }
}
