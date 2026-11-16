import Foundation
import Combine

@MainActor
final class AppModel: ObservableObject {
    @Published var draft = ""
    @Published var workspace = ChatWorkspace.chat
    @Published var imageModelID = ImageGenerationModel.all[0].id
    @Published private(set) var imageQuota: ImageGenerationQuota?
    @Published private(set) var isCheckingImageQuota = false
    private var imageQuotaOwner: String?
    private var imageQuotaCheckID: UUID?
    @Published private(set) var draftAttachments: [ChatAttachment] = []
    @Published private(set) var isImportingAttachments = false
    @Published private(set) var isVoiceBusy = false
    @Published private(set) var voiceRequestID: UUID?
    @Published var sheet: AppSheet?
    @Published var banner: String? {
        didSet {
            if let banner { feedbackNotice = AppFeedbackNotice(message: banner, kind: .message) }
            else if feedbackNotice?.kind == .message { feedbackNotice = nil }
        }
    }
    @Published var storageError: String? {
        didSet {
            if let storageError { feedbackNotice = AppFeedbackNotice(message: storageError, kind: .storage) }
            else if feedbackNotice?.kind == .storage { feedbackNotice = nil }
        }
    }
    @Published private(set) var feedbackNotice: AppFeedbackNotice?
    @Published private(set) var composerFocusRequest = UUID()

    func requestComposerFocus() { composerFocusRequest = UUID() }
    @Published var conversation: Conversation? {
        didSet { if let conversation { rememberConversation(conversation) } }
    }
    private var cachedConversations: [UUID: Conversation] = [:]
    private var conversationCacheOrder: [UUID] = []
    private var historyPrefetch: Task<Void, Never>?
    private var historyOpenRequest = UUID()
    @Published var summaries: [ConversationSummary] = []
    @Published var customModels: [CustomModel] = []
    @Published var officialModels: [ChatModel] = []
    @Published var chatGPTStatus: ChatGPTAccountStatus?
    @Published var selectedModelID: String?
    @Published var draftEffort: String?
    @Published private(set) var draftThinkingEnabled = true
    @Published private(set) var draftWebSearchEnabled = false
    @Published var historyQuery = ""
    @Published var hasMoreHistory = false
    @Published var isLoadingHistory = false
    @Published var isBootstrapping = true
    @Published var isRefreshingModels = false
    @Published var isSigningOut = false
    @Published var isStopping = false
    @Published var sessionVerified = false
    @Published var needsVerification = false
    @Published private(set) var appleCapabilities = AppleIntelligenceCapabilities.unavailable
    @Published private(set) var isAppleBusy = false
    @Published private(set) var appleResult: AppleAssistanceResult?
    @Published var semanticHistory = false
    @Published var supportsImageGeneration = false
    @Published var supportsWritingTools = false
    @Published private(set) var serviceURL: String
    @Published var appearance: AppAppearance {
        didSet { preferences.appearance = appearance }
    }
    @Published var language: AppLanguage {
        didSet { preferences.language = language; L10n.use(language) }
    }
    @Published var autoReadReplies: Bool {
        didSet { preferences.autoReadReplies = autoReadReplies }
    }
    @Published var readoutVoice: SpeechVoice {
        didSet { preferences.readoutVoice = readoutVoice }
    }
    @Published private(set) var replyCompletion: ChatReplyCompletion?
    @Published private(set) var appleAccountLink: AppleAccountLink?
    @Published private(set) var account: AccountProfile?
    @Published private(set) var generationID: UUID?
    @Published private(set) var generatingMessageID: UUID?
    @Published private var imageRenderingGeneration: UUID?

    private let preferences: ChatPreferences
    private let credentials: any CredentialStorage
    private let client: HTTPClient
    private let chatGPT: ChatGPTAccountService
    private let apple: any AppleIntelligenceServing
    private let images: GeneratedImageStore
    private let uploads: AttachmentStore
    private var draftEpoch = UUID()
    private var importRequests = Set<UUID>()
    private var voiceTask: Task<Void, Never>?
    private var voiceCredentialWarmup: Task<Void, Never>?
    private var appleTask: Task<Void, Never>?
    private var appleTaskID: UUID?
    private var titleTasks: [UUID: Task<Void, Never>] = [:]
    private var titleRequests: [UUID: UUID] = [:]
    private let databaseURL: URL
    private var store: ConversationStore?
    private var authSession: AuthSession?
    private var deepSeekKey: String?
    private var deepSeekKeyTask: Task<String, Error>?
    private var generationTask: Task<Void, Never>?
    private var contextVersion = 0 {
        didSet {
            appleAccountLink = nil
            replyCompletion = nil
            voiceCredentialWarmup?.cancel(); voiceCredentialWarmup = nil
            deepSeekKeyTask?.cancel()
            deepSeekKeyTask = nil
            deepSeekKey = nil
            draftThinkingEnabled = true
            draftWebSearchEnabled = false
            resetDraftInputs()
            cancelAppleAssistance()
            titleTasks.values.forEach { $0.cancel() }
            titleTasks = [:]
            titleRequests = [:]
            semanticHistory = false
        }
    }
    private var bootstrapped = false
    private var bootstrapTask: Task<Void, Never>?

    init(preferences: ChatPreferences = ChatPreferences(), credentials: any CredentialStorage = KeychainStore(),
         client: HTTPClient = HTTPClient(), databaseURL: URL = URL.applicationSupportDirectory.appending(path: "Tora/chat.sqlite3"),
         store: ConversationStore? = nil, apple: any AppleIntelligenceServing = AppleIntelligenceService(),
         images: GeneratedImageStore = GeneratedImageStore(), uploads: AttachmentStore = AttachmentStore()) {
        self.preferences = preferences
        self.credentials = credentials
        self.client = client
        self.chatGPT = ChatGPTAccountService(client: client, credentials: credentials)
        self.apple = apple
        self.images = images
        self.uploads = uploads
        self.databaseURL = databaseURL
        self.store = store
        self.serviceURL = preferences.serviceURL
        self.appearance = preferences.appearance
        self.language = preferences.language
        self.autoReadReplies = preferences.autoReadReplies
        self.readoutVoice = preferences.readoutVoice
        imageModelID = preferences.imageModelID
        L10n.use(preferences.language)
    }

    var owner: String { serviceURL + (account.map { "|account:\($0.id)" } ?? "|guest") }
    var identityGeneration: Int { contextVersion }
    var isAuthenticated: Bool { account != nil && sessionVerified && account?.banned != true }
    var canUseAccount: Bool { isAuthenticated && !isSigningOut }
    var requiresAuthentication: Bool { !isBootstrapping && !isAuthenticated }
    var models: [ChatModel] {
        guard canUseAccount else { return [] }
        let subscription = chatGPTStatus.flatMap { status -> [ChatModel]? in
            guard status.connected else { return nil }
            return status.models.filter { status.selectedModelIDs.contains($0.id) }.map { item in
                ChatModel(id: "codex:" + item.id, name: item.name, model: item.id, source: .chatGPT, baseURL: nil,
                          efforts: item.effortsDeclared ? item.efforts : [], allowed: true, providerID: "chatgpt", inputTypes: item.vision ? ["text", "image"] : ["text"])
            }
        } ?? []
        var available = officialModels + customModels.map(\.option) + subscription
        if appleCapabilities.localModel {
            available.append(ChatModel(id: "apple-local", name: L10n.text("Apple 本机模型"), model: "apple-local", source: .appleLocal, baseURL: nil, efforts: [], allowed: true, inputTypes: appleCapabilities.localImages ? ["text", "image"] : ["text"]))
        }
        if appleCapabilities.cloudModel {
            available.append(ChatModel(id: "apple-cloud", name: L10n.text("Apple 私有云模型"), model: "apple-cloud", source: .appleCloud, baseURL: nil, efforts: [], allowed: true, inputTypes: appleCapabilities.cloudImages ? ["text", "image"] : ["text"]))
        }
        return available
    }
    var isGenerating: Bool { generationID != nil }
    func isRenderingImage(_ messageID: UUID) -> Bool {
        generatingMessageID == messageID && generationID != nil && imageRenderingGeneration == generationID
    }
    var effectiveWorkspace: ChatWorkspace { workspace }
    var isImageWorkspace: Bool { workspace == .images }
    var showsCreationTabs: Bool { false }
    var selectedImageModel: ImageGenerationModel {
        let saved = conversation?.imageModelID ?? (conversation?.workspace == .images ? conversation?.modelID : nil) ?? imageModelID
        let id = ["doubao-seedream-5-0-260128", "doubao-seedream-5-0-lite-260128", "doubao-seedream-4-5-251128"].contains(saved) ? ImageGenerationModel.all[0].id : saved
        return ImageGenerationModel.all.first { $0.id == id } ?? ImageGenerationModel.all[0]
    }
    var selectedChatModel: ChatModel? {
        let id = conversation?.modelID ?? selectedModelID
        if let model = models.first(where: { $0.id == id }) { return model }
        if conversation?.workspace == .images { return models.first(where: { $0.id == selectedModelID }) ?? models.first(where: \.allowed) }
        return nil
    }
    private var chatExecutionModel: ChatModel? {
        if isImageWorkspace && webSearchEnabled { return officialModels.first { $0.allowed && $0.supportsDoubaoSearch } }
        return selectedChatModel
    }
    var selectedModel: ChatModel? { isImageWorkspace ? selectedImageModel.option : selectedChatModel }
    var reasoningEffort: String? {
        if isImageWorkspace { return nil }
        if selectedModel?.supportsThinkingToggle == true && !thinkingEnabled { return nil }
        if let conversation { return conversation.reasoningEffort }
        return draftEffort
    }
    var thinkingEnabled: Bool { conversation.map { $0.thinkingEnabled ?? true } ?? draftThinkingEnabled }
    var webSearchEnabled: Bool { conversation.map { $0.webSearchEnabled ?? false } ?? draftWebSearchEnabled }

    func setThinkingEnabled(_ enabled: Bool) async {
        guard canUseAccount, !isGenerating, let model = selectedModel else { return }
        if model.supportsThinkingToggle {
            draftThinkingEnabled = enabled
            if var current = conversation { current.thinkingEnabled = enabled; touch(&current); conversation = current; await save(current) }
        } else if !enabled && model.efforts.contains("none") { await chooseEffort("none") }
        else if enabled, let effort = model.efforts.first(where: { $0 != "none" }) { await chooseEffort(effort) }
    }

    func setWebSearchEnabled(_ enabled: Bool) async {
        guard canUseAccount, !isGenerating, selectedModel != nil else { return }
        draftWebSearchEnabled = enabled
        if var current = conversation { current.webSearchEnabled = enabled; touch(&current); conversation = current; await save(current) }
    }
    var canSend: Bool {
        guard canUseAccount, !isBootstrapping, !isGenerating, !isAppleBusy, !isVoiceBusy, !isImportingAttachments, !isSigningOut, storageError == nil, store != nil,
              (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftAttachments.isEmpty),
              let model = selectedModel, model.allowed else { return false }
        guard mediaValidationError == nil, chatExecutionModel?.allowed == true else { return false }
        if model.source == .official, !isImageWorkspace, (!sessionVerified || account?.banned == true || needsVerification) { return false }
        return reasoningEffort == nil || model.efforts.contains(reasoningEffort!)
    }
    var canRetry: Bool {
        guard canUseAccount, !isGenerating, !isAppleBusy, storageError == nil, let model = selectedModel, model.allowed,
              let message = conversation?.messages.last,
              reasoningEffort == nil || model.efforts.contains(reasoningEffort!) else { return false }
        guard mediaValidationError == nil, !isVoiceBusy, !isImportingAttachments else { return false }
        if model.source == .official, !isImageWorkspace, (!sessionVerified || account?.banned == true || needsVerification) { return false }
        return message.role == .assistant && (message.status == .failed || message.status == .stopped)
    }

    func authenticationService() throws -> AuthService {
        AuthService(baseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), client: client)
    }

    func bootstrap() async {
        if let bootstrapTask { await bootstrapTask.value; return }
        guard !bootstrapped else { return }
        let work = Task { @MainActor in await self.performBootstrap() }
        bootstrapTask = work
        await work.value
        bootstrapTask = nil
    }

    private func performBootstrap() async {
        guard !bootstrapped else { return }
        bootstrapped = true
        defer {
            isBootstrapping = false
            if !isAuthenticated { sheet = .login }
        }
        do {
            let normalized = try HTTPClient.httpsURL(serviceURL, originOnly: true).absoluteString
            serviceURL = normalized
            if store == nil {
                let url = databaseURL
                store = try await Task.detached { try ConversationStore(url: url) }.value
            }
            if let value = try credentials.string(for: sessionKey) {
                let cached = try JSONDecoder().decode(AuthSession.self, from: Data(value.utf8))
                authSession = cached
                account = cached.profile
            }
            try await loadLocalContext()
        } catch {
            banner = message(for: error)
            if store == nil { storageError = L10n.text("无法打开本机聊天记录。请检查存储空间后重试。") }
        }
        if authSession != nil { await refreshAccount() }
    }

    func refreshAccount() async {
        guard let saved = authSession, !isRefreshingModels else { return }
        let restoringLogin = !sessionVerified
        let context = contextVersion
        isRefreshingModels = true
        defer { if context == contextVersion { isRefreshingModels = false } }
        let service: AuthService
        do {
            service = try authenticationService()
            let verified = try await service.session(token: saved.token)
            try Task.checkCancellation()
            guard context == contextVersion else { return }
            guard verified.profile.id == account?.id else {
                await expireSession(expectedContext: context)
                return
            }
            authSession = verified
            account = verified.profile
            sessionVerified = true
            do { try persistSession(verified) }
            catch { banner = message(for: error) }
        } catch {
            guard context == contextVersion, !isCancellation(error) else { return }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
            } else {
                // An unavailable network cannot revoke a session already verified in this process.
                if restoringLogin {
                    sessionVerified = false
                    banner = L10n.text("暂时无法确认登录，已保留本机记录。\(message(for: error))")
                }
            }
            return
        }
        if account?.banned == true {
            await stopGeneration()
            guard context == contextVersion else { return }
            officialModels = []
            banner = account?.banReason ?? L10n.text("账号目前不可用。")
            return
        }
        if restoringLogin {
            do { try await loadLocalContext() }
            catch { banner = message(for: error) }
            guard context == contextVersion, !Task.isCancelled else { return }
            // A saved session is ready after /auth/me and local data restore.
            // Catalog and subscription refresh must not hold the launch screen open.
            if isAuthenticated {
                isBootstrapping = false
                if sheet == .login { sheet = nil }
            }
        }
        do {
            let catalog = try await service.catalog(token: saved.token)
            try Task.checkCancellation()
            guard context == contextVersion else { return }
            applyCatalog(catalog)
        } catch {
            guard context == contextVersion, !isCancellation(error) else { return }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
                return
            }
            officialModels = []
            banner = L10n.text("登录已确认，但官方模型目录暂不可用。\(message(for: error))")
        }
        if context == contextVersion {
            await refreshChatGPTStatus()
            if context == contextVersion, restoringLogin, isAuthenticated, sheet == .login { sheet = nil }
        }
    }

    func appleAuthorizationChallenge(linking: Bool) async throws -> AppleAuthChallenge {
        if linking { try requireAuthenticated() }
        let identity = contextVersion
        let baseURL = try HTTPClient.httpsURL(serviceURL, originOnly: true)
        let challenge = try await AuthService(baseURL: baseURL, client: client).appleChallenge(linking: linking, token: linking ? authSession?.token : nil)
        guard !Task.isCancelled, identity == contextVersion,
              challenge.id.count == 64, challenge.nonce.count == 64,
              challenge.expires_at.isFinite, challenge.expires_at > 0 else { throw CancellationError() }
        return challenge
    }

    func completeAppleAuthorization(identityToken: String, challengeID: String, linking: Bool, expectedIdentity: Int) async throws {
        guard !Task.isCancelled, expectedIdentity == contextVersion, !isSigningOut else { throw CancellationError() }
        let baseURL = try HTTPClient.httpsURL(serviceURL, originOnly: true)
        let service = AuthService(baseURL: baseURL, client: client)
        if linking {
            try requireAuthenticated()
            guard let token = authSession?.token else { throw CancellationError() }
            let result = try await service.linkApple(identityToken: identityToken, challengeID: challengeID, token: token)
            guard !Task.isCancelled, expectedIdentity == contextVersion, canUseAccount else { throw CancellationError() }
            appleAccountLink = result
        } else {
            let session = try await service.appleSignIn(identityToken: identityToken, challengeID: challengeID)
            guard !Task.isCancelled, expectedIdentity == contextVersion else { throw CancellationError() }
            try await acceptSession(session, from: baseURL)
        }
    }

    func refreshAppleAccountLink() async {
        guard canUseAccount, let token = authSession?.token else { return }
        let identity = contextVersion
        do {
            let service = AuthService(baseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), client: client)
            let result = try await service.appleAccount(token: token)
            guard !Task.isCancelled, identity == contextVersion, canUseAccount else { return }
            appleAccountLink = result
        } catch { if identity == contextVersion, !isCancellation(error) { show(error) } }
    }

    func acceptSession(_ session: AuthSession, from baseURL: URL) async throws {
        let requestedURL = try HTTPClient.httpsURL(baseURL.absoluteString, originOnly: true)
        let service = AuthService(baseURL: requestedURL, client: client)
        let startingContext = contextVersion
        try Task.checkCancellation()
        guard HTTPClient.sameOrigin(try HTTPClient.httpsURL(serviceURL, originOnly: true), requestedURL) else { throw CancellationError() }
        await stopGeneration()
        try Task.checkCancellation()
        guard startingContext == contextVersion else { throw CancellationError() }
        let previousOwner = owner
        await chatGPT.suspend(owner: previousOwner)
        try Task.checkCancellation()
        guard startingContext == contextVersion else { throw CancellationError() }
        try persistSession(session)
        historyPrefetch?.cancel(); cachedConversations.removeAll(); conversationCacheOrder.removeAll(); historyOpenRequest = UUID()
        contextVersion += 1
        let context = contextVersion
        authSession = session
        account = session.profile
        sessionVerified = true
        officialModels = []
        chatGPTStatus = nil
        sheet = .login
        conversation = nil
        draft = ""
        needsVerification = false
        try await loadLocalContext()
        try Task.checkCancellation()
        guard context == contextVersion else { throw CancellationError() }
        if session.profile.banned == true {
            banner = session.profile.banReason ?? L10n.text("账号目前不可用。")
            sheet = .login
            return
        }
        isRefreshingModels = true
        defer { if context == contextVersion { isRefreshingModels = false } }
        do {
            let catalog = try await service.catalog(token: session.token)
            try Task.checkCancellation()
            guard context == contextVersion else { throw CancellationError() }
            applyCatalog(catalog)
        } catch {
            guard context == contextVersion, !isCancellation(error) else { throw CancellationError() }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
                throw error
            }
            banner = message(for: error)
        }
        if context == contextVersion {
            await refreshChatGPTStatus()
            if context == contextVersion, isAuthenticated { sheet = nil }
        }
    }

    func signOut() async {
        guard !isSigningOut else { return }
        let startingContext = contextVersion
        isSigningOut = true
        defer { isSigningOut = false }
        await stopGeneration()
        guard startingContext == contextVersion else { return }
        let saved = authSession
        let service = try? authenticationService()
        let context: Int
        do {
            try credentials.set(nil, for: sessionKey)
            context = try await switchToGuest()
            if context == contextVersion { sheet = nil }
        } catch {
            banner = message(for: error)
            return
        }
        if let saved, let service {
            do { try await service.logout(token: saved.token) }
            catch {
                if context == contextVersion, !isCancellation(error) { banner = L10n.text("本机已退出，服务端注销未确认。\(message(for: error))") }
            }
        }
    }

    func configureService(_ value: String) async throws {
        let url = try HTTPClient.httpsURL(value, originOnly: true)
        guard url.absoluteString != serviceURL else { return }
        let startingContext = contextVersion
        await stopGeneration()
        try Task.checkCancellation()
        guard startingContext == contextVersion else { throw CancellationError() }
        await chatGPT.suspend(owner: owner)
        try Task.checkCancellation()
        guard startingContext == contextVersion else { throw CancellationError() }
        try credentials.set(nil, for: sessionKey)
        historyPrefetch?.cancel(); cachedConversations.removeAll(); conversationCacheOrder.removeAll(); historyOpenRequest = UUID()
        contextVersion += 1
        let context = contextVersion
        serviceURL = url.absoluteString
        preferences.serviceURL = serviceURL
        authSession = nil
        account = nil
        imageQuota = nil; imageQuotaOwner = nil; workspace = .chat
        imageQuotaCheckID = nil; isCheckingImageQuota = false
        officialModels = []
        sessionVerified = false
        isRefreshingModels = false
        needsVerification = false
        conversation = nil
        draft = ""
        try await loadLocalContext()
        guard context == contextVersion else { throw CancellationError() }
        banner = L10n.text("服务地址已更新。账号与聊天记录按服务隔离，请重新登录。")
    }

    func completeVerification(_ token: String) async throws {
        guard let session = authSession else { throw ChatError.http(401, nil, L10n.text("请先登录。")) }
        let context = contextVersion
        let service = try authenticationService()
        try await service.verifyTrial(token: session.token, verification: token)
        try Task.checkCancellation()
        guard context == contextVersion else { throw CancellationError() }
        needsVerification = false
        await refreshAccount()
        try Task.checkCancellation()
        guard context == contextVersion else { throw CancellationError() }
        if account?.banned != true {
            banner = sessionVerified ? L10n.text("验证已完成，可以重新发送或重试上一条消息。") : L10n.text("验证已完成，但暂时无法确认账号连接，请恢复网络后刷新。")
        }
        sheet = nil
    }

    func saveCustomModel(_ value: CustomModel, apiKey: String) throws {
        try requireAuthenticated()
        guard !isGenerating else { throw ChatError.invalidResponse(L10n.text("请先停止当前回答再修改模型。")) }
        var model = try normalizedModel(value)
        let provider = ModelProvider.find(model.providerID)
        let key = try normalizedAPIKey(apiKey)
        let previous = customModels.first { $0.id == model.id }
        let sameOrigin = try previous.map { try HTTPClient.sameOrigin(HTTPClient.httpsURL($0.baseURL), HTTPClient.httpsURL(model.baseURL)) } ?? false
        let reference = sameOrigin ? (previous?.credentialID ?? previous?.id ?? model.id) : "credential-" + UUID().uuidString.lowercased()
        let existing = sameOrigin ? try credentials.string(for: credentialKey(reference)) : nil
        guard !provider.requiresKey || !key.isEmpty || existing?.isEmpty == false else {
            throw ChatError.invalidResponse(L10n.text("请填写此服务商的 API Key。"))
        }
        if !key.isEmpty { try credentials.set(key, for: credentialKey(reference)) }
        model.credentialID = reference
        var items = customModels
        if let index = items.firstIndex(where: { $0.id == model.id }) { items[index] = model }
        else { items.append(model) }
        try preferences.saveModels(items, owner: owner)
        customModels = items
        if selectedModelID == nil && conversation == nil {
            selectedModelID = model.id
            draftEffort = nil
            preferences.selectModel(model.id, owner: owner)
        }
    }

    func saveProviderModels(providerID: String, baseURL: String, modelIDs: [String], apiKey: String, inputTypes: [String: [String]] = [:]) throws {
        try requireAuthenticated()
        guard !isGenerating else { throw ChatError.invalidResponse(L10n.text("请先停止当前回答再修改模型。")) }
        let provider = ModelProvider.find(providerID)
        let base = try HTTPClient.httpsURL(baseURL).absoluteString
        if !provider.allowsCustomAddress, base != provider.baseURL {
            throw ChatError.invalidResponse(L10n.text("此服务商使用预设地址；自建网关请选“自定义”。"))
        }
        var seen = Set<String>()
        let ids = modelIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { seen.insert($0).inserted }
        guard !ids.isEmpty, ids.count <= 200, ids.allSatisfy({ !$0.isEmpty && $0.count <= 200 }) else {
            throw ChatError.invalidResponse(L10n.text("请选择模型，或填写有效的模型 ID。"))
        }
        let key = try normalizedAPIKey(apiKey)
        let existingGroup = customModels.filter { $0.providerID == provider.id && $0.baseURL == base }
        let reference = existingGroup.first.map { $0.credentialID ?? $0.id } ?? "credential-" + UUID().uuidString.lowercased()
        let savedKey = try credentials.string(for: credentialKey(reference))
        guard !provider.requiresKey || !key.isEmpty || savedKey?.isEmpty == false else {
            throw ChatError.invalidResponse(L10n.text("请填写此服务商的 API Key。"))
        }
        var items = customModels
        var references = Set<String>()
        for id in ids {
            if let index = items.firstIndex(where: { $0.providerID == provider.id && $0.baseURL == base && $0.model == id }) {
                items[index].enabled = true
                if let types = inputTypes[id] { items[index].inputTypes = types }
                references.insert(items[index].credentialID ?? items[index].id)
            } else {
                var item = CustomModel(name: String(id.prefix(80)), model: id, baseURL: base)
                item.providerID = provider.id
                item.enabled = true
                item.inputTypes = inputTypes[id]
                item.credentialID = reference
                item = try normalizedModel(item)
                items.append(item)
                references.insert(reference)
            }
        }
        if !key.isEmpty {
            for value in references { try credentials.set(key, for: credentialKey(value)) }
        }
        try preferences.saveModels(items, owner: owner)
        customModels = items
    }

    func hasCredential(for model: CustomModel) -> Bool {
        guard canUseAccount else { return false }
        return ((try? credentials.string(for: credentialKey(model.credentialID ?? model.id))) ?? nil)?.isEmpty == false
    }

    func removeCustomModel(_ model: CustomModel) throws {
        try requireAuthenticated()
        guard !isGenerating else { throw ChatError.invalidResponse(L10n.text("请先停止当前回答再移除模型。")) }
        let items = customModels.filter { $0.id != model.id }
        let reference = model.credentialID ?? model.id
        if !items.contains(where: { ($0.credentialID ?? $0.id) == reference }) {
            try credentials.set(nil, for: credentialKey(reference))
        }
        try preferences.saveModels(items, owner: owner)
        customModels = items
        if selectedModelID == model.id {
            selectedModelID = nil
            preferences.selectModel(nil, owner: owner)
        }
    }

    func fetchModelIDs(_ model: CustomModel, apiKey: String) async throws -> [String] {
        try await fetchModelCatalog(model, apiKey: apiKey).map(\.id)
    }

    func fetchModelCatalog(_ model: CustomModel, apiKey: String) async throws -> [ModelCatalogDescriptor] {
        try requireAuthenticated()
        let context = contextVersion
        let base = try HTTPClient.httpsURL(model.baseURL)
        let provider = ModelProvider.find(model.providerID)
        if !provider.allowsCustomAddress, base.absoluteString != provider.baseURL {
            throw ChatError.invalidResponse(L10n.text("此服务商使用预设地址；自建网关请选“自定义”。"))
        }
        let typedKey = try normalizedAPIKey(apiKey)
        let saved = customModels.first { $0.id == model.id }
            ?? customModels.first { $0.providerID == model.providerID && $0.baseURL == base.absoluteString }
        var storedKey: String?
        if let saved, HTTPClient.sameOrigin(try HTTPClient.httpsURL(saved.baseURL), base) {
            storedKey = try credentials.string(for: credentialKey(saved.credentialID ?? saved.id))
        }
        let credential = typedKey.isEmpty ? storedKey : typedKey
        let response: ModelList = try await client.json(at: base.appending(path: "models"), token: credential)
        try Task.checkCancellation()
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        var seen = Set<String>()
        let ids = response.data.filter { !$0.id.isEmpty && $0.id.count <= 200 && seen.insert($0.id).inserted }
        guard !ids.isEmpty else { throw ChatError.invalidResponse(L10n.text("此服务没有返回可选择的模型，可检查地址或手填模型 ID。")) }
        return ids
    }

    private func normalizedAPIKey(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.count <= 8192, key.rangeOfCharacter(from: .newlines) == nil else { throw ChatError.credentials }
        return key
    }

    private func normalizedModel(_ value: CustomModel) throws -> CustomModel {
        var model = value
        let provider = ModelProvider.find(value.providerID)
        model.providerID = provider.id
        model.enabled = value.enabled ?? true
        model.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        model.model = value.model.trimmingCharacters(in: .whitespacesAndNewlines)
        model.baseURL = try HTTPClient.httpsURL(value.baseURL).absoluteString
        guard !model.name.isEmpty, model.name.count <= 80, !model.model.isEmpty, model.model.count <= 200 else {
            throw ChatError.invalidResponse(L10n.text("请填写模型名称和模型 ID。"))
        }
        if !provider.allowsCustomAddress, model.baseURL != provider.baseURL {
            throw ChatError.invalidResponse(L10n.text("此服务商使用预设地址；自建网关请选“自定义”。"))
        }
        return model
    }

    func refreshChatGPTStatus() async {
        guard canUseAccount else { chatGPTStatus = nil; return }
        let context = contextVersion
        let requestedOwner = owner
        do {
            let status = try await chatGPT.status(owner: requestedOwner)
            guard context == contextVersion, canUseAccount else { return }
            chatGPTStatus = status
        } catch {
            if context == contextVersion { banner = message(for: error) }
        }
    }

    func beginChatGPTLogin() async throws -> ChatGPTDeviceFlow {
        try requireAuthenticated()
        let context = contextVersion
        let requestedOwner = owner
        let flow = try await chatGPT.startLogin(owner: requestedOwner)
        guard context == contextVersion, canUseAccount else {
            await chatGPT.cancelLogin(owner: requestedOwner, flowID: flow.id)
            throw CancellationError()
        }
        return flow
    }

    func pollChatGPTLogin(_ flow: ChatGPTDeviceFlow) async throws -> ChatGPTLoginResult {
        try requireAuthenticated()
        let context = contextVersion
        let result = try await chatGPT.pollLogin(flow, owner: owner)
        try Task.checkCancellation()
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        if case .connected = result { await refreshChatGPTStatus() }
        return result
    }

    func cancelChatGPTLogin(_ flow: ChatGPTDeviceFlow) async {
        await chatGPT.cancelLogin(owner: owner, flowID: flow.id)
    }

    func fetchChatGPTModels() async throws -> [ChatGPTCatalogModel] {
        try requireAuthenticated()
        let context = contextVersion
        let items = try await chatGPT.catalog(owner: owner)
        try Task.checkCancellation()
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        await refreshChatGPTStatus()
        return items
    }

    func selectChatGPTModels(_ ids: [String]) async throws {
        try requireAuthenticated()
        guard !isGenerating else { throw ChatError.invalidResponse(L10n.text("请先停止当前回答再修改模型。")) }
        let context = contextVersion
        try await chatGPT.selectModels(ids, owner: owner)
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        await refreshChatGPTStatus()
    }

    func disconnectChatGPT() async throws {
        try requireAuthenticated()
        let context = contextVersion
        let requestedOwner = owner
        if selectedModel?.source == .chatGPT { await stopGeneration() }
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        try await chatGPT.disconnect(owner: requestedOwner)
        guard context == contextVersion else { throw CancellationError() }
        chatGPTStatus = nil
    }

    func chooseModel(_ model: ChatModel) async {
        guard canUseAccount, !isGenerating, model.allowed else { return }
        if model.source == .appleLocal && !appleCapabilities.localModel { return }
        if model.source == .appleCloud && !appleCapabilities.cloudModel { return }
        selectedModelID = model.id
        draftEffort = defaultEffort(for: model)
        preferences.selectModel(model.id, owner: owner)
        if var current = conversation {
            current.modelID = model.id
            current.reasoningEffort = draftEffort
            touch(&current)
            conversation = current
            await save(current)
        }
    }

    func chooseEffort(_ effort: String) async {
        guard !isGenerating, let model = selectedModel, model.efforts.contains(effort) else { return }
        draftEffort = effort
        if var current = conversation {
            current.reasoningEffort = effort
            touch(&current)
            conversation = current
            await save(current)
        }
    }

    func newConversation() async {
        imageQuotaCheckID = nil; isCheckingImageQuota = false
        guard canUseAccount else { sheet = .login; return }
        resetDraftInputs()
        cancelAppleAssistance()
        let context = contextVersion
        await stopGeneration()
        guard context == contextVersion, canUseAccount else { return }
        conversation = nil
        draft = ""
        draftEffort = models.first(where: { $0.id == selectedModelID }).flatMap(defaultEffort)
        draftThinkingEnabled = true
        draftWebSearchEnabled = false
        workspace = .chat
        sheet = nil
    }

    func openConversation(_ id: UUID) async {
        imageQuotaCheckID = nil; isCheckingImageQuota = false
        resetDraftInputs()
        cancelAppleAssistance()
        guard canUseAccount else { sheet = .login; return }
        let request = UUID(); historyOpenRequest = request
        await stopGeneration()
        guard let store else { return }
        let context = contextVersion
        do {
            let loaded: Conversation?
            if let cached = cachedConversations[id], cached.owner == owner,
               summaries.first(where: { $0.id == id })?.revision == cached.revision { loaded = cached }
            else { loaded = try await store.load(id: id, owner: owner) }
            guard var value = loaded, context == contextVersion, request == historyOpenRequest else { return }
            if value.messages.contains(where: { $0.status == .streaming }) {
                let lastObserved = value.updatedAt
                for index in value.messages.indices where value.messages[index].status == .streaming {
                    if let trace = value.messages[index].activityTrace {
                        value.messages[index].activityTrace?.finish(at: max(trace.startedAt, lastObserved))
                    }
                    value.messages[index].status = .stopped
                    value.messages[index].synchronizeReplyVersion()
                }
                touch(&value)
                try await store.save(value)
            }
            guard context == contextVersion, request == historyOpenRequest else { return }
            conversation = value
            workspace = value.inputMode ?? value.workspace ?? .chat
            draft = ""
            sheet = nil
        } catch { if context == contextVersion { banner = message(for: error) } }
    }

    func searchHistory(_ query: String) async {
        historyQuery = query
        await loadHistory(reset: true)
    }

    func loadHistory(reset: Bool = false) async {
        guard canUseAccount, let store else {
            summaries = []
            hasMoreHistory = false
            isLoadingHistory = false
            return
        }
        let context = contextVersion
        let query = historyQuery
        let semantic = semanticHistory && appleCapabilities.semanticSearch
        let offset = reset ? 0 : summaries.count
        if !reset && (isLoadingHistory || !hasMoreHistory) { return }
        isLoadingHistory = true
        do {
            if semantic && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                var candidates: [ConversationSummary] = []
                while true {
                    let page = try await store.list(owner: owner, limit: 200, offset: candidates.count)
                    try Task.checkCancellation()
                    guard context == contextVersion, query == historyQuery, semanticHistory else { return }
                    candidates += page
                    if page.count < 200 { break }
                }
                let matches = try await apple.semanticSearch(query: query, candidates: candidates)
                guard context == contextVersion, query == historyQuery, semanticHistory else { return }
                summaries = matches
                hasMoreHistory = false
                isLoadingHistory = false
                return
            }
            let rows = try await store.list(owner: owner, query: query, limit: 50, offset: offset)
            guard context == contextVersion, query == historyQuery,
                  semantic == (semanticHistory && appleCapabilities.semanticSearch) else { return }
            summaries = reset ? rows : summaries + rows.filter { row in !summaries.contains(where: { $0.id == row.id }) }
            hasMoreHistory = rows.count == 50
            prefetchConversations(Array(summaries.prefix(12)), context: context)
        } catch { if context == contextVersion, query == historyQuery { banner = message(for: error) } }
        if context == contextVersion, query == historyQuery, semantic == (semanticHistory && appleCapabilities.semanticSearch) { isLoadingHistory = false }
    }

    func renameConversation(_ id: UUID, title: String) async {
        guard canUseAccount else { sheet = .login; return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, let store else { return }
        let context = contextVersion
        do {
            if var current = conversation, current.id == id {
                current.title = title
                current.userRenamed = true
                touch(&current)
                conversation = current
                try await store.save(current)
            } else {
                _ = try await store.rename(id: id, owner: owner, title: title)
            }
            if context == contextVersion { await loadHistory(reset: true) }
        } catch { if context == contextVersion { banner = message(for: error) } }
    }

    func deleteConversation(_ id: UUID) async {
        guard canUseAccount else { sheet = .login; return }
        titleTasks[id]?.cancel()
        titleTasks[id] = nil
        titleRequests[id] = nil
        if conversation?.id == id { cancelAppleAssistance(); resetDraftInputs() }
        if conversation?.id == id { await stopGeneration() }
        guard let store else { return }
        let context = contextVersion
        let requestedOwner = owner
        do {
            let removedImages = try await store.load(id: id, owner: requestedOwner)?.messages.flatMap(\.referencedReplyImageIDs) ?? []
            let removedUploads = try await store.load(id: id, owner: requestedOwner)?.messages.flatMap { $0.attachments ?? [] }.map(\.id) ?? []
            guard context == contextVersion, canUseAccount else { return }
            try await store.delete(id: id, owner: requestedOwner)
            cachedConversations[id] = nil; conversationCacheOrder.removeAll { $0 == id }
            await images.remove(ids: removedImages, owner: requestedOwner)
            await uploads.remove(removedUploads, owner: requestedOwner)
            guard context == contextVersion else { return }
            if conversation?.id == id { conversation = nil; draft = "" }
            await loadHistory(reset: true)
        } catch { if context == contextVersion { banner = message(for: error) } }
    }

    func clearHistory() async {
        guard canUseAccount else { sheet = .login; return }
        pauseAppleIntelligence()
        cancelAppleAssistance()
        resetDraftInputs()
        let context = contextVersion
        let requestedOwner = owner
        await stopGeneration()
        guard context == contextVersion, let store else { return }
        do {
            try await store.clear(owner: requestedOwner)
            cachedConversations.removeAll(); conversationCacheOrder.removeAll()
            await images.clear(owner: requestedOwner)
            await uploads.clear(owner: requestedOwner)
            guard context == contextVersion else { return }
            conversation = nil
            draft = ""
            summaries = []
            hasMoreHistory = false
            storageError = nil
            banner = L10n.text("已清除此设备上当前身份的聊天记录。")
        } catch { if context == contextVersion { banner = message(for: error) } }
    }

    func retryStorage() async {
        do {
            if canUseAccount, let store, let conversation { try await store.save(conversation) }
            else if store == nil {
                let url = databaseURL
                store = try await Task.detached { try ConversationStore(url: url) }.value
            }
            storageError = nil
            await loadHistory(reset: true)
        } catch { storageError = message(for: error) }
    }

    func sendDraft() {
        guard !isCheckingImageQuota else { return }
        sendPreparedDraft()
    }

    private func sendPreparedDraft() {
        guard canSend, let model = chatExecutionModel, model.allowed else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = draftAttachments
        var current = conversation ?? Conversation(owner: owner, title: text.isEmpty ? (attached.first?.name ?? L10n.text("附件对话")) : String(text.prefix(28)), modelID: selectedChatModel?.id ?? selectedModelID ?? OfficialChatPolicy.selectionID, reasoningEffort: draftEffort)
        if conversation == nil {
            current.workspace = workspace == .writing ? .writing : nil
            current.inputMode = workspace
            current.thinkingEnabled = draftThinkingEnabled; current.webSearchEnabled = draftWebSearchEnabled
        }
        current.messages.append(ChatMessage(role: .user, text: text, attachments: attached.isEmpty ? nil : attached,
                                           latestReminder: model.supportsDeepSeekFeatures ? DeepSeekMetadata.reminder() : nil))
        if workspace == .images { current.imageModelID = selectedImageModel.id }
        let assistant = ChatMessage(role: .assistant, status: .streaming, responseModelID: model.model, imageGeneration: false)
        current.messages.append(assistant)
        touch(&current)
        conversation = current
        draft = ""
        draftAttachments = []
        draftEpoch = UUID()
        startGeneration(model: model, assistantID: assistant.id)
    }

    func retryLastMessage() {
        guard canRetry, let id = conversation?.messages.last?.id else { return }
        regenerateReply(id)
    }

    func canEditUserMessage(_ id: UUID) -> Bool {
        guard canUseAccount, !isGenerating, !isVoiceBusy, !isAppleBusy, !isImportingAttachments, storageError == nil,
              let model = selectedModel, model.allowed,
              reasoningEffort == nil || model.efforts.contains(reasoningEffort!),
              conversation?.messages.contains(where: { $0.id == id && $0.role == .user }) == true else { return false }
        return isImageWorkspace || model.source != .official || !needsVerification
    }

    func editUserMessage(_ id: UUID, text: String) async throws {
        guard canEditUserMessage(id), let original = conversation, let store, let activeModel = chatExecutionModel,
              let position = original.messages.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || original.messages[position].attachments?.isEmpty == false else { throw CancellationError() }
        let model = activeModel
        let identity = contextVersion
        var copiedUploads: [UUID] = [], copiedImages: [UUID] = []
        var branch = original
        branch.id = UUID(); branch.createdAt = Date(); branch.updatedAt = Date(); branch.revision = 0
        branch.title = original.title
        branch.titleGenerated = true; branch.messages = []
        do {
            try await store.save(original)
            for source in original.messages.prefix(position + 1) {
                try Task.checkCancellation()
                var copy = source
                copy.id = UUID(); copy.replyVersions = nil; copy.selectedReplyVersion = nil; copy.feedback = nil
                if let attachments = source.attachments {
                    var duplicates: [ChatAttachment] = []
                    for attachment in attachments {
                        let duplicate = try await uploads.duplicate(attachment, owner: original.owner)
                        copiedUploads.append(duplicate.id); duplicates.append(duplicate)
                    }
                    copy.attachments = duplicates
                }
                if let imageID = source.imageID {
                    let duplicate = try await images.duplicate(id: imageID, owner: original.owner)
                    copiedImages.append(duplicate); copy.imageID = duplicate
                }
                branch.messages.append(copy)
            }
            guard !Task.isCancelled, identity == contextVersion, conversation?.id == original.id,
                  conversation?.revision == original.revision, canEditUserMessage(id) else { throw CancellationError() }
            branch.messages[position].text = text; branch.messages[position].createdAt = Date()
            branch.messages[position].latestReminder = model.supportsDeepSeekFeatures ? DeepSeekMetadata.reminder() : nil
            let assistant = ChatMessage(role: .assistant, status: .streaming, responseModelID: model.model, imageGeneration: false)
            branch.messages.append(assistant)
            try await store.save(branch)
            guard !Task.isCancelled, identity == contextVersion, conversation?.id == original.id,
                  conversation?.revision == original.revision, canEditUserMessage(id) else {
                try? await store.delete(id: branch.id, owner: original.owner); throw CancellationError()
            }
            copiedUploads = []; copiedImages = []
            conversation = branch; draftEpoch = UUID()
            startGeneration(model: model, assistantID: assistant.id)
            await loadHistory(reset: true)
        } catch {
            await uploads.remove(copiedUploads, owner: original.owner)
            await images.remove(ids: copiedImages, owner: original.owner)
            throw error
        }
    }

    func canRegenerateReply(_ id: UUID) -> Bool {
        guard canUseAccount, !isGenerating, !isVoiceBusy, !isAppleBusy, !isImportingAttachments,
              storageError == nil, let selected = selectedModel, selected.allowed,
              reasoningEffort == nil || selected.efforts.contains(reasoningEffort!),
              let current = conversation, let index = current.messages.firstIndex(where: { $0.id == id }),
              current.messages[index].role == .assistant, current.messages[index].status != .streaming,
              current.messages.prefix(index).contains(where: { $0.role == .user }) else { return false }
        return isImageWorkspace || selected.source != .official || !needsVerification
    }

    func regenerateReply(_ id: UUID) {
        guard canRegenerateReply(id), let model = chatExecutionModel, var current = conversation,
              let index = current.messages.firstIndex(where: { $0.id == id }) else { return }
        let target = model
        current.messages[index].beginReplyVersion(modelID: target.model)
        touch(&current)
        conversation = current
        startGeneration(model: target, assistantID: id)
    }

    func selectReplyVersion(messageID: UUID, index: Int) async {
        guard canUseAccount, !isGenerating, var current = conversation,
              let position = current.messages.firstIndex(where: { $0.id == messageID }) else { return }
        current.messages[position].selectReplyVersion(index)
        touch(&current); conversation = current
        await save(current)
    }

    func submitReplyFeedback(messageID: UUID, rating: Int, reasons: [ReplyFeedbackReason] = [], comment: String = "") async throws {
        try requireAuthenticated()
        guard !isGenerating, let session = authSession, let current = conversation,
              let index = current.messages.firstIndex(where: { $0.id == messageID }),
              current.messages[index].role == .assistant, [-1, 0, 1].contains(rating) else { throw CancellationError() }
        let identity = contextVersion
        let reply = current.messages[index]
        let versionID = reply.replyVersionID
        let text = String(comment.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.prefix(2000))
        let question = current.messages.prefix(index).last(where: { $0.role == .user })?.text ?? ""
        let request = ReplyFeedbackRequest(conversation_id: current.id.uuidString, message_id: reply.id.uuidString,
            version_id: versionID.uuidString, model_id: reply.responseModelID ?? current.modelID, rating: rating,
            reasons: rating == -1 ? reasons : [], comment: rating == -1 ? text : "",
            question: String(question.unicodeScalars.prefix(4000)), answer: String(reply.text.unicodeScalars.prefix(20000)))
        do {
            let receipt = try await ReplyFeedbackService(client: client).submit(request,
                baseURL: HTTPClient.httpsURL(serviceURL, originOnly: true), token: session.token)
            guard identity == contextVersion, canUseAccount, var updated = conversation, updated.id == current.id,
                  let position = updated.messages.firstIndex(where: { $0.id == messageID }) else { throw CancellationError() }
            let feedback = rating == 0 ? nil : ReplyFeedback(rating: rating, reasons: request.reasons,
                comment: request.comment, receiptID: receipt.id, submittedAt: Date())
            if updated.messages[position].replyVersionID == versionID {
                updated.messages[position].feedback = feedback
                updated.messages[position].synchronizeReplyVersion()
            } else if let version = updated.messages[position].replyVersions?.firstIndex(where: { $0.id == versionID }) {
                updated.messages[position].replyVersions?[version].feedback = feedback
            }
            touch(&updated); conversation = updated
            await save(updated)
        } catch {
            if identity == contextVersion, (error as? ChatError)?.requiresLogin == true { await expireSession(expectedContext: identity) }
            throw error
        }
    }

    func stopGeneration() async {
        guard let task = generationTask else { return }
        isStopping = true
        task.cancel()
        await task.value
    }

    func show(_ error: Error) { banner = message(for: error) }

    func dismissFeedback(_ id: UUID) {
        guard let notice = feedbackNotice, notice.id == id else { return }
        feedbackNotice = nil
        if notice.kind == .message { banner = nil }
    }

    private var sessionKey: String { "session." + ChatPreferences.scope(serviceURL) }
    private func credentialKey(_ id: String) -> String { "model." + ChatPreferences.scope(owner) + "." + id }
    private func modelKey(_ id: String) -> String {
        credentialKey(customModels.first(where: { $0.id == id })?.credentialID ?? id)
    }

    private func requireAuthenticated() throws {
        guard canUseAccount else { throw ChatError.http(401, nil, L10n.text("请先登录并确认账号连接。")) }
    }

    private func persistSession(_ session: AuthSession) throws {
        let data = try JSONEncoder().encode(session)
        guard let text = String(data: data, encoding: .utf8) else { throw ChatError.credentials }
        try credentials.set(text, for: sessionKey)
    }

    private func switchToGuest() async throws -> Int {
        let previousOwner = owner
        historyPrefetch?.cancel(); cachedConversations.removeAll(); conversationCacheOrder.removeAll(); historyOpenRequest = UUID()
        contextVersion += 1
        let context = contextVersion
        authSession = nil
        account = nil
        imageQuota = nil; imageQuotaOwner = nil; workspace = .chat
        imageQuotaCheckID = nil; isCheckingImageQuota = false
        sessionVerified = false
        officialModels = []
        chatGPTStatus = nil
        isRefreshingModels = false
        needsVerification = false
        conversation = nil
        draft = ""
        await chatGPT.suspend(owner: previousOwner)
        guard context == contextVersion else { return context }
        try await loadLocalContext()
        return context
    }

    private func expireSession(expectedContext: Int) async {
        guard expectedContext == contextVersion else { return }
        await stopGeneration()
        guard expectedContext == contextVersion else { return }
        sessionVerified = false
        officialModels = []
        chatGPTStatus = nil
        needsVerification = false
        sheet = .login
        var deletionFailed = false
        do { try credentials.set(nil, for: sessionKey) }
        catch { deletionFailed = true }
        do {
            let context = try await switchToGuest()
            guard context == contextVersion else { return }
            banner = deletionFailed
                ? L10n.text("登录已失效，已锁定所有模型。设备暂时无法清理旧凭据，请解锁后重新登录。")
                : L10n.text("登录信息已失效或变更，请重新登录；原账号的记录仍保存在本机。")
            sheet = .login
        } catch {
            sessionVerified = false
            sheet = .login
            banner = message(for: error)
        }
    }

    private func loadLocalContext() async throws {
        guard canUseAccount else {
            customModels = []
            selectedModelID = nil
            draftEffort = nil
            summaries = []
            historyQuery = ""
            hasMoreHistory = false
            isLoadingHistory = false
            return
        }
        customModels = try preferences.models(owner: owner)
        selectedModelID = preferences.selectedModel(owner: owner)
        if selectedModelID == nil { selectedModelID = customModels.first?.id }
        draftEffort = models.first(where: { $0.id == selectedModelID }).flatMap(defaultEffort)
        historyQuery = ""
        summaries = []
        isLoadingHistory = false
        await loadHistory(reset: true)
    }

    private func applyCatalog(_ catalog: OfficialCatalog) {
        needsVerification = false
        officialModels = catalog.models.filter { OfficialChatPolicy.modelIDs.contains($0.id) && $0.enabled && $0.modes.contains("chat") }.map { entry in
            let option = entry.option
            return ChatModel(id: option.id, name: option.name, model: option.model, source: option.source, baseURL: option.baseURL,
                             efforts: option.model == OfficialChatPolicy.doubaoID ? ["low", "medium", "high"].filter(option.efforts.contains) : option.efforts, allowed: option.model == OfficialChatPolicy.modelID || option.allowed, providerID: option.providerID, inputTypes: option.inputTypes)
        }
        if selectedModelID == nil, conversation == nil, let first = officialModels.first(where: \.allowed) {
            selectedModelID = first.id
            draftEffort = defaultEffort(for: first)
            preferences.selectModel(first.id, owner: owner)
        }
    }

    private func defaultEffort(for model: ChatModel) -> String? {
        model.efforts.contains("high") ? "high" : model.efforts.first
    }

    private func startGeneration(model: ChatModel, assistantID: UUID) {
        let id = UUID()
        let context = contextVersion
        generationID = id
        generatingMessageID = assistantID
        generationTask = Task { await runGeneration(id: id, context: context, model: model, assistantID: assistantID) }
    }

    private func runGeneration(id: UUID, context: Int, model: ChatModel, assistantID: UUID) async {
        defer {
            if generationID == id {
                generationID = nil; generatingMessageID = nil; generationTask = nil; isStopping = false
                if !Task.isCancelled, context == contextVersion, let current = conversation {
                    let event = ChatReplyCompletion(id: id, conversationID: current.id,
                        messageID: assistantID, identityGeneration: context,
                        latestUserMessageID: current.messages.last(where: { $0.role == .user })?.id)
                    if event.message(in: current, identity: context) != nil { replyCompletion = event }
                }
            }
        }
        guard let initial = conversation, let store else { return }
        let inputMessages = Array(initial.messages.prefix(while: { $0.id != assistantID }))
        let providerTurnID = initial.messages.first(where: { $0.id == assistantID })?.replyVersionID.uuidString ?? assistantID.uuidString
        var pendingText = ""
        var pendingReasoning = ""
        var lastRender = Date.distantPast
        var lastSave = Date()
        var completed = false
        var loginExpired = false
        var imageCall: ChatToolCall?
        var providerContext: [JSONValue] = []
        let imageFocus = (initial.inputMode ?? initial.workspace) == .images
        do {
            try await store.save(initial)
            try Task.checkCancellation()
            guard context == contextVersion, canUseAccount else { throw CancellationError() }
            let allMedia = inputMessages.flatMap { $0.attachments ?? [] }
            try MediaInputPolicy.validate(allMedia, capabilities: imageFocus ? selectedImageModel.option.media : model.media, limitCount: false)
            var messages: [WireMessage] = []
            for message in inputMessages where !message.text.isEmpty || message.attachments?.isEmpty == false || message.imageID != nil {
                var wire = WireMessage(role: message.role, content: message.imageID != nil && message.text.isEmpty ? "[An image was generated by Seedream.]" : message.text)
                wire.writingFocus = initial.workspace == .writing
                if model.supportsDeepSeekFeatures {
                    wire.latestReminder = message.latestReminder ?? (message.role == .user ? DeepSeekMetadata.reminder(date: message.createdAt) : nil)
                    wire.serverToolCalls = message.serverToolCalls
                    wire.reasoning = message.reasoning.isEmpty ? nil : message.reasoning
                }
                for attachment in message.attachments ?? [] {
                    if imageFocus && attachment.kind == .image && !model.media.images { continue }
                    else { wire.attachments.append(try await uploads.wire(attachment, owner: initial.owner)) }
                }
                messages.append(try wire.expandingTextDocuments())
            }
            if let index = messages.lastIndex(where: { $0.role == .user }) {
                messages[index].allowsImageTool = true
                messages[index].imageFocus = imageFocus
                if !model.media.images && inputMessages.contains(where: { $0.imageID != nil || $0.attachments?.contains(where: { $0.kind == .image }) == true }) {
                    messages[index].content += "\n[An image is available as a reference for generate_image.]"
                }
            }
            if model.media.images, let image = inputMessages.last(where: { $0.imageID != nil })?.imageID,
               let index = messages.lastIndex(where: { $0.role == .user }), messages[index].attachments.isEmpty {
                let bytes = try await images.data(id: image, owner: initial.owner)
                messages[index].attachments.append(WireAttachment(kind: .image, mimeType: "image/jpeg", name: "generated-image.jpg", data: bytes))
            }
            try Task.checkCancellation()
            guard context == contextVersion, canUseAccount, generationID == id else { throw CancellationError() }
            if initial.webSearchEnabled == true, (!model.supportsDeepSeekFeatures || initial.thinkingEnabled == false), !model.supportsDoubaoSearch,
               let index = messages.lastIndex(where: { $0.role == .user }),
               !messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let key = try await officialDeepSeekCredential()
                let query = inputMessages.last(where: { $0.role == .user })?.text ?? ""
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateMessage(assistantID) { $0.recordSearch(SearchProgress(phase: .searching, query: query)) }
                    let results = try await DeepSeekSearchService(client: client).search(query, apiKey: key)
                    updateMessage(assistantID) { $0.recordSearch(SearchProgress(phase: .complete, sourceCount: results.citations.count)) }
                    try Task.checkCancellation()
                    guard context == contextVersion, conversation?.id == initial.id, generationID == id else { throw CancellationError() }
                    messages[index] = results.enrich(messages[index])
                    updateMessage(assistantID) { $0.recordSources(results.citations) }
                }
            }
            let events: AsyncThrowingStream<ChatEvent, Error>
            if model.source == .chatGPT {
                events = try await chatGPT.stream(owner: initial.owner, modelID: model.model, messages: messages, effort: initial.reasoningEffort)
            } else if model.source == .appleLocal || model.source == .appleCloud {
                events = await apple.stream(messages: messages, cloud: model.source == .appleCloud)
            } else {
                let credential: String?
                if model.source == .official {
                    if model.model == OfficialChatPolicy.modelID { credential = try await officialDeepSeekCredential() }
                    else { credential = authSession?.token }
                }
                else { credential = try credentials.string(for: modelKey(model.id)) }
                guard context == contextVersion, canUseAccount, generationID == id else { throw CancellationError() }
                if model.media.documentParsing, let credential {
                    for messageIndex in messages.indices {
                        for attachmentIndex in messages[messageIndex].attachments.indices {
                            let document = messages[messageIndex].attachments[attachmentIndex]
                            guard document.kind == .file, !document.isTextDocument, let localID = document.localID else { continue }
                            try Task.checkCancellation()
                            let reference: DeepSeekFileReference
                            if let cached = await uploads.documentReference(for: localID, owner: initial.owner, credentialScope: credential) {
                                reference = cached
                            } else {
                                reference = try await DeepSeekDocumentService(client: client).upload(document, apiKey: credential)
                                try await uploads.saveDocumentReference(reference, for: localID, owner: initial.owner, credentialScope: credential)
                            }
                            guard context == contextVersion, canUseAccount, generationID == id else { throw CancellationError() }
                            messages[messageIndex].attachments[attachmentIndex].deepSeekFileID = reference.id
                        }
                    }
                }
                let service = ChatService(client: client)
                let options = model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: initial.thinkingEnabled ?? true, search: initial.webSearchEnabled ?? false,
                    generateTitle: initial.messages.filter { $0.role == .user }.count == 1 && initial.userRenamed != true && initial.titleGenerated != true) : nil
                events = service.stream(model: model, credential: credential, messages: messages, effort: model.supportsThinkingToggle && initial.thinkingEnabled == false ? nil : initial.reasoningEffort,
                    messageID: providerTurnID,
                    deepSeek: options, officialBaseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true),
                    thinking: model.supportsThinkingToggle ? initial.thinkingEnabled ?? true : nil,
                    nativeSearch: model.supportsDoubaoSearch && initial.webSearchEnabled == true)
            }
            for try await event in events {
                try Task.checkCancellation()
                guard context == contextVersion, generationID == id, conversation?.id == initial.id else { throw CancellationError() }
                switch event {
                case .toolCall(let call):
                    guard imageCall == nil else { throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。")) }
                    _ = try ImageGenerationTool.arguments(for: call)
                    imageCall = call
                case .providerContext(let contextItems):
                    guard contextItems.count <= 64, (try JSONEncoder().encode(contextItems)).count <= 2 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("联网工具返回内容过多。")) }
                    providerContext = contextItems.filter { if case .object(let value) = $0 { return value["type"] == .string("reasoning") }; return false }
                case .text(let value):
                    pendingText += value
                    if conversation?.messages.last?.activityTrace != nil && conversation?.messages.last?.text.isEmpty == true {
                        flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    }
                    if conversation?.messages.last?.reasoningComplete != true { updateMessage(assistantID) { $0.reasoningComplete = true } }
                case .reasoning(let value):
                    pendingReasoning += value
                    if conversation?.messages.last?.reasoningComplete != false { updateMessage(assistantID) { $0.reasoningComplete = false } }
                case .reasoningComplete:
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { $0.reasoningComplete = true; $0.activityTrace?.closeReasoning() }
                case .searchProgress(let progress):
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { $0.recordSearch(progress) }
                case .title(let title):
                    if var current = conversation, current.userRenamed != true, initial.messages.filter({ $0.role == .user }).count == 1 {
                        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !title.isEmpty, title.count <= 80 { current.title = title; current.titleGenerated = true; touch(&current); conversation = current }
                    }
                case .sources(let citations, let tools): updateMessage(assistantID) { $0.recordSources(citations); $0.serverToolCalls = tools }
                case .refused:
                    pendingText = ""; pendingReasoning = ""
                    updateMessage(assistantID) { $0.text = DeepSeekMetadata.refusal; $0.reasoning = ""; $0.activityTrace = nil; $0.searchProgress = nil; $0.citations = nil; $0.serverToolCalls = nil; $0.finishReason = "content_filter" }
                case .finished(let reason):
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { if imageCall == nil { $0.status = .complete }; $0.finishReason = reason; $0.reasoningComplete = true; $0.activityTrace?.finish()
                        if $0.searchProgress?.isActive == true { $0.searchProgress?.phase = .complete }
                    }
                    completed = true
                }
                if Date().timeIntervalSince(lastRender) >= 0.05 {
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    lastRender = Date()
                }
                if Date().timeIntervalSince(lastSave) >= 0.7, let current = conversation {
                    try await store.save(current)
                    lastSave = Date()
                }
            }
            if !completed { throw ChatError.interrupted }
            if let call = imageCall {
                try Task.checkCancellation()
                guard context == contextVersion, generationID == id, conversation?.id == initial.id else { throw CancellationError() }
                let arguments = try ImageGenerationTool.arguments(for: call)
                let before = conversation?.messages.first(where: { $0.id == assistantID })
                let imageModel = selectedImageModel
                updateMessage(assistantID) {
                    $0.imageGeneration = true; $0.activityTrace?.finish()
                    if $0.text.isEmpty { $0.text = L10n.text("正在根据你的描述创作图片。") }
                }
                if var current = conversation { current.imageModelID = imageModel.id; conversation = current }
                let outcome = await runImageGeneration(initial: initial, model: imageModel.option, assistantID: assistantID, generation: id, context: context, arguments: arguments)
                guard outcome != "cancelled", !Task.isCancelled, context == contextVersion, generationID == id else { return }
                // The native Apple session already returned a queued tool receipt.
                // API providers receive the actual result with the original call ID.
                if model.source != .appleLocal && model.source != .appleCloud {
                    var assistant = WireMessage(role: .assistant, content: before?.text ?? "")
                    if let reasoning = before?.reasoning, !reasoning.isEmpty { assistant.reasoning = reasoning }
                    if model.supportsDeepSeekFeatures { assistant.serverToolCalls = before?.serverToolCalls }
                    assistant.toolCalls = [call]; assistant.providerContext = providerContext.isEmpty ? nil : providerContext
                    let payload = JSONValue.object(["status": .string(outcome), "image_displayed": .bool(outcome == "success")])
                    var result = WireMessage(role: .tool, content: String(data: try JSONEncoder().encode(payload), encoding: .utf8)!)
                    result.toolCallID = call.id
                    await deliverImageToolResult(model: model, messages: messages + [assistant, result], assistantID: assistantID,
                        baseText: before?.text ?? "", providerTurnID: providerTurnID, generation: id, context: context, webSearch: initial.webSearchEnabled == true)
                }
            }
        } catch {
            guard context == contextVersion, generationID == id, conversation?.id == initial.id else { return }
            flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
            let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
            updateMessage(assistantID) { message in
                message.status = cancelled ? .stopped : .failed
                message.activityTrace?.finish()
                message.error = cancelled ? nil : self.message(for: error)
            }
            if let error = error as? ChatError {
                if error == .storage { storageError = error.localizedDescription }
                if error.invalidatesDeepSeekCredential { deepSeekKey = nil }
                loginExpired = error.requiresLogin && model.source == .official
            }
        }
        if let current = conversation, context == contextVersion, current.id == initial.id {
            do { try await store.save(current) }
            catch { storageError = message(for: error) }
            await loadHistory(reset: true)
            if completed { scheduleAppleTitle(for: current) }
        }
        if loginExpired {
            generationID = nil
            generatingMessageID = nil
            generationTask = nil
            isStopping = false
            await expireSession(expectedContext: context)
        }
    }

    private func flush(assistantID: UUID, text: inout String, reasoning: inout String) {
        guard !text.isEmpty || !reasoning.isEmpty else { return }
        let content = text
        let thought = reasoning
        updateMessage(assistantID) { message in
            if !thought.isEmpty {
                if message.activityTrace == nil { message.activityTrace = ReplyActivityTrace() }
                message.activityTrace?.appendReasoning(thought)
                message.reasoning += thought
            }
            if !content.isEmpty { message.activityTrace?.finish(); message.text += content }
        }
        text = ""
        reasoning = ""
    }

    private func updateMessage(_ id: UUID, change: (inout ChatMessage) -> Void) {
        guard var current = conversation, let index = current.messages.firstIndex(where: { $0.id == id }) else { return }
        change(&current.messages[index])
        current.messages[index].synchronizeReplyVersion()
        touch(&current)
        conversation = current
    }

    private func rememberConversation(_ value: Conversation) {
        guard value.owner == owner else { return }
        cachedConversations[value.id] = value
        conversationCacheOrder.removeAll { $0 == value.id }; conversationCacheOrder.append(value.id)
        while conversationCacheOrder.count > 12 { cachedConversations.removeValue(forKey: conversationCacheOrder.removeFirst()) }
    }

    private func prefetchConversations(_ rows: [ConversationSummary], context: Int) {
        guard let store else { return }
        historyPrefetch?.cancel()
        let requestedOwner = owner
        historyPrefetch = Task { @MainActor in
            for row in rows {
                guard !Task.isCancelled, context == contextVersion else { return }
                if cachedConversations[row.id]?.revision == row.revision { continue }
                guard let value = try? await store.load(id: row.id, owner: requestedOwner) else { continue }
                guard !Task.isCancelled, context == contextVersion, value.revision == row.revision else { return }
                if conversation?.id == value.id { continue }
                rememberConversation(value)
            }
        }
    }

    private func touch(_ conversation: inout Conversation) {
        conversation.revision += 1
        conversation.updatedAt = Date()
    }

    private func save(_ value: Conversation) async {
        guard let store else { return }
        do { try await store.save(value); await loadHistory(reset: true) }
        catch { storageError = message(for: error) }
    }

    private func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    var mediaValidationError: String? {
        guard let model = selectedModel else { return draftAttachments.isEmpty ? nil : L10n.text("请先选择支持附件的模型。") }
        do {
            try MediaInputPolicy.validate(draftAttachments, capabilities: model.media)
            if !isImageWorkspace {
                try MediaInputPolicy.validate((conversation?.messages.flatMap { $0.attachments ?? [] } ?? []) + draftAttachments,
                                              capabilities: model.media, limitCount: false)
            }
            return nil
        } catch { return error.localizedDescription }
    }

    func draftInputContext() -> DraftInputContext {
        DraftInputContext(owner: owner, identity: contextVersion, draftEpoch: draftEpoch, modelID: selectedModel?.id)
    }

    private func isCurrentInput(_ context: DraftInputContext) -> Bool {
        canUseAccount && context.owner == owner && context.identity == contextVersion && context.draftEpoch == draftEpoch && context.modelID == selectedModel?.id
    }

    func importAttachment(from url: URL, context: DraftInputContext) async {
        guard !Task.isCancelled, isCurrentInput(context), !isGenerating, !isVoiceBusy, !isAppleBusy, let model = selectedModel, model.media.canUpload else { return }
        let request = UUID()
        importRequests.insert(request)
        isImportingAttachments = true
        defer { importRequests.remove(request); isImportingAttachments = !importRequests.isEmpty }
        do {
            let item = try await uploads.importFile(url, owner: context.owner, capabilities: model.media)
            guard !Task.isCancelled, isCurrentInput(context), importRequests.contains(request) else {
                await uploads.remove([item.id], owner: context.owner)
                return
            }
            do { try MediaInputPolicy.validate(draftAttachments + [item], capabilities: model.media) }
            catch { await uploads.remove([item.id], owner: context.owner); throw error }
            draftAttachments.append(item)
        } catch { if isCurrentInput(context), !isCancellation(error) { banner = message(for: error) } }
    }

    func removeDraftAttachment(_ id: UUID) {
        guard !isGenerating, draftAttachments.contains(where: { $0.id == id }) else { return }
        let requestedOwner = owner
        draftAttachments.removeAll { $0.id == id }
        Task { await uploads.remove([id], owner: requestedOwner) }
    }

    func attachmentData(_ attachment: ChatAttachment) async throws -> Data {
        try requireAuthenticated()
        let context = contextVersion
        let data = try await uploads.bytes(attachment, owner: owner)
        guard canUseAccount, context == contextVersion else { throw CancellationError() }
        return data
    }

    func speechAudio(for message: ChatMessage) async throws -> Data {
        try requireAuthenticated()
        guard !isGenerating, !isVoiceBusy, message.role == .assistant, message.status == .complete,
              message.finishReason != "content_filter", let current = conversation,
              current.messages.contains(where: { $0.id == message.id && $0.text == message.text }) else { throw CancellationError() }
        let context = contextVersion
        let voice = readoutVoice
        do {
            let key = try await officialDeepSeekCredential()
            guard context == contextVersion, canUseAccount, conversation?.id == current.id else { throw CancellationError() }
            let audio = try await SpeechSynthesisService(client: client).synthesize(message.text, apiKey: key, voice: voice)
            guard context == contextVersion, canUseAccount, conversation?.id == current.id else { throw CancellationError() }
            return audio
        } catch {
            if (error as? ChatError)?.invalidatesDeepSeekCredential == true { deepSeekKey = nil }
            if (error as? ChatError)?.requiresLogin == true { await expireSession(expectedContext: context) }
            throw error
        }
    }

    func streamSpeechAudio(for message: ChatMessage, voice requestedVoice: SpeechVoice? = nil,
                           receive: @escaping @MainActor @Sendable (Data) async throws -> Void) async throws {
        try requireAuthenticated()
        guard !isGenerating, !isVoiceBusy, message.role == .assistant, message.status == .complete,
              message.finishReason != "content_filter", let current = conversation,
              current.messages.contains(where: { $0.id == message.id && $0.text == message.text && $0.replyVersionID == message.replyVersionID }) else { throw CancellationError() }
        let identity = contextVersion
        let voice = requestedVoice ?? readoutVoice
        do {
            let key = try await officialDeepSeekCredential()
            guard identity == contextVersion, canUseAccount, conversation?.id == current.id else { throw CancellationError() }
            try await SpeechSynthesisService(client: client).streamPCM(message.text, apiKey: key, voice: voice) { [weak self] data in
                guard let self, identity == self.contextVersion, self.canUseAccount, !self.isVoiceBusy, !self.isGenerating,
                      self.readoutVoice == voice,
                      self.conversation?.id == current.id,
                      self.conversation?.messages.contains(where: { $0.id == message.id && $0.text == message.text && $0.replyVersionID == message.replyVersionID }) == true else { throw CancellationError() }
                try await receive(data)
            }
        } catch {
            if (error as? ChatError)?.invalidatesDeepSeekCredential == true { deepSeekKey = nil }
            if (error as? ChatError)?.requiresLogin == true { await expireSession(expectedContext: identity) }
            throw error
        }
    }

    private func resetDraftInputs() {
        cancelVoiceInput()
        let requestedOwner = owner
        let discarded = draftAttachments.map(\.id)
        draftAttachments = []
        draftEpoch = UUID()
        importRequests = []
        isImportingAttachments = false
        if !discarded.isEmpty { Task { await uploads.remove(discarded, owner: requestedOwner) } }
    }

    func beginMediaPreparation(context: DraftInputContext) -> UUID? {
        guard isCurrentInput(context), !isGenerating, !isVoiceBusy, !isAppleBusy else { return nil }
        let id = UUID()
        importRequests.insert(id)
        isImportingAttachments = true
        return id
    }

    func endMediaPreparation(_ id: UUID) {
        importRequests.remove(id)
        isImportingAttachments = !importRequests.isEmpty
    }

    var canBeginVoiceInput: Bool {
        canUseAccount && !isGenerating && !isVoiceBusy && !isImportingAttachments && !isAppleBusy
    }

    func beginVoiceInput() -> VoiceInputContext? {
        guard canBeginVoiceInput else { return nil }
        let context = VoiceInputContext(id: UUID(), draft: draft, input: draftInputContext())
        voiceRequestID = context.id
        isVoiceBusy = true
        if deepSeekKey == nil && voiceCredentialWarmup == nil {
            // Fetch credentials while the user speaks. No audio leaves the device until release.
            let identity = contextVersion
            voiceCredentialWarmup = Task { @MainActor [weak self] in
                guard let self else { return }
                _ = try? await self.officialDeepSeekCredential()
                if identity == self.contextVersion { self.voiceCredentialWarmup = nil }
            }
        }
        return context
    }

    func cancelVoiceInput() {
        guard voiceTask != nil || voiceRequestID != nil || isVoiceBusy else { return }
        voiceTask?.cancel()
        voiceTask = nil
        voiceRequestID = nil
        isVoiceBusy = false
    }

    func submitVoiceInput(wav: URL, context: VoiceInputContext, sendWhenReady: Bool = false) {
        guard voiceRequestID == context.id, isCurrentVoice(context), draft == context.draft, authSession != nil else {
            try? FileManager.default.removeItem(at: wav)
            return
        }
        voiceTask = Task(priority: .userInitiated) { @MainActor in
            defer {
                try? FileManager.default.removeItem(at: wav)
                if voiceRequestID == context.id { voiceTask = nil; voiceRequestID = nil; isVoiceBusy = false }
            }
            do {
                let service = VoiceTranscriptionService(client: client)
                let key = try await officialDeepSeekCredential()
                guard voiceRequestID == context.id, isCurrentVoice(context), draft == context.draft else { throw CancellationError() }
                let text = try await service.transcribe(wav: wav, apiKey: key)
                try Task.checkCancellation()
                guard voiceRequestID == context.id, isCurrentVoice(context), draft == context.draft else { return }
                if text.isEmpty { banner = L10n.text("未识别到语音，请靠近麦克风后重试。") }
                else {
                    draft = context.draft.isEmpty ? text : context.draft + " " + text
                    voiceRequestID = nil
                    isVoiceBusy = false
                    voiceTask = nil
                    if sendWhenReady {
                        if isCurrentInput(context.input), canSend { sendDraft() }
                        else { banner = L10n.text("语音已转写，请确认当前模型与内容后发送。") }
                    }
                }
            } catch {
                guard voiceRequestID == context.id, isCurrentVoice(context), !isCancellation(error) else { return }
                if (error as? ChatError)?.invalidatesDeepSeekCredential == true { deepSeekKey = nil }
                banner = message(for: error)
                if (error as? ChatError)?.requiresLogin == true { await expireSession(expectedContext: context.input.identity) }
            }
        }
    }

    private func isCurrentVoice(_ context: VoiceInputContext) -> Bool {
        canUseAccount && context.input.owner == owner && context.input.identity == contextVersion && context.input.draftEpoch == draftEpoch
    }

    private func officialDeepSeekCredential() async throws -> String {
        try requireAuthenticated()
        if let deepSeekKey { return deepSeekKey }
        let identity = contextVersion
        guard let session = authSession else { throw ChatError.credentials }
        let task: Task<String, Error>
        if let pending = deepSeekKeyTask { task = pending }
        else {
            let base = try HTTPClient.httpsURL(serviceURL, originOnly: true)
            task = Task { try await DeepSeekDirectAccess.load(client: client, baseURL: base, sessionToken: session.token) }
            deepSeekKeyTask = task
        }
        do {
            let key = try await task.value
            try Task.checkCancellation()
            guard identity == contextVersion, canUseAccount else { throw CancellationError() }
            deepSeekKey = key
            deepSeekKeyTask = nil
            return key
        } catch {
            if identity == contextVersion { deepSeekKeyTask = nil }
            throw error
        }
    }

    func refreshAppleIntelligence() async {
        let next = await apple.capabilities()
        guard !Task.isCancelled else { return }
        let lostLocal = appleCapabilities.localModel && !next.localModel
        let lostCloud = appleCapabilities.cloudModel && !next.cloudModel
        let restoreLexicalSearch = semanticHistory && !next.semanticSearch
        appleCapabilities = next
        if lostLocal {
            cancelAppleAssistance()
            semanticHistory = false
        }
        if restoreLexicalSearch {
            semanticHistory = false
            await loadHistory(reset: true)
        }
        if (lostLocal && conversation?.modelID == "apple-local") || (lostCloud && conversation?.modelID == "apple-cloud") {
            await stopGeneration()
        }
    }

    func performAppleAssistance(_ task: AppleAssistanceTask, text: String? = nil) {
        guard canUseAccount, appleCapabilities.localModel, !isGenerating, !isAppleBusy, !isVoiceBusy, !isImportingAttachments else { return }
        let originalDraft = draft
        let material = text ?? (task == .rewrite ? draft : conversation?.messages.filter { !$0.text.isEmpty }.map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n\n") ?? "")
        guard !material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let requestedOwner = owner
        let context = contextVersion
        let currentConversation = conversation
        let request = UUID()
        appleTaskID = request
        isAppleBusy = true
        appleTask = Task { @MainActor in
            defer { if appleTaskID == request { appleTaskID = nil; appleTask = nil; isAppleBusy = false } }
            do {
                let output = try await apple.generate(task: task, text: material)
                try Task.checkCancellation()
                guard context == contextVersion, canUseAccount, owner == requestedOwner,
                      conversation?.id == currentConversation?.id, appleTaskID == request else { return }
                if task == .title, let currentConversation, let store {
                    if let saved = try await store.renameIfUnchanged(id: currentConversation.id, owner: requestedOwner, title: currentConversation.title,
                        revision: currentConversation.revision, replacement: output), context == contextVersion {
                        if conversation?.id == saved.id, conversation?.revision == currentConversation.revision { conversation = saved }
                        await loadHistory(reset: true)
                    }
                } else {
                    appleResult = AppleAssistanceResult(owner: requestedOwner, task: task, text: output, originalDraft: task == .rewrite ? originalDraft : nil)
                    sheet = .appleResult
                }
            } catch {
                if context == contextVersion, !isCancellation(error) { banner = message(for: error) }
            }
        }
    }

    func applyAppleRewrite() {
        guard canUseAccount, appleCapabilities.localModel, let result = appleResult,
              result.owner == owner, result.task == .rewrite, result.originalDraft == draft else { return }
        draft = result.text
        appleResult = nil
        sheet = nil
    }

    func cancelAppleAssistance() {
        appleTask?.cancel()
        appleTask = nil
        appleTaskID = nil
        isAppleBusy = false
        appleResult = nil
        if sheet == .appleResult { sheet = nil }
    }

    private func scheduleAppleTitle(for current: Conversation) {
        guard canUseAccount, appleCapabilities.localModel,
              current.messages.filter({ $0.role == .user }).count == 1,
              let first = current.messages.first(where: { $0.role == .user }), current.title == String(first.text.prefix(28)),
              let store else { return }
        let context = contextVersion
        titleTasks[current.id]?.cancel()
        let request = UUID()
        titleRequests[current.id] = request
        titleTasks[current.id] = Task { @MainActor in
            defer {
                if titleRequests[current.id] == request { titleTasks[current.id] = nil; titleRequests[current.id] = nil }
            }
            do {
                let title = try await apple.generate(task: .title, text: String(first.text.prefix(1_000)))
                try Task.checkCancellation()
                guard context == contextVersion, owner == current.owner, canUseAccount else { return }
                if let saved = try await store.renameIfUnchanged(id: current.id, owner: current.owner, title: current.title,
                    revision: current.revision, replacement: title), context == contextVersion {
                    if conversation?.id == current.id, conversation?.revision == current.revision { conversation = saved }
                    await loadHistory(reset: true)
                }
            } catch { /* A failed optional title leaves the existing title intact. */ }
        }
    }

    func setInputMode(_ mode: ChatWorkspace) async {
        guard canUseAccount, conversation?.messages.isEmpty != false, mode == .chat || mode == .images else { return }
        workspace = mode
        if var current = conversation {
            current.inputMode = mode; touch(&current); conversation = current; await save(current)
        }
        if mode == .images { await refreshImageQuota() }
    }

    func openCreation(_ mode: ChatWorkspace = .writing) async {
        let identity = contextVersion
        await newConversation()
        guard identity == contextVersion, canUseAccount else { return }
        workspace = mode
        if mode == .images { draftEffort = nil; draftThinkingEnabled = false; await refreshImageQuota() }
    }

    func chooseImageModel(_ id: String) async {
        guard canUseAccount, !isGenerating, ImageGenerationModel.all.contains(where: { $0.id == id }) else { return }
        imageModelID = id; preferences.imageModelID = id
        if var current = conversation {
            current.imageModelID = id; touch(&current); conversation = current; await save(current)
        }
    }

    private func imageService() throws -> ImageGenerationService {
        try requireAuthenticated()
        guard let authSession else { throw ChatError.credentials }
        return ImageGenerationService(client: client, baseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), token: authSession.token)
    }

    func refreshImageQuota() async {
        guard canUseAccount else { return }
        let identity = contextVersion, requestedOwner = owner
        do {
            let quota = try await imageService().quota()
            guard identity == contextVersion, requestedOwner == owner, canUseAccount else { return }
            imageQuotaOwner = owner; imageQuota = quota
        } catch { await handleImageServiceFailure(error, identity: identity) }
    }

    private func handleImageServiceFailure(_ error: Error, identity: Int) async {
        guard identity == contextVersion, !isCancellation(error) else { return }
        show(error)
        if (error as? ChatError)?.requiresLogin == true { await expireSession(expectedContext: identity) }
    }

    #if DEBUG
    /// Read-only protocol probe: real model calls, no ImageGenerationService invocation.
    func diagnoseModelImageTools() async {
        guard canUseAccount, !isGenerating else { print("IMAGE_TOOL_DIAGNOSTIC not_ready"); return }
        for model in officialModels.filter({ $0.allowed }).sorted(by: { $0.supportsDeepSeekFeatures && !$1.supportsDeepSeekFeatures }) {
            let cases = model.supportsDeepSeekFeatures ? [(false, false), (true, false), (true, true)] : [(false, false), (true, false)]
            for (shouldCall, thinking) in cases {
                do {
                    print("IMAGE_TOOL_DIAGNOSTIC model=\(model.model) thinking=\(thinking) requested=\(shouldCall) started=true")
                    let turn = UUID().uuidString
                    let credential = model.supportsDeepSeekFeatures ? try await officialDeepSeekCredential() : authSession?.token
                    var user = WireMessage(role: .user, content: shouldCall ? "Please create one simple forest sunrise poster for me." : "Reply only OK. Do not create any image; this is a capability check.")
                    user.allowsImageTool = true
                    var call: ChatToolCall?, text = "", reasoning = "", context: [JSONValue] = [], serverTools: [JSONValue] = []
                    let service = ChatService(client: client)
                    let options = model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: thinking, search: true, generateTitle: false) : nil
                    for try await event in service.stream(model: model, credential: credential, messages: [user], effort: nil,
                        messageID: turn, deepSeek: options, officialBaseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), thinking: thinking, nativeSearch: model.supportsDoubaoSearch) {
                        switch event {
                        case .toolCall(let value): call = value
                        case .text(let value): text += value
                        case .reasoning(let value): reasoning += value
                        case .providerContext(let value): context = value
                        case .sources(_, let value): serverTools = value
                        default: break
                        }
                    }
                    print("IMAGE_TOOL_DIAGNOSTIC model=\(model.model) thinking=\(thinking) requested=\(shouldCall) called=\(call != nil)")
                    if let call {
                        _ = try ImageGenerationTool.arguments(for: call)
                        var assistant = WireMessage(role: .assistant, content: text)
                        assistant.toolCalls = [call]; assistant.providerContext = context.isEmpty ? nil : context
                        if !reasoning.isEmpty { assistant.reasoning = reasoning }
                        if model.supportsDeepSeekFeatures && !serverTools.isEmpty { assistant.serverToolCalls = serverTools }
                        var result = WireMessage(role: .tool, content: "{\"status\":\"not_executed\",\"reason\":\"read_only_protocol_diagnostic\"}")
                        result.toolCallID = call.id
                        var finished = false
                        for try await event in service.stream(model: model, credential: credential, messages: [user, assistant, result], effort: nil,
                            messageID: turn, deepSeek: model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: false, search: true, generateTitle: false) : nil,
                            officialBaseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), thinking: false, nativeSearch: model.supportsDoubaoSearch, allowToolCalls: false) {
                            if case .finished = event { finished = true }
                        }
                        print("IMAGE_TOOL_DIAGNOSTIC model=\(model.model) result_round=\(finished)")
                    }
                } catch {
                    let detail = error.localizedDescription
                        .replacingOccurrences(of: "(?i)(bearer\\s+\\S+|(?:sk-|ark-)[a-z0-9_-]+|[a-z0-9._%+-]+@[a-z0-9.-]+\\.[a-z]{2,})", with: "[redacted]", options: .regularExpression)
                        .replacingOccurrences(of: "\n", with: " ")
                    print("IMAGE_TOOL_DIAGNOSTIC model=\(model.model) failed=\(String(describing: type(of: error))) detail=\(detail.prefix(350))")
                }
            }
        }
        print("IMAGE_TOOL_DIAGNOSTIC complete no_image_requests=true")
    }
    #endif

    private func deliverImageToolResult(model: ChatModel, messages: [WireMessage], assistantID: UUID, baseText: String,
                                        providerTurnID: String, generation: UUID, context: Int, webSearch: Bool) async {
        var tail = ""
        do {
            let events: AsyncThrowingStream<ChatEvent, Error>
            if model.source == .chatGPT { events = try await chatGPT.stream(owner: owner, modelID: model.model, messages: messages, effort: nil, allowToolCalls: false) }
            else {
                let credential = model.source == .official ? (model.supportsDeepSeekFeatures ? try await officialDeepSeekCredential() : authSession?.token) : try credentials.string(for: modelKey(model.id))
                events = ChatService(client: client).stream(model: model, credential: credential, messages: messages, effort: nil,
                    messageID: providerTurnID, deepSeek: model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: false, search: webSearch, generateTitle: false) : nil,
                    officialBaseURL: try HTTPClient.httpsURL(serviceURL, originOnly: true), thinking: false,
                    nativeSearch: webSearch && model.supportsDoubaoSearch, allowToolCalls: false)
            }
            for try await event in events {
                try Task.checkCancellation()
                guard context == contextVersion, generationID == generation else { return }
                switch event {
                case .text(let value):
                    tail += value
                    updateMessage(assistantID) { $0.text = baseText.isEmpty ? tail : baseText + "\n\n" + tail }
                case .refused:
                    tail = ""; updateMessage(assistantID) { $0.text = baseText }
                case .toolCall: throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。"))
                default: break
                }
            }
        } catch {
            // A final acknowledgement failure must not erase a completed image.
            return
        }
    }

    private func runImageGeneration(initial: Conversation, model: ChatModel, assistantID: UUID, generation: UUID, context: Int, arguments: ImageToolArguments) async -> String {
        defer {
            if imageRenderingGeneration == generation { imageRenderingGeneration = nil }
        }
        guard let store else { return "failed" }
        let input = Array(initial.messages.prefix(while: { $0.id != assistantID }))
        guard let question = input.last(where: { $0.role == .user }) else { return "failed" }
        let requestID = initial.messages.first(where: { $0.id == assistantID })?.replyVersionID ?? assistantID
        var imported: UUID?
        var loginExpired = false
        var outcome = "failed"
        do {
            try await store.save(initial)
            let service = try imageService()
            let quota = try await service.quota()
            guard context == contextVersion, generationID == generation else { throw CancellationError() }
            imageQuota = quota; imageQuotaOwner = owner
            guard quota.available >= (ImageGenerationModel.all.first(where: { $0.id == model.model })?.cost ?? .infinity) else {
                outcome = "quota_exceeded"
                throw ChatError.invalidResponse(L10n.text("额度不足，请明日再来"))
            }
            var references: [String] = []
            for attachment in arguments.use_reference_image ? (question.attachments ?? []).filter({ $0.kind == .image }) : [] {
                let wire = try await uploads.wire(attachment, owner: initial.owner)
                guard wire.kind == .image else { throw ChatError.invalidResponse(L10n.text("此模型不支持所选附件。")) }
                references.append("data:" + wire.mimeType + ";base64," + wire.data.base64EncodedString())
            }
            if references.isEmpty, arguments.use_reference_image {
                // Resolve the most recent visible image, even after intervening text
                // turns, and include uploads as well as generated images.
                for source in input.reversed() {
                    if let image = source.imageID {
                        references = ["data:image/jpeg;base64," + (try await images.data(id: image, owner: initial.owner)).base64EncodedString()]
                        break
                    }
                    let attached = (source.attachments ?? []).filter { $0.kind == .image }
                    if !attached.isEmpty {
                        for attachment in attached {
                            let wire = try await uploads.wire(attachment, owner: initial.owner)
                            guard wire.kind == .image else { throw ChatError.invalidResponse(L10n.text("此模型不支持所选附件。")) }
                            references.append("data:" + wire.mimeType + ";base64," + wire.data.base64EncodedString())
                        }
                        break
                    }
                }
            }
            try Task.checkCancellation()
            guard context == contextVersion, canUseAccount, generationID == generation else { throw CancellationError() }
            if arguments.use_reference_image && references.isEmpty { throw ChatError.invalidResponse(L10n.text("没有可用的参考图片，请先上传图片。")) }
            try Task.checkCancellation()
            guard context == contextVersion, conversation?.id == initial.id, generationID == generation else { throw CancellationError() }
            // Narration has fully finished. Only now enter the visual rendering stage.
            imageRenderingGeneration = generation
            var receipt = try await service.submit(id: requestID, model: model.model, prompt: arguments.prompt, images: references)
            let deadline = Date().addingTimeInterval(240)
            while receipt.status == "pending" {
                guard context == contextVersion, generationID == generation, conversation?.id == initial.id else { throw CancellationError() }
                imageQuota = receipt.quota; imageQuotaOwner = owner
                guard Date() < deadline else { throw ChatError.invalidResponse(L10n.text("生图仍在处理中，请稍后重试。")) }
                try await Task.sleep(for: .seconds(1))
                receipt = try await service.receipt(id: requestID)
            }
            imageQuota = receipt.quota; imageQuotaOwner = owner
            guard receipt.status == "complete", let url = receipt.url else { throw ChatError.invalidResponse(L10n.text("生图失败，请重试。")) }
            let data = try await service.download(url)
            try Task.checkCancellation()
            guard context == contextVersion, generationID == generation, conversation?.id == initial.id else { throw CancellationError() }
            let image = try await images.importData(data, owner: initial.owner); imported = image
            try Task.checkCancellation()
            guard context == contextVersion, generationID == generation, conversation?.id == initial.id else { throw CancellationError() }
            updateMessage(assistantID) { $0.imageID = image; $0.status = .complete; $0.finishReason = "stop"; $0.reasoningComplete = true; $0.activityTrace?.finish() }
            imported = nil; outcome = "success"
        } catch {
            if let imported { await images.remove(ids: [imported], owner: initial.owner) }
            guard context == contextVersion, generationID == generation, conversation?.id == initial.id else { return "cancelled" }
            let cancelled = isCancellation(error)
            if cancelled { outcome = "cancelled" }
            updateMessage(assistantID) { $0.status = cancelled ? .stopped : .failed; $0.activityTrace?.finish(); $0.error = cancelled ? nil : message(for: error) }
            if !cancelled { show(error) }
            loginExpired = (error as? ChatError)?.requiresLogin == true
        }
        if context == contextVersion, let current = conversation, current.id == initial.id {
            await save(current); await loadHistory(reset: true)
        }
        if loginExpired {
            generationID = nil; generatingMessageID = nil; generationTask = nil; isStopping = false
            await expireSession(expectedContext: context)
        }
        return outcome
    }

    func addGeneratedImage(from url: URL) async {
        guard canUseAccount, supportsImageGeneration, !isGenerating, !isAppleBusy, !isVoiceBusy, !isImportingAttachments, let store else { return }
        let context = contextVersion
        let requestedOwner = owner
        let conversationID = conversation?.id
        let originalDraft = draft
        let request = UUID()
        appleTaskID = request
        isAppleBusy = true
        defer { if appleTaskID == request { isAppleBusy = false; appleTaskID = nil } }
        do {
            let id = try await images.importImage(from: url, owner: requestedOwner)
            guard context == contextVersion, appleTaskID == request, canUseAccount, conversation?.id == conversationID, draft == originalDraft else {
                await images.remove(ids: [id], owner: requestedOwner)
                return
            }
            var current = conversation ?? Conversation(owner: requestedOwner, title: L10n.text("生成配图"), modelID: selectedModel?.id ?? OfficialChatPolicy.selectionID)
            current.messages.append(ChatMessage(role: .assistant, text: L10n.text("使用 Image Playground 生成的配图"), imageID: id))
            touch(&current)
            do { try await store.save(current) }
            catch { await images.remove(ids: [id], owner: requestedOwner); throw error }
            guard context == contextVersion, canUseAccount, conversation?.id == conversationID else { return }
            conversation = current
            await loadHistory(reset: true)
        } catch { if context == contextVersion, !isCancellation(error) { banner = message(for: error) } }
    }

    func generatedImageData(_ id: UUID) async throws -> Data {
        try requireAuthenticated()
        let context = contextVersion
        let data = try await images.data(id: id, owner: owner)
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        return data
    }

    // Stage an explicit reference, so editing an older gallery image never edits
    // the most recent image by accident. Sending remains a separate user action.
    func prepareImageEdit(_ reference: ChatImageReference) async throws {
        try requireAuthenticated()
        guard !isGenerating, !isImportingAttachments, !isVoiceBusy, !isAppleBusy else { throw CancellationError() }
        guard let capabilities = selectedModel?.media, capabilities.images else { throw ChatError.invalidResponse(L10n.text("请先选择支持附件的模型。")) }
        let input = draftInputContext(), conversationID = conversation?.id
        let data = try await imageData(reference)
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try data.write(to: temporary, options: .atomic)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let item = try await uploads.importFile(temporary, owner: input.owner, capabilities: MediaCapabilities(images: true))
        do {
            guard !Task.isCancelled, isCurrentInput(input), conversation?.id == conversationID, !isGenerating else { throw CancellationError() }
            try MediaInputPolicy.validate(draftAttachments + [item], capabilities: capabilities)
            draftAttachments.append(item)
            if !draft.hasPrefix(L10n.text("编辑这张图片：")) { draft = L10n.text("编辑这张图片：") + draft }
        } catch {
            await uploads.remove([item.id], owner: input.owner)
            throw error
        }
    }

    func imageData(_ reference: ChatImageReference) async throws -> Data {
        switch reference {
        case .generated(let id): return try await generatedImageData(id)
        case .attachment(let item): return try await attachmentData(item)
        }
    }

    var conversationImages: [ChatImageReference] {
        var seen = Set<String>()
        return (conversation?.messages ?? []).flatMap { message -> [ChatImageReference] in
            (message.attachments ?? []).filter { $0.kind == .image }.map(ChatImageReference.attachment)
                + (message.imageID.map { [ChatImageReference.generated($0)] } ?? [])
        }.filter { seen.insert($0.id).inserted }
    }

    func pauseAppleIntelligence() {
        cancelVoiceInput()
        if isAppleBusy { cancelAppleAssistance() }
        titleTasks.values.forEach { $0.cancel() }
        titleTasks = [:]
        titleRequests = [:]
    }

    func shortcutConversation(id: UUID, scope: String) async -> ConversationSummary? {
        guard canUseAccount, appleCapabilities.localModel, scope == ChatPreferences.scope(owner), let store else { return nil }
        let context = contextVersion
        let value = try? await store.load(id: id, owner: owner)
        guard context == contextVersion, canUseAccount else { return nil }
        return value?.summary
    }

    func shortcutSuggestions() async -> [ConversationSummary] {
        guard canUseAccount, appleCapabilities.localModel, let store else { return [] }
        let context = contextVersion
        let rows = (try? await store.list(owner: owner, limit: 30)) ?? []
        guard context == contextVersion, canUseAccount else { return [] }
        return rows
    }

    private func message(for error: Error) -> String {
        if let error = error as? AppleIntelligenceError { return error.localizedDescription }
        if let error = error as? ChatError { return error.localizedDescription }
        if let error = error as? ChatGPTAccountError { return error.localizedDescription }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost: return L10n.text("网络连接不可用，请检查网络后重试。")
            case .timedOut: return L10n.text("请求超时，请稍后重试。")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
                return L10n.text("无法验证服务的安全证书，请检查 HTTPS 地址。")
            default: return L10n.text("无法连接服务，请检查地址和网络后重试。")
            }
        }
        return L10n.text("操作未完成，请重试。")
    }
}

private struct ModelList: Decodable {
    let data: [ModelCatalogDescriptor]
}
