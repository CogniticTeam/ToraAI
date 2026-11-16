import Foundation
import CryptoKit

final class ChatPreferences: @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var appearance: AppAppearance {
        get { AppAppearance(rawValue: defaults.string(forKey: "chat.appearance") ?? "") ?? .system }
        set { defaults.set(newValue.rawValue, forKey: "chat.appearance") }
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

    var imageModelID: String {
        get {
            let id = defaults.string(forKey: "chat.imageModelID") ?? ImageGenerationModel.all[0].id
            return ["doubao-seedream-5-0-260128", "doubao-seedream-5-0-lite-260128", "doubao-seedream-4-5-251128"].contains(id) ? ImageGenerationModel.all[0].id : id
        }
        set { defaults.set(newValue, forKey: "chat.imageModelID") }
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
