import AppIntents
import Combine
import Foundation

@MainActor
final class AppleIntentRouter: ObservableObject {
    static let shared = AppleIntentRouter()
    struct Request: Identifiable {
        enum Action { case newConversation, draft(String), open(UUID) }
        let id = UUID()
        let createdAt = Date()
        let owner: String?
        let action: Action
        /// System search, Live Activities and the share sheet also route through here; only Siri
        /// and Shortcuts requests depend on Apple Intelligence being available.
        var requiresAppleIntelligence = true
    }
    @Published var request: Request?
    private(set) weak var model: AppModel?
    func bind(_ model: AppModel) { self.model = model }
    func authenticatedModel() async -> AppModel? {
        guard AppleIntelligenceService.localReady, let model else { return nil }
        let identity = model.identityGeneration
        await model.bootstrap()
        guard model.identityGeneration == identity, model.canUseAccount else { return nil }
        await model.refreshAppleIntelligence()
        return model.identityGeneration == identity && model.canUseAccount && model.appleCapabilities.localModel ? model : nil
    }
    func enqueue(_ action: Request.Action, owner: String? = nil, requiresAppleIntelligence: Bool = true) {
        let currentOwner = model.flatMap { $0.canUseAccount ? $0.owner : nil }
        request = Request(owner: owner ?? currentOwner, action: action, requiresAppleIntelligence: requiresAppleIntelligence)
    }
}

enum AppleIntentError: LocalizedError {
    case unavailable, login, missing
    var errorDescription: String? {
        switch self {
        case .unavailable: L10n.text("此设备当前无法使用 Apple 智能。")
        case .login: L10n.text("请先在 Covey 中完成登录。")
        case .missing: L10n.text("此对话不存在，或不属于当前登录身份。")
        }
    }
}

struct NewCoveyConversationIntent: AppIntent {
    static var title: LocalizedStringResource = "新建 Covey 对话"
    static var supportedModes: IntentModes = .foreground
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var isDiscoverable: Bool { true }
    @MainActor func perform() async throws -> some IntentResult {
        guard AppleIntelligenceService.localReady else { throw AppleIntentError.unavailable }
        guard let model = await AppleIntentRouter.shared.authenticatedModel(), model.sheet != .login else { throw AppleIntentError.login }
        AppleIntentRouter.shared.enqueue(.newConversation)
        return .result()
    }
}

struct DraftCoveyQuestionIntent: AppIntent {
    static var title: LocalizedStringResource = "将文字交给 Covey"
    static var supportedModes: IntentModes = .foreground
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var isDiscoverable: Bool { true }
    @Parameter(title: "问题") var text: String
    @MainActor func perform() async throws -> some IntentResult {
        guard AppleIntelligenceService.localReady else { throw AppleIntentError.unavailable }
        guard let model = await AppleIntentRouter.shared.authenticatedModel(), model.sheet != .login else { throw AppleIntentError.login }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 32_000 else { throw AppleIntelligenceError.tooLong }
        // Open a draft, leaving model choice and any paid generation under the person's control.
        AppleIntentRouter.shared.enqueue(.draft(text))
        return .result()
    }
}

struct CoveyConversationEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Covey 对话"
    static var defaultQuery = CoveyConversationQuery()
    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

struct CoveyConversationQuery: EntityQuery {
    @MainActor func suggestedEntities() async throws -> [CoveyConversationEntity] {
        guard let model = await AppleIntentRouter.shared.authenticatedModel() else { return [] }
        let scope = ChatPreferences.scope(model.owner)
        let owner = model.owner
        let rows = await model.shortcutSuggestions()
        guard owner == model.owner, model.canUseAccount else { return [] }
        return rows.map { CoveyConversationEntity(id: scope + ":" + $0.id.uuidString, title: $0.title) }
    }

    @MainActor func entities(for identifiers: [String]) async throws -> [CoveyConversationEntity] {
        guard let model = await AppleIntentRouter.shared.authenticatedModel() else { return [] }
        let owner = model.owner
        var result: [CoveyConversationEntity] = []
        for identifier in identifiers.prefix(30) {
            let parts = identifier.split(separator: ":")
            guard parts.count == 2, let id = UUID(uuidString: String(parts[1])),
                  let summary = await model.shortcutConversation(id: id, scope: String(parts[0])) else { continue }
            result.append(CoveyConversationEntity(id: identifier, title: summary.title))
        }
        guard owner == model.owner, model.canUseAccount else { return [] }
        return result
    }
}

struct OpenCoveyConversationIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 Covey 对话"
    static var supportedModes: IntentModes = .foreground
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var isDiscoverable: Bool { true }
    @Parameter(title: "对话") var conversation: CoveyConversationEntity
    @MainActor func perform() async throws -> some IntentResult {
        guard AppleIntelligenceService.localReady else { throw AppleIntentError.unavailable }
        guard let model = await AppleIntentRouter.shared.authenticatedModel() else { throw AppleIntentError.login }
        let entities = try await CoveyConversationQuery().entities(for: [conversation.id])
        guard !entities.isEmpty, conversation.id.hasPrefix(ChatPreferences.scope(model.owner) + ":"),
              let value = conversation.id.split(separator: ":").last, let id = UUID(uuidString: String(value)) else { throw AppleIntentError.missing }
        AppleIntentRouter.shared.enqueue(.open(id), owner: model.owner)
        return .result()
    }
}

struct CoveyAppleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewCoveyConversationIntent(), phrases: ["在 \(.applicationName) 开始新对话"], shortTitle: "新对话", systemImageName: "square.and.pencil")
        AppShortcut(intent: DraftCoveyQuestionIntent(), phrases: ["用 \(.applicationName) 提问"], shortTitle: "交给 Covey", systemImageName: "bubble.left")
        AppShortcut(intent: OpenCoveyConversationIntent(), phrases: ["打开 \(.applicationName) 对话"], shortTitle: "打开对话", systemImageName: "clock")
    }
}
