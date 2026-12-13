import Foundation
import Combine
import CryptoKit
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @Published var draft = "" { didSet { if draft != oldValue { draftUpdatedAt = Date() } } }
    var conversationSync: (any ConversationSyncing)?
    var syncDraftID = UUID().uuidString
    @Published var cloudSyncEnabled = false { didSet { if account != nil { preferences.setCloudSyncEnabled(cloudSyncEnabled,owner:owner) } } }
    @Published private(set) var cloudSyncing = false
    @Published private(set) var cloudSyncError: String?
    @Published private(set) var remoteDrafts: [SyncedDraft] = []
    private var draftUpdatedAt = Date()
    var generationLifecycle: any GenerationLifecycle = EmptyGenerationLifecycle()
    @Published private(set) var draftAttachments: [ChatAttachment] = []
    @Published private(set) var isImportingAttachments = false
    @Published private(set) var isVoiceBusy = false
    @Published private(set) var voiceRequestID: UUID?
    @Published var sheet: AppSheet?
    @Published var banner: String? {
        didSet {
            feedbackNotice = banner.map { AppFeedbackNotice(message: $0) }
        }
    }
    @Published var storageError: String? {
        didSet {
            if storageError != nil {
                showError { [weak self] in Task { await self?.retryStorage() } }
            }
        }
    }
    @Published private(set) var mobileEntitlements = MobileEntitlements()
    @Published private(set) var agents: [MobileAgent] = []
    @Published private(set) var activeAgent: MobileAgent?
    @Published private(set) var feedbackNotice: AppFeedbackNotice?
    @Published private(set) var errorNotice: AppErrorNotice?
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
    @Published private(set) var pinnedConversations: [ConversationSummary] = []
    @Published private(set) var sidebarDestination: SidebarMessageDestination?
    private var pendingSidebarDestination: SidebarMessageDestination?
    private var pinRefreshID = UUID()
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
    @Published private var mainlandGate: MainlandGate
    @Published private var networkCountry: String?
    @Published private var chinaServiceBase = CoveyServiceEdition.china.origin
    private var failedChinaServiceBases = Set<String>()
    @Published private(set) var aiDataDisclosure: AIDataDisclosure?
    @Published private(set) var aiDataAuthorizationRevision = UUID()
    @Published var appearance: AppAppearance {
        didSet { preferences.appearance = appearance }
    }
    @Published var speechInputProvider: SpeechInputProvider { didSet { preferences.speechInputProvider = speechInputProvider } }
    @Published var speechOutputProvider: SpeechOutputProvider { didSet { preferences.speechOutputProvider = speechOutputProvider } }
    @Published var systemVoiceID: String { didSet { preferences.systemVoiceID = systemVoiceID } }
    @Published var speechLocale: String { didSet { preferences.speechLocale = speechLocale } }
    @Published var localSpeechReady = false
    @Published var voicePartialTranscript = ""
    @Published var language: AppLanguage {
        didSet { preferences.language = language; L10n.use(language) }
    }
    @Published var autoReadReplies: Bool {
        didSet { preferences.autoReadReplies = autoReadReplies }
    }
    @Published var readoutVoice: SpeechVoice {
        didSet { preferences.readoutVoice = readoutVoice }
    }
    @Published private(set) var promotionNotice: PromotionNotice?
    private var promotionCheckedAt: (owner: String, date: Date)?
    @Published private(set) var replyCompletion: ChatReplyCompletion?
    @Published private(set) var appleAccountLink: AppleAccountLink?
    @Published private(set) var account: AccountProfile?
    /// Unread messages in the account inbox (`/account/messages`), for the Settings badge.
    @Published var unreadMessages = 0
    /// Chat-history sync with Covey for desktop (Settings → Sync).
    @Published var historySync = HistorySyncViewState()
    var historySyncRunning = false
    private var historySyncDebounce: Task<Void, Never>?
    @Published private(set) var generationID: UUID?
    @Published private(set) var generatingMessageID: UUID?

    private let preferences: ChatPreferences
    private let credentials: any CredentialStorage
    private let client: HTTPClient
    private let chatGPT: ChatGPTAccountService
    private let mobileModelAccess: MobileOfficialModelAccess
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
    private let regionalRouting: Bool
    private let aiConsent: any AIDataConsentStorage
    private var sawCloudflareNotice = false
    private enum MainlandGate: Equatable { case available, unverified, consent(RegionConsentPage) }
    private let databaseURL: URL
    private var store: ConversationStore?
    private var authSession: AuthSession?
    private var deepSeekKey: String?
    private var deepSeekKeyTask: Task<String, Error>?
    private var generationTask: Task<Void, Never>?
    private var generationConversation: Conversation?
    private var contextVersion = 0 {
        didSet {
            aiDataDisclosure = nil
            activeAgent = nil; agents = []; mobileEntitlements = MobileEntitlements()
            remoteDrafts = []; cloudSyncError = nil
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
         client: HTTPClient = HTTPClient(), databaseURL: URL = URL.applicationSupportDirectory.appending(path: "Covey/chat.sqlite3"),
         store: ConversationStore? = nil, apple: any AppleIntelligenceServing = AppleIntelligenceService(),
         images: GeneratedImageStore = GeneratedImageStore(), uploads: AttachmentStore = AttachmentStore(),
         regionalRouting: Bool = false, aiConsent: (any AIDataConsentStorage)? = nil) {
        self.preferences = preferences
        self.aiConsent = aiConsent ?? preferences
        self.credentials = credentials
        self.client = client
        self.chatGPT = ChatGPTAccountService(client: client, credentials: credentials)
        self.mobileModelAccess = MobileOfficialModelAccess(client: client, credentials: credentials)
        self.apple = apple
        self.images = images
        self.uploads = uploads
        self.regionalRouting = regionalRouting
        self.mainlandGate = regionalRouting ? .unverified : .available
        self.databaseURL = databaseURL
        self.store = store
        self.serviceURL = preferences.serviceURL
        self.appearance = preferences.appearance
        self.speechInputProvider = preferences.speechInputProvider
        self.speechOutputProvider = preferences.speechOutputProvider
        self.speechLocale = preferences.speechLocale
        self.systemVoiceID = preferences.systemVoiceID
        self.language = .system
        preferences.language = .system
        self.autoReadReplies = preferences.autoReadReplies
        self.readoutVoice = preferences.readoutVoice
        L10n.use(.system)
    }

    var activeServiceURL: String {
        let china = CoveyServiceEdition.china.origin
        let global = CoveyServiceEdition.global.origin
        let primary = CoveyServiceEdition.defaultOrigin
        guard regionalRouting, [china, global, primary].contains(serviceURL) else { return serviceURL }
        if networkCountry == "CN" { return chinaServiceBase }
        return serviceURL == china ? primary : serviceURL
    }
    var serviceEdition: CoveyServiceEdition? {
        CoveyServiceEdition.edition(for: networkCountry) ?? CoveyServiceEdition.officialEdition(for: activeServiceURL)
    }
    var owner: String { serviceURL + (account.map { "|account:\($0.id)" } ?? "|guest") }
    var identityGeneration: Int { contextVersion }
    var isSpecialEdition: Bool { regionalRouting && serviceEdition == .china }
    var regionConsentPage: RegionConsentPage? {
        if case let .consent(page) = mainlandGate { return page }
        return nil
    }
    var networkRegionUnverified: Bool { mainlandGate == .unverified }
    var isAuthenticated: Bool { mainlandGate == .available && account != nil && sessionVerified && account?.banned != true }
    var canUseAccount: Bool { isAuthenticated && !isSigningOut }
    var requiresAuthentication: Bool { !isBootstrapping && mainlandGate == .available && !isAuthenticated }
    private var canStartAuthentication: Bool { mainlandGate == .available }
    var models: [ChatModel] {
        guard canUseAccount else { return [] }
        if isSpecialEdition { return officialModels.filter { $0.model == OfficialChatPolicy.modelID } }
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
        return available.filter { !$0.isRetiredDoubao && !$0.isGPTModel }
    }
    var isGenerating: Bool { generationID != nil }
    var generatingConversationID: UUID? { generationConversation?.id }
    var isGeneratingInOpenConversation: Bool {
        guard let generatingConversationID else { return false }
        return conversation?.id == generatingConversationID
    }
    var selectedChatModel: ChatModel? {
        if isSpecialEdition { return models.first { $0.model == OfficialChatPolicy.modelID } }
        let id = conversation?.modelID ?? selectedModelID
        if let model = models.first(where: { $0.id == id }) { return model }
        if let id, RetiredDoubao.matches(id) || ChatModel.isGPTModelID(id)
            || customModels.contains(where: { $0.id == id && $0.option.isGPTModel })
            || conversation?.workspace == .images || conversation?.inputMode == .images {
            return models.first { $0.id == selectedModelID && $0.allowed } ?? models.first(where: \.allowed)
        }
        return nil
    }
    var selectedModel: ChatModel? { selectedChatModel }
    var composerModelOptions: [ChatModel] {
        models.filter { $0.allowed && ($0.model != OfficialChatPolicy.deepSeekProID || $0.source != .official) }
    }

    var composerModelSelectionID: String? {
        guard let selectedModel else { return nil }
        return selectedModel.source == .official && selectedModel.model == OfficialChatPolicy.deepSeekProID
            ? models.first { $0.source == .official && $0.model == OfficialChatPolicy.modelID }?.id
            : selectedModel.id
    }

    var composerThinkingSteps: [ComposerThinkingStep] {
        guard let selectedModel, selectedModel.allowed else { return [] }
        if selectedModel.supportsDeepSeekFeatures {
            let supportedModels = selectedModel.source == .official
                ? models.filter { $0.source == .official && $0.allowed && $0.supportsDeepSeekFeatures }
                : [selectedModel]
            return ComposerThinkingStep.deepSeek.compactMap { step in
                guard let target = supportedModels.first(where: { $0.model == step.modelID }),
                      step.effort.map(target.efforts.contains) ?? true else { return nil }
                return selectedModel.source == .official
                    ? step : ComposerThinkingStep(title: step.title, effort: step.effort, modelID: nil)
            }
        }
        return ComposerThinkingStep.reasoning.filter { step in
            step.effort.map(selectedModel.efforts.contains) ?? false
        }
    }

    var composerThinkingIndex: Int {
        let steps = composerThinkingSteps
        return steps.firstIndex { step in
            step.effort == reasoningEffort && (step.modelID == nil || step.modelID == selectedModel?.model)
        } ?? steps.firstIndex { $0.effort == "high" } ?? 0
    }

    func chooseComposerThinking(_ step: ComposerThinkingStep) async {
        guard canUseAccount, !isGenerating, let previous = selectedModel,
              composerThinkingSteps.contains(step) else { return }
        let target = step.modelID == nil ? previous : models.first {
            $0.source == .official && $0.model == step.modelID && $0.allowed
        }
        guard let target else {
            showError()
            return
        }
        if let effort = step.effort, !target.efforts.contains(effort) { return }
        selectedModelID = target.id
        preferences.selectModel(target.id, owner: owner)
        draftEffort = step.effort
        draftThinkingEnabled = step.effort != nil
        if var current = conversation {
            current.modelID = target.id
            current.reasoningEffort = step.effort
            current.thinkingEnabled = draftThinkingEnabled
            touch(&current)
            conversation = current
            await save(current)
        }
    }
    var reasoningEffort: String? {
        if selectedModel?.supportsThinkingToggle == true && !thinkingEnabled { return nil }
        if let conversation {
            if let model = selectedModel, model.id != conversation.modelID { return defaultEffort(for: model) }
            return conversation.reasoningEffort
        }
        return draftEffort ?? selectedModel.flatMap(defaultEffort)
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
        if conversation?.isDesktopTask == true {
            return canUseAccount && !isGenerating && !isVoiceBusy && storageError == nil && store != nil && historySync.joined
                && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard canUseAccount, !isBootstrapping, !isGenerating, !isAppleBusy, !isVoiceBusy, !isImportingAttachments, !isSigningOut, storageError == nil, conversation?.policyClosed != true, store != nil,
              (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draftAttachments.isEmpty),
              let model = selectedModel, model.allowed else { return false }
        guard mediaValidationError == nil else { return false }
        if model.source == .official, (!sessionVerified || account?.banned == true || needsVerification) { return false }
        return reasoningEffort == nil || model.efforts.contains(reasoningEffort!)
    }
    var canRetry: Bool {
        guard conversation?.isDesktopTask != true, canUseAccount, !isGenerating, !isAppleBusy, storageError == nil, let model = selectedModel, model.allowed,
              let message = conversation?.messages.last,
              reasoningEffort == nil || model.efforts.contains(reasoningEffort!) else { return false }
        guard mediaValidationError == nil, !isVoiceBusy, !isImportingAttachments else { return false }
        if model.source == .official, (!sessionVerified || account?.banned == true || needsVerification) { return false }
        return message.role == .assistant && (message.status == .failed || message.status == .stopped)
    }

    func authenticationService() throws -> AuthService {
        guard canStartAuthentication else { throw CancellationError() }
        return AuthService(baseURL: try CoveyServiceEdition.serviceBaseURL(activeServiceURL), client: client)
    }

    func recoverChinaLoginRoute(after error: Error) async -> Bool {
        let current = activeServiceURL
        guard regionalRouting, networkCountry == "CN", canStartAuthentication,
              CoveyServiceEdition.chinaServiceBases.contains(current), CoveyServiceEdition.canUseLoginBackup(after: error) else { return false }
        let identity = contextVersion
        let alternatives = CoveyServiceEdition.chinaServiceBases.filter { $0 != current && !failedChinaServiceBases.contains($0) }
        guard let available = await CoveyServiceEdition.reachableChinaRoute(alternatives, client: client), !Task.isCancelled,
              identity == contextVersion, canStartAuthentication, activeServiceURL == current else { return false }
        failedChinaServiceBases.insert(current)
        chinaServiceBase = available
        return true
    }

    private func gate(for country: String) -> MainlandGate {
        if country == "CN" {
            if !sawCloudflareNotice && !preferences.hidesCloudflareNotice { return .consent(.cloudflareNotice) }
            if !preferences.acceptedMainlandTransfer { return .consent(.mainlandTransfer) }
        }
        if country != "SG" && !preferences.acceptedGlobalTransfer { return .consent(.globalTransfer) }
        return .available
    }

    func continueRegionConsent(_ page: RegionConsentPage, hideCloudflareNotice: Bool = false) async {
        guard regionConsentPage == page, networkCountry != nil else { return }
        switch page {
        case .cloudflareNotice:
            sawCloudflareNotice = true
            preferences.hidesCloudflareNotice = hideCloudflareNotice
        case .mainlandTransfer: preferences.acceptedMainlandTransfer = true
        case .globalTransfer: preferences.acceptedGlobalTransfer = true
        case .declined: return
        }
        await applyStartupRegion()
    }

    func declineRegionConsent() {
        guard regionConsentPage == .mainlandTransfer || regionConsentPage == .globalTransfer else { return }
        mainlandGate = .consent(.declined)
    }

    private func applyStartupRegion() async {
        guard let country = networkCountry else { return }
        let next = gate(for: country)
        guard mainlandGate != next else { return }
        mainlandGate = next
        if next == .available && !isBootstrapping && !isAuthenticated {
            await refreshAccount()
        }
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
            if requiresAuthentication { sheet = .login }
        }
        let database = store == nil ? Task.detached { [databaseURL] in try ConversationStore(url: databaseURL) } : nil
        do {
            serviceURL = try HTTPClient.httpsURL(serviceURL, originOnly: true).absoluteString
            if regionalRouting, serviceURL == CoveyServiceEdition.defaultOrigin,
               preferences.serviceEdition == .global {
                // Keep the account and history scope used by the previous regional build.
                serviceURL = CoveyServiceEdition.global.origin
            }
            if regionalRouting {
                let location = await CoveyServiceEdition.location(client: client)
                networkCountry = location?.country
                if networkCountry == "CN", activeServiceURL == CoveyServiceEdition.china.origin {
                    if let base = location?.verifiedServiceBase { chinaServiceBase = base }
                    else if let base = await CoveyServiceEdition.reachableChinaRoute(CoveyServiceEdition.chinaServiceBases, client: client) {
                        chinaServiceBase = base
                    }
                }
                await applyStartupRegion()
            }
            if let database { store = try await database.value }
            if let value = try credentials.string(for: sessionKey) {
                let cached = try JSONDecoder().decode(AuthSession.self, from: Data(value.utf8))
                authSession = cached
                account = cached.profile
            }
            try await loadLocalContext()
        } catch {
            if store == nil { storageError = L10n.text("无法打开本机聊天记录。请检查存储空间后重试。") }
            else { show(error) }
        }
        if authSession != nil { await refreshAccount() }
    }

    func refreshAccount(reportConnectionFailure: Bool = false) async {
        guard canStartAuthentication, let saved = authSession, !isRefreshingModels else { return }
        let restoringLogin = !sessionVerified
        let context = contextVersion
        isRefreshingModels = true
        defer { if context == contextVersion { isRefreshingModels = false } }
        let service: AuthService
        do {
            let initialService = try authenticationService()
            let verified: AuthSession
            do {
                verified = try await initialService.session(token: saved.token)
                service = initialService
            } catch {
                guard context == contextVersion, !isCancellation(error),
                      await recoverChinaLoginRoute(after: error) else { throw error }
                // Fetching the saved profile is read-only and safe to retry on the alternate route.
                service = try authenticationService()
                verified = try await service.session(token: saved.token)
            }
            try Task.checkCancellation()
            guard context == contextVersion, canStartAuthentication else { return }
            guard verified.profile.id == account?.id else {
                await expireSession(expectedContext: context)
                return
            }
            authSession = verified
            account = verified.profile
            sessionVerified = true
            do { try persistSession(verified) }
            catch { show(error) }
        } catch {
            guard context == contextVersion, canStartAuthentication, !isCancellation(error) else { return }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
            } else if reportConnectionFailure {
                show(error)
            }
            // A transient failure preserves the current verification state.
            // An unverified account returns to the normal sign-in screen.
            return
        }
        if account?.banned == true {
            await stopGeneration()
            guard context == contextVersion else { return }
            officialModels = []
            presentAccountSuspension()
            return
        }
        if restoringLogin {
            do { try await loadLocalContext() }
            catch { show(error) }
            guard context == contextVersion, !Task.isCancelled else { return }
            // Legacy account status is local and determines which services can be disclosed together.
            await refreshChatGPTStatus()
            guard context == contextVersion, !Task.isCancelled else { return }
            // A saved session is ready after /auth/me and local data restore.
            // Catalog and subscription refresh must not hold the launch screen open.
            if isAuthenticated {
                isBootstrapping = false
                if sheet == .login { sheet = nil }
            }
        }
        guard context == contextVersion, canStartAuthentication else { return }
        do {
            let catalog = try await loadOfficialCatalog(service, token: saved.token)
            try Task.checkCancellation()
            guard context == contextVersion, canStartAuthentication else { return }
            applyCatalog(catalog)
        } catch {
            guard context == contextVersion, canStartAuthentication, !isCancellation(error) else { return }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
                return
            }
            officialModels = []
            show(error)
        }
        if context == contextVersion {
            if !restoringLogin { await refreshChatGPTStatus() }
            if context == contextVersion, restoringLogin, isAuthenticated, sheet == .login { sheet = nil }
        }
    }

    func appleAuthorizationChallenge(linking: Bool) async throws -> ProviderAuthChallenge {
        guard canStartAuthentication else { throw CancellationError() }
        if linking { try requireAuthenticated() }
        let identity = contextVersion
        let baseURL = try CoveyServiceEdition.serviceBaseURL(activeServiceURL)
        let challenge = try await AuthService(baseURL: baseURL, client: client).appleChallenge(linking: linking, token: linking ? authSession?.token : nil)
        guard !Task.isCancelled, identity == contextVersion, challenge.isValid else { throw CancellationError() }
        return challenge
    }

    func completeAppleAuthorization(identityToken: String, challengeID: String, linking: Bool, expectedIdentity: Int) async throws -> FederatedRegistration? {
        guard !Task.isCancelled, expectedIdentity == contextVersion, !isSigningOut else { throw CancellationError() }
        let baseURL = try CoveyServiceEdition.serviceBaseURL(activeServiceURL)
        let service = AuthService(baseURL: baseURL, client: client)
        if linking {
            try requireAuthenticated()
            guard let token = authSession?.token else { throw CancellationError() }
            let result = try await service.linkApple(identityToken: identityToken, challengeID: challengeID, token: token)
            guard !Task.isCancelled, expectedIdentity == contextVersion, canUseAccount else { throw CancellationError() }
            appleAccountLink = result
            return nil
        } else {
            let result = try await service.appleSignIn(identityToken: identityToken, challengeID: challengeID)
            return try await acceptFederatedAuthorization(result, from: baseURL, expectedIdentity: expectedIdentity)
        }
    }

    func acceptFederatedAuthorization(_ result: FederatedAuthResult, from baseURL: URL, expectedIdentity: Int) async throws -> FederatedRegistration? {
        guard !Task.isCancelled, expectedIdentity == contextVersion, canStartAuthentication, !isSigningOut,
              try CoveyServiceEdition.serviceBaseURL(activeServiceURL) == baseURL else { throw CancellationError() }
        switch result {
        case .authenticated(let session):
            try await acceptSession(session, from: baseURL)
            return nil
        case .registration(let registration):
            return registration
        }
    }

    func refreshAppleAccountLink() async {
        guard canUseAccount, let token = authSession?.token else { return }
        let identity = contextVersion
        do {
            let service = AuthService(baseURL: try CoveyServiceEdition.serviceBaseURL(activeServiceURL), client: client)
            let result = try await service.appleAccount(token: token)
            guard !Task.isCancelled, identity == contextVersion, canUseAccount else { return }
            appleAccountLink = result
        } catch { if identity == contextVersion, !isCancellation(error) { show(error) } }
    }

    private var recentPasswordAccountKey: String { "recent-password-login." + ChatPreferences.scope(serviceURL) }

    func recentPasswordAccount() -> RecentPasswordAccount? {
        guard let value = try? credentials.string(for: recentPasswordAccountKey) else { return nil }
        return try? JSONDecoder().decode(RecentPasswordAccount.self, from: Data(value.utf8))
    }

    func acceptSession(_ session: AuthSession, from baseURL: URL, rememberPasswordAccount: Bool = false) async throws {
        guard canStartAuthentication else { throw CancellationError() }
        let requestedURL = try CoveyServiceEdition.serviceBaseURL(baseURL.absoluteString)
        let service = AuthService(baseURL: requestedURL, client: client)
        let startingContext = contextVersion
        try Task.checkCancellation()
        guard try CoveyServiceEdition.serviceBaseURL(activeServiceURL) == requestedURL else { throw CancellationError() }
        await stopGeneration()
        try Task.checkCancellation()
        guard startingContext == contextVersion else { throw CancellationError() }
        let previousOwner = owner
        await chatGPT.suspend(owner: previousOwner)
        try Task.checkCancellation()
        guard startingContext == contextVersion, canStartAuthentication else { throw CancellationError() }
        try persistSession(session)
        if rememberPasswordAccount, session.profile.banned != true {
            let profile = session.profile
            let recent = RecentPasswordAccount(id: profile.id, email: profile.email, displayName: profile.displayName)
            if let data = try? JSONEncoder().encode(recent) {
                try? credentials.set(String(decoding: data, as: UTF8.self), for: recentPasswordAccountKey)
            }
        }
        historyPrefetch?.cancel(); cachedConversations.removeAll(); conversationCacheOrder.removeAll(); historyOpenRequest = UUID()
        contextVersion += 1
        let context = contextVersion
        authSession = session
        account = session.profile
        sessionVerified = true
        mainlandGate = .available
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
            presentAccountSuspension()
            sheet = .login
            return
        }
        isRefreshingModels = true
        defer { if context == contextVersion { isRefreshingModels = false } }
        do {
            let catalog = try await loadOfficialCatalog(service, token: session.token)
            try Task.checkCancellation()
            guard context == contextVersion else { throw CancellationError() }
            applyCatalog(catalog)
        } catch {
            guard context == contextVersion, !isCancellation(error) else { throw CancellationError() }
            if let error = error as? ChatError, error.requiresLogin {
                await expireSession(expectedContext: context)
                throw error
            }
            show(error)
        }
        if context == contextVersion {
            await refreshChatGPTStatus()
            if context == contextVersion, isAuthenticated {
                sheet = nil
            }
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
            show(error)
            return
        }
        if let saved, let service {
            do { try await service.logout(token: saved.token) }
            catch {
                if context == contextVersion, !isCancellation(error) { show(error) }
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
        if account?.banned == true {
            presentAccountSuspension()
        } else {
            if sessionVerified { banner = L10n.text("验证已完成，可以重新发送或重试上一条消息。") }
            else { showError() }
        }
        sheet = nil
    }

    func saveCustomModel(_ value: CustomModel, apiKey: String) throws {
        try requireAuthenticated()
        guard !isGenerating else { throw ChatError.invalidResponse(L10n.text("请先停止当前回答再修改模型。")) }
        guard !value.option.isRetiredDoubao, !value.option.isGPTModel else { throw ChatError.noModel }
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
        guard !ids.contains(where: ChatModel.isGPTModelID) else { throw ChatError.noModel }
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
        let ids = response.data.filter { !$0.id.isEmpty && $0.id.count <= 200 && !ChatModel.isGPTModelID($0.id) && seen.insert($0.id).inserted }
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

    var hasManageableChatGPTAccount: Bool {
        chatGPTStatus?.connected == true || chatGPTStatus?.needsReauth == true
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
            if context == contextVersion { show(error) }
        }
    }

    func fetchChatGPTModels() async throws -> [ChatGPTCatalogModel] {
        try requireAuthenticated()
        let context = contextVersion
        let items = try await chatGPT.catalog(owner: owner)
        try Task.checkCancellation()
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        await refreshChatGPTStatus()
        return items.filter { !ChatModel.isGPTModelID($0.id) }
    }

    func selectChatGPTModels(_ ids: [String]) async throws {
        try requireAuthenticated()
        guard !ids.contains(where: ChatModel.isGPTModelID) else { throw ChatError.noModel }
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
        if generationConversation?.modelID.hasPrefix("codex:") == true { await stopGeneration() }
        guard context == contextVersion, canUseAccount else { throw CancellationError() }
        try await chatGPT.disconnect(owner: requestedOwner)
        guard context == contextVersion else { throw CancellationError() }
        chatGPTStatus = nil
    }

    func chooseModel(_ model: ChatModel) async {
        guard canUseAccount, !isGenerating, model.allowed, !model.isGPTModel else { return }
        if isSpecialEdition && (model.source != .official || model.model != OfficialChatPolicy.modelID) { return }
        if model.source == .appleLocal && !appleCapabilities.localModel { return }
        if model.source == .appleCloud && !appleCapabilities.cloudModel { return }
        selectedModelID = model.id
        draftEffort = defaultEffort(for: model)
        draftThinkingEnabled = true
        preferences.selectModel(model.id, owner: owner)
        if var current = conversation {
            current.modelID = model.id
            current.reasoningEffort = draftEffort
            current.thinkingEnabled = true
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
        guard canUseAccount else { return }
        pendingSidebarDestination = nil
        sidebarDestination = nil
        historyOpenRequest = UUID()
        resetDraftInputs()
        cancelAppleAssistance()
        conversation = nil
        draft = ""
        draftEffort = models.first(where: { $0.id == selectedModelID }).flatMap(defaultEffort)
        draftThinkingEnabled = true
        draftWebSearchEnabled = false
        sheet = nil
    }

    func openConversation(_ id: UUID) async {
        guard canUseAccount else { return }
        pendingSidebarDestination = nil
        sidebarDestination = nil
        resetDraftInputs()
        cancelAppleAssistance()
        let request = UUID(); historyOpenRequest = request
        if let current = generationConversation, current.id == id {
            conversation = current
            draft = ""
            sheet = nil
            return
        }
        guard let store else { return }
        let context = contextVersion
        do {
            let loaded: Conversation?
            if let cached = cachedConversations[id], cached.owner == owner,
               summaries.first(where: { $0.id == id })?.revision == cached.revision { loaded = cached }
            else { loaded = try await store.load(id: id, owner: owner) }
            guard var value = loaded, canUseAccount, context == contextVersion, request == historyOpenRequest else { return }
            if let current = generationConversation, current.id == id {
                value = current
            } else if value.messages.contains(where: { $0.status == .streaming }) {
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
            guard canUseAccount, context == contextVersion, request == historyOpenRequest else { return }
            conversation = value
            draft = ""
            sheet = nil
        } catch { if context == contextVersion && request == historyOpenRequest { show(error) } }
    }

    func searchHistory(_ query: String) async {
        historyQuery = query
        await loadHistory(reset: true)
    }

    func searchSidebar(_ query: SidebarSearchQuery, after: SidebarSearchCursor? = nil) async throws -> SidebarSearchPage {
        guard canUseAccount, let store else { throw CancellationError() }
        let identity = contextVersion
        let scope = owner
        let page: SidebarSearchPage
        if query.semantic, query.category == .chats, !query.term.isEmpty, appleCapabilities.semanticSearch {
            var candidates: [ConversationSummary] = []
            while true {
                try Task.checkCancellation()
                let chunk = try await store.list(owner: scope, limit: 200, offset: candidates.count, pinnedOnly: query.pinnedOnly)
                candidates += chunk
                if chunk.count < 200 { break }
            }
            guard canUseAccount, identity == contextVersion else { throw CancellationError() }
            let matches = try await apple.semanticSearch(query: query.term, candidates: candidates)
            page = .init(hits: matches.map {
                .init(id: $0.id.uuidString + "/chat", conversationID: $0.id, messageID: nil, category: .chats,
                      title: $0.title, excerpt: SidebarSearchHit.snippet($0.preview, around: query.term), target: .conversation)
            })
        } else {
            page = try await store.sidebarSearch(owner: scope, query: query, after: after)
        }
        try Task.checkCancellation()
        guard canUseAccount, identity == contextVersion, scope == owner else { throw CancellationError() }
        return page
    }

    func openSearchResult(_ hit: SidebarSearchHit) async -> Bool {
        let identity = contextVersion
        guard canUseAccount else { return false }
        if conversation?.id != hit.conversationID { await openConversation(hit.conversationID) }
        guard !Task.isCancelled, canUseAccount, identity == contextVersion, conversation?.id == hit.conversationID else { return false }
        pendingSidebarDestination = hit.messageID.flatMap { id in
            conversation?.messages.contains(where: { $0.id == id }) == true
                ? SidebarMessageDestination(conversation: hit.conversationID, message: id) : nil
        }
        return true
    }

    func finishSidebarSearchNavigation() {
        defer { pendingSidebarDestination = nil }
        if let target = pendingSidebarDestination, canUseAccount, target.conversation == conversation?.id {
            sidebarDestination = target
        }
    }

    func consumedSidebarDestination(_ id: UUID) {
        if sidebarDestination?.id == id { sidebarDestination = nil }
    }

    func setSidebarPin(_ pinned: Bool, id: UUID) async {
        guard canUseAccount, let store else { return }
        let identity = contextVersion, scope = owner
        do {
            try await store.setPinned(pinned, id: id, owner: scope)
            if identity == contextVersion, scope == owner { try await refreshPins() }
        } catch { if identity == contextVersion { show(error) } }
    }

    private func refreshPins() async throws {
        guard canUseAccount, let store else { pinnedConversations = []; return }
        let scope = owner, identity = contextVersion, request = UUID()
        pinRefreshID = request
        let pins = try await store.list(owner: scope, limit: Int.max, pinnedOnly: true)
        if pinRefreshID == request, scope == owner, canUseAccount, identity == contextVersion { pinnedConversations = pins }
    }

    func loadHistory(reset: Bool = false) async {
        guard canUseAccount, let store else {
            summaries = []
            pinnedConversations = []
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
            if reset && query.isEmpty { try await refreshPins() }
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
            if reset && query.isEmpty { publishHistoryToSystem() }
            prefetchConversations(Array(summaries.prefix(12)), context: context)
        } catch { if context == contextVersion, query == historyQuery { show(error) } }
        if context == contextVersion, query == historyQuery, semantic == (semanticHistory && appleCapabilities.semanticSearch) { isLoadingHistory = false }
    }

    func renameConversation(_ id: UUID, title: String) async {
        guard canUseAccount else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, let store else { return }
        let context = contextVersion
        do {
            if var current = generationConversation, current.id == id {
                current.title = title
                current.userRenamed = true
                touch(&current)
                publishGenerationConversation(current)
                try await store.save(current)
            } else if var current = conversation, current.id == id {
                current.title = title
                current.userRenamed = true
                touch(&current)
                conversation = current
                try await store.save(current)
            } else {
                _ = try await store.rename(id: id, owner: owner, title: title)
            }
            if context == contextVersion { await loadHistory(reset: true) }
        } catch { if context == contextVersion { show(error) } }
    }

    func deleteConversation(_ id: UUID) async {
        guard canUseAccount else { return }
        titleTasks[id]?.cancel()
        titleTasks[id] = nil
        titleRequests[id] = nil
        if conversation?.id == id { cancelAppleAssistance(); resetDraftInputs() }
        if generatingConversationID == id { await stopGeneration() }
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
        } catch { if context == contextVersion { show(error) } }
    }

    func clearHistory() async {
        guard canUseAccount else { return }
        pauseAppleIntelligence()
        cancelAppleAssistance()
        resetDraftInputs()
        let context = contextVersion
        let requestedOwner = owner
        await stopGeneration()
        guard context == contextVersion, canUseAccount, let store else { return }
        do {
            try await store.clear(owner: requestedOwner)
            cachedConversations.removeAll(); conversationCacheOrder.removeAll()
            await images.clear(owner: requestedOwner)
            await uploads.clear(owner: requestedOwner)
            guard context == contextVersion else { return }
            conversation = nil
            draft = ""
            summaries = []
            pinnedConversations = []
            sidebarDestination = nil
            hasMoreHistory = false
            storageError = nil
            generationLifecycle.updateHistory([], owner: requestedOwner)
            banner = L10n.text("已清除此设备上当前身份的聊天记录。")
        } catch { if context == contextVersion { show(error) } }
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
        if conversation?.isDesktopTask == true { sendToDesktopTask(); return }
        sendPreparedDraft()
    }

    private var availableAIDataRecipients: [AIDataDisclosure.Recipient] {
        var recipients: [AIDataDisclosure.Recipient] = [.moderation, .deepSeek, .search, .speechInput, .speechOutput]
        let edition = regionalRouting ? serviceEdition : nil
        if edition == .china { return recipients }
        if edition == .global { recipients.append(.openAIAPI) }
        if hasManageableChatGPTAccount { recipients.append(.chatGPT) }
        recipients.append(.appleCloud)
        var customEndpoints = Set<String>()
        for model in customModels where model.option.allowed && !model.option.isRetiredDoubao && !model.option.isGPTModel {
            if customEndpoints.insert(model.baseURL).inserted { recipients.append(.custom(model.baseURL)) }
        }
        return recipients
    }

    var aiDataSharingStatus: String { aiDataSharingStatus(for: availableAIDataRecipients) }

    func aiDataSharingStatus(for recipients: [AIDataDisclosure.Recipient]) -> String {
        let count = recipients.filter { aiConsent.hasAIDataConsent($0.id, owner: owner) }.count
        if count == 0 { return L10n.text("未授权") }
        if count == recipients.count { return L10n.text("已授权") }
        return L10n.text("部分授权")
    }

    func reviewAIDataSharingInSettings() {
        guard canUseAccount, aiDataDisclosure == nil else { return }
        aiDataDisclosure = AIDataDisclosure(owner: owner, recipients: availableAIDataRecipients, presentation: .settings)
    }

    private func generationRecipients(for model: ChatModel) -> [AIDataDisclosure.Recipient] {
        var recipients: [AIDataDisclosure.Recipient] = [.moderation]
        switch model.source {
        case .official:
            recipients.append(.deepSeek)
        case .chatGPT: recipients.append(.chatGPT)
        case .appleCloud: recipients.append(.appleCloud)
        case .appleLocal: break
        case .custom:
            if let endpoint = model.baseURL { recipients.append(.custom(endpoint)) }
        }
        let prompt = draft.isEmpty ? conversation?.messages.last(where: { $0.role == .user })?.text ?? "" : draft
        if ConversationSearchIntent(prompt, privatePlugins: conversation?.officialPluginIDs?.isEmpty == false) == .requested {
            recipients.append(.search)
        }
        return recipients
    }

    @discardableResult
    private func requireAIDataConsent(_ recipients: [AIDataDisclosure.Recipient]) -> Bool {
        let missing = recipients.filter { !aiConsent.hasAIDataConsent($0.id, owner: owner) }
        guard !missing.isEmpty else { return true }
        if aiDataDisclosure == nil { aiDataDisclosure = AIDataDisclosure(owner: owner, recipients: missing) }
        return false
    }

    func dismissAIDataDisclosure(_ id: UUID) {
        guard aiDataDisclosure?.id == id else { return }
        aiDataDisclosure = nil
    }

    func resolveAIDataDisclosure(_ id: UUID, allowed: Bool) {
        guard let disclosure = aiDataDisclosure, disclosure.id == id else { return }
        dismissAIDataDisclosure(id)
        guard disclosure.owner == owner, canUseAccount else { return }
        if allowed {
            let granted = aiConsent.aiDataConsents(owner: owner).union(disclosure.recipients.map(\.id))
            aiConsent.setAIDataConsents(granted, owner: owner)
        } else if disclosure.presentation == .settings {
            revokeAIDataConsent()
        }
    }

    private func revokeAIDataConsent() {
        guard canUseAccount else { return }
        aiConsent.setAIDataConsents([], owner: owner)
        aiDataAuthorizationRevision = UUID()
        cancelVoiceInput()
        guard let id = generationID else { return }
        let identity = contextVersion
        Task {
            guard identity == contextVersion, generationID == id else { return }
            await stopGeneration()
        }
    }

    private func sendPreparedDraft() {
        guard canSend, let model = selectedChatModel, model.allowed else { return }
        guard requireAIDataConsent(generationRecipients(for: model)) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = draftAttachments
        var current = conversation ?? Conversation(owner: owner, title: text.isEmpty ? (attached.first?.name ?? L10n.text("附件对话")) : String(text.prefix(28)), modelID: selectedChatModel?.id ?? selectedModelID ?? OfficialChatPolicy.selectionID, reasoningEffort: draftEffort)
        if current.modelID != model.id { current.modelID = model.id; current.reasoningEffort = reasoningEffort }
        if conversation == nil {
            current.agentID = activeAgent?.id; current.agentName = activeAgent?.name; current.agentPrompt = activeAgent?.prompt
            current.thinkingEnabled = draftThinkingEnabled; current.webSearchEnabled = draftWebSearchEnabled
        }
        current.messages.append(ChatMessage(role: .user, text: text, attachments: attached.isEmpty ? nil : attached,
                                           latestReminder: model.supportsDeepSeekFeatures ? DeepSeekMetadata.reminder() : nil))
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

    /// A finished message can be removed from this device's copy of the conversation (and from the
    /// copies it syncs to). It deletes the visible record only; nothing is sent to a server.
    func canDeleteMessage(_ id: UUID) -> Bool {
        guard !isGenerating, !isVoiceBusy, storageError == nil, store != nil,
              let message = conversation?.messages.first(where: { $0.id == id }) else { return false }
        return message.status != .streaming
    }

    /// Removes one message right away so the caller can animate it, then saves in the background.
    @discardableResult
    func deleteMessage(_ id: UUID) -> Bool {
        guard canDeleteMessage(id), var updated = conversation,
              let position = updated.messages.firstIndex(where: { $0.id == id }) else { return false }
        updated.messages.remove(at: position)
        touch(&updated)
        conversation = updated
        Task { await save(updated) }
        return true
    }

    func canEditUserMessage(_ id: UUID) -> Bool {
        guard conversation?.isDesktopTask != true, canUseAccount, !isGenerating, !isVoiceBusy, !isAppleBusy, !isImportingAttachments, storageError == nil,
              let model = selectedModel, model.allowed,
              reasoningEffort == nil || model.efforts.contains(reasoningEffort!),
              conversation?.messages.contains(where: { $0.id == id && $0.role == .user }) == true else { return false }
        return model.source != .official || !needsVerification
    }

    func editUserMessage(_ id: UUID, text: String) async throws {
        guard canEditUserMessage(id), let original = conversation, let store, let activeModel = selectedChatModel,
              let position = original.messages.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || original.messages[position].attachments?.isEmpty == false else { throw CancellationError() }
        guard requireAIDataConsent(generationRecipients(for: activeModel)) else { throw CancellationError() }
        let model = activeModel
        let identity = contextVersion
        var copiedUploads: [UUID] = [], copiedImages: [UUID] = []
        var branch = original
        branch.id = UUID(); branch.createdAt = Date(); branch.updatedAt = Date(); branch.revision = 0
        branch.officialPluginIDs = nil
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
        guard conversation?.isDesktopTask != true, canUseAccount, !isGenerating, !isVoiceBusy, !isAppleBusy, !isImportingAttachments,
              storageError == nil, let selected = selectedModel, selected.allowed,
              reasoningEffort == nil || selected.efforts.contains(reasoningEffort!),
              let current = conversation, let index = current.messages.firstIndex(where: { $0.id == id }),
              current.messages[index].role == .assistant, current.messages[index].status != .streaming,
              current.messages.prefix(index).contains(where: { $0.role == .user }) else { return false }
        return selected.source != .official || !needsVerification
    }

    func regenerateReply(_ id: UUID) {
        guard canRegenerateReply(id), let model = selectedChatModel, var current = conversation,
              let index = current.messages.firstIndex(where: { $0.id == id }) else { return }
        guard requireAIDataConsent(generationRecipients(for: model)) else { return }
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
                baseURL: CoveyServiceEdition.serviceBaseURL(activeServiceURL), token: session.token)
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

    func show(_ error: Error, retry: (@MainActor () -> Void)? = nil) {
        guard !isCancellation(error) else { return }
        if Self.isAccountBanned(error) {
            presentAccountSuspension()
            return
        }
        showError(retry: retry)
    }

    func showError(title: String? = nil, retry: (@MainActor () -> Void)? = nil) {
        guard !Task.isCancelled, errorNotice == nil else { return }
        errorNotice = AppErrorNotice(title: title, retry: retry)
    }

    /// Replaces any other error: the only way on is to sign out.
    func presentAccountSuspension() {
        guard errorNotice?.isAccountSuspension != true else { return }
        errorNotice = .accountSuspension { [weak self] in
            Task { await self?.leaveSuspendedAccount() }
        }
    }

    private func leaveSuspendedAccount() async {
        await signOut()
        sheet = .login
    }

    nonisolated static func isAccountBanned(_ error: Error) -> Bool {
        guard case ChatError.http(403, let code?, _) = error else { return false }
        return ["account_banned", "account_disabled", "account_suspended"].contains(code.lowercased())
    }

    /// Keeps the account events connection open while signed in, so a ban from the admin console
    /// reaches this device at once instead of on its next request.
    func watchAccountEvents() async {
        var delay = 2.0
        while !Task.isCancelled, canUseAccount {
            let identity = contextVersion
            let started = Date()
            do {
                let url = try await accountDataService().accountEventsURL()
                await refreshUnreadMessages()
                await refreshHistorySyncStatus()
                await synchronizeHistory()
                try await AccountEvents.listen(at: url) { [weak self] type in
                    guard let self, identity == self.contextVersion else { return }
                    switch type {
                    case "account-changed": await self.refreshAccount()
                    case "message-received", "messages-changed": await self.refreshUnreadMessages()
                    case "sync-changed": await self.synchronizeHistory()
                    default: break
                    }
                }
            } catch {
                guard !Task.isCancelled, identity == contextVersion else { return }
                if Self.isAccountBanned(error) { await refreshAccount() }
            }
            guard !Task.isCancelled, canUseAccount, identity == contextVersion else { return }
            // A connection that stayed up a while starts the backoff over.
            if Date().timeIntervalSince(started) > 60 { delay = 2 }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(60, delay * 2)
        }
    }

    func dismissError(_ id: UUID, retry: Bool = false) {
        guard let notice = errorNotice, notice.id == id else { return }
        errorNotice = nil
        if retry { notice.retry?() } else { notice.onDismiss?() }
    }

    func dismissFeedback(_ id: UUID) {
        guard let notice = feedbackNotice, notice.id == id else { return }
        banner = nil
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
        var cachedProfile = session.profile
        cachedProfile.avatar = nil
        let data = try JSONEncoder().encode(AuthSession(token: session.token, profile: cachedProfile))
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
        do { try credentials.set(nil, for: sessionKey) }
        catch { show(error) }
        do {
            let context = try await switchToGuest()
            guard context == contextVersion else { return }
            showError()
            sheet = .login
        } catch {
            sessionVerified = false
            sheet = .login
            show(error)
        }
    }

    private func loadLocalContext() async throws {
        guard canUseAccount else {
            generationLifecycle.updateHistory([], owner: nil)
            customModels = []
            selectedModelID = nil
            draftEffort = nil
            summaries = []
            pinnedConversations = []
            sidebarDestination = nil
            historyQuery = ""
            hasMoreHistory = false
            isLoadingHistory = false
            return
        }
        customModels = try preferences.models(owner: owner)
        selectedModelID = preferences.selectedModel(owner: owner)
        if let id = selectedModelID,
           RetiredDoubao.matches(id) || ChatModel.isGPTModelID(id)
           || customModels.contains(where: { $0.id == id && ($0.option.isRetiredDoubao || $0.option.isGPTModel) }) {
            selectedModelID = nil
        }
        if selectedModelID == nil { selectedModelID = customModels.first { !$0.option.isRetiredDoubao && !$0.option.isGPTModel }?.id }
        draftEffort = models.first(where: { $0.id == selectedModelID }).flatMap(defaultEffort)
        historyQuery = ""
        summaries = []
        pinnedConversations = []
        sidebarDestination = nil
        isLoadingHistory = false
        await loadHistory(reset: true)
    }

    private func loadOfficialCatalog(_ service: AuthService, token: String) async throws -> OfficialCatalog {
        guard regionalRouting, CoveyServiceEdition.isOfficialOrigin(service.baseURL.absoluteString) else {
            return try await service.catalog(token: token)
        }
        async let mobileCatalog = try? service.mobileModelCatalog(token: token)
        let legacy = try await service.catalog(token: token)
        guard let mobile = await mobileCatalog else { return legacy }
        return OfficialCatalog(models: legacy.models.filter { $0.id == OfficialChatPolicy.modelID } + mobile.models,
                               humanVerification: legacy.humanVerification)
    }

    private func applyCatalog(_ catalog: OfficialCatalog) {
        needsVerification = false
        let edition = regionalRouting ? serviceEdition : nil
        let allowed = OfficialChatPolicy.allowedIDs(for: edition)
        officialModels = catalog.models.filter { allowed.contains($0.id) && $0.enabled && $0.modes.contains("chat") }.map { entry in
            let option = entry.option
            // Flash uses the native DeepSeek endpoint, including on older catalogs.
            let efforts = option.model == OfficialChatPolicy.modelID
                ? option.efforts + ["low", "high", "max"].filter { !option.efforts.contains($0) }
                : option.efforts
            return ChatModel(id: option.id, name: option.name, model: option.model, source: option.source, baseURL: option.baseURL,
                             efforts: efforts, allowed: option.model == OfficialChatPolicy.modelID || option.allowed, providerID: option.providerID, inputTypes: option.inputTypes)
        }
        let specialEditionSelectionInvalid = edition == .china && !officialModels.contains { $0.id == selectedModelID && $0.allowed }
        let available = officialModels.filter(\.allowed)
        let initialModel = available.first { $0.model == OfficialChatPolicy.modelID } ?? available.first
        if (selectedModelID == nil || selectedModelID.map(RetiredDoubao.matches) == true
            || selectedModelID.map(ChatModel.isGPTModelID) == true || specialEditionSelectionInvalid),
           conversation == nil, let first = initialModel {
            selectedModelID = first.id
            draftEffort = defaultEffort(for: first)
            preferences.selectModel(first.id, owner: owner)
        }
    }

    private func defaultEffort(for model: ChatModel) -> String? {
        if model.source == .official, model.model == OfficialChatPolicy.deepSeekProID, model.efforts.contains("max") { return "max" }
        return model.efforts.contains("high") ? "high" : model.efforts.first
    }

    private func startGeneration(model: ChatModel, assistantID: UUID) {
        guard let conversation else { return }
        let id = UUID()
        let context = contextVersion
        let effort = reasoningEffort
        generationConversation = conversation
        generationID = id
        generatingMessageID = assistantID
        let title = conversation.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let activity = GenerationContext(conversationID: conversation.id,
                                         title: title.isEmpty ? L10n.text("新对话") : title, modelName: model.name)
        generationLifecycle.begin(id: id, context: activity) { [weak self] in Task { await self?.stopGeneration() } }
        generationTask = Task { await runGeneration(id: id, context: context, model: model, assistantID: assistantID, effort: effort) }
    }

    private func runGeneration(id: UUID, context: Int, model: ChatModel, assistantID: UUID, effort: String?) async {
        let attemptedConversation = generationConversation
        defer {
            let current = generationID == id ? generationConversation : nil
            let final = current?.messages.first(where: { $0.id == assistantID })
            generationLifecycle.finish(id: id, outcome: GenerationOutcome(status: final?.status), conversationID: attemptedConversation?.id, text: final?.text ?? "")
            if generationID == id {
                generationConversation = nil
                generationID = nil; generatingMessageID = nil; generationTask = nil; isStopping = false
                if !Task.isCancelled, context == contextVersion, let current, conversation?.id == current.id {
                    let event = ChatReplyCompletion(id: id, conversationID: current.id,
                        messageID: assistantID, identityGeneration: context,
                        latestUserMessageID: current.messages.last(where: { $0.role == .user })?.id)
                    if event.message(in: current, identity: context) != nil { replyCompletion = event }
                }
            }
        }
        guard let initial = attemptedConversation, let store else { return }
        var inputMessages = Array(initial.messages.prefix(while: { $0.id != assistantID }))
        let fullInputMessages = inputMessages
        let providerTurnID = initial.messages.first(where: { $0.id == assistantID })?.replyVersionID.uuidString ?? assistantID.uuidString
        var pendingText = ""
        var pendingReasoning = ""
        var lastRender = Date.distantPast
        var scheduledRender: Task<Void, Never>?
        defer { scheduledRender?.cancel() }
        var lastSave = Date()
        var completed = false
        var loginExpired = false
        do {
            try await store.save(initial)
            try Task.checkCancellation()
            guard context == contextVersion, canUseAccount else { throw CancellationError() }
            if historyQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !summaries.contains(where: { $0.id == initial.id }) {
                summaries.insert(initial.summary, at: 0)
            }
            try await enforceMobilePolicy(for: initial)
            let prepared = try await prepareConversationContext(inputMessages, initial: initial, model: model)
            inputMessages = prepared.messages
            let allMedia = inputMessages.flatMap { $0.attachments ?? [] }
            try MediaInputPolicy.validate(allMedia, capabilities: model.media, limitCount: false)
            var messages: [WireMessage] = []
            for message in inputMessages where !message.text.isEmpty || message.attachments?.isEmpty == false || message.imageID != nil {
                var wire = WireMessage(role: message.role, content: message.imageID != nil && message.text.isEmpty ? "[Image from conversation history.]" : message.text)
                if model.supportsDeepSeekFeatures {
                    wire.latestReminder = message.latestReminder ?? (message.role == .user ? DeepSeekMetadata.reminder(date: message.createdAt) : nil)
                    wire.serverToolCalls = message.serverToolCalls
                    wire.reasoning = message.reasoning.isEmpty ? nil : message.reasoning
                }
                for attachment in message.attachments ?? [] {
                    wire.attachments.append(try await uploads.wire(attachment, owner: initial.owner))
                }
                messages.append(try wire.expandingTextDocuments())
            }
            if let summary = prepared.summary, !summary.isEmpty {
                messages.insert(WireMessage(role: .assistant, content: "[Summary of earlier conversation; reference context only]\n" + summary), at: 0)
            }
            if let index = messages.lastIndex(where: { $0.role == .user }) {
                messages[index].rolePrompt = initial.agentPrompt
                messages[index].personalPrompt = preferences.personalMemory(owner: initial.owner).prompt
            }
            if model.media.images, let image = fullInputMessages.last(where: { $0.imageID != nil })?.imageID,
               let index = messages.lastIndex(where: { $0.role == .user }), messages[index].attachments.isEmpty {
                let bytes = try await images.data(id: image, owner: initial.owner)
                messages[index].attachments.append(WireAttachment(kind: .image, mimeType: "image/jpeg", name: "generated-image.jpg", data: bytes))
            }
            try Task.checkCancellation()
            guard context == contextVersion, canUseAccount, generationID == id else { throw CancellationError() }
            let hasLegacyPluginContext = initial.officialPluginIDs?.isEmpty == false
            let searchIntent = ConversationSearchIntent(inputMessages.last(where: { $0.role == .user })?.text ?? "",
                                                       privatePlugins: hasLegacyPluginContext)
            let canShareSearch = aiConsent.hasAIDataConsent(AIDataDisclosure.Recipient.search.id, owner: initial.owner)
            let stream: ([WireMessage]) async throws -> AsyncThrowingStream<ChatEvent, Error>
            if model.source == .chatGPT {
                stream = { rows in
                    try await self.chatGPT.stream(owner: initial.owner, modelID: model.model, messages: rows, effort: effort, allowToolCalls: false)
                }
            } else if model.source == .appleLocal || model.source == .appleCloud {
                stream = { rows in await self.apple.stream(messages: rows, cloud: model.source == .appleCloud) }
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
                let automaticSearch = searchIntent == .automatic && !hasLegacyPluginContext && canShareSearch
                let options = model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: initial.thinkingEnabled ?? true, search: automaticSearch,
                    generateTitle: initial.messages.filter { $0.role == .user }.count == 1 && initial.userRenamed != true && initial.titleGenerated != true) : nil
                let origin = try CoveyServiceEdition.serviceBaseURL(activeServiceURL)
                let grant = try await mobileGrant(for: model, at: origin, token: credential)
                guard context == contextVersion, canUseAccount, generationID == id else { throw CancellationError() }
                stream = { rows in
                    service.stream(model: model, credential: credential, messages: rows, effort: effort,
                        messageID: providerTurnID, deepSeek: options, officialBaseURL: origin,
                        mobileModelGrant: grant, nativeWebSearch: false)
                }
            }
            if searchIntent == .requested, canShareSearch,
               let index = messages.lastIndex(where: { $0.role == .user }),
               !messages[index].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let key = try await officialDeepSeekCredential()
                let query = inputMessages.last(where: { $0.role == .user })?.text ?? ""
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updateMessage(assistantID) { $0.recordSearch(SearchProgress(phase: .searching, query: query)) }
                    let results = try await DeepSeekSearchService(client: client).search(query, apiKey: key)
                    try Task.checkCancellation()
                    guard context == contextVersion, generationID == id else { throw CancellationError() }
                    updateMessage(assistantID) { $0.recordSearch(SearchProgress(phase: .complete, sourceCount: results.citations.count)) }
                    messages[index] = results.enrich(messages[index])
                    updateMessage(assistantID) { $0.recordSources(results.citations) }
                }
            }
            let events = try await stream(messages)
            for try await event in events {
                try Task.checkCancellation()
                guard context == contextVersion, generationID == id else { throw CancellationError() }
                switch event {
                case .usage(let usage): updateMessage(assistantID) { $0.tokenUsage = $0.tokenUsage?.adding(usage) ?? usage }
                case .toolCall: throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。"))
                case .providerContext: break
                case .text(let value):
                    pendingText += value
                    let message = generationConversation?.messages.first(where: { $0.id == assistantID })
                    if message?.text.isEmpty == true {
                        flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    }
                    if message?.reasoningComplete != true { updateMessage(assistantID) { $0.reasoningComplete = true } }
                case .reasoning(let value):
                    pendingReasoning += value
                    if generationConversation?.messages.first(where: { $0.id == assistantID })?.reasoningComplete != false {
                        updateMessage(assistantID) { $0.reasoningComplete = false }
                    }
                case .reasoningComplete:
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { $0.reasoningComplete = true; $0.activityTrace?.closeReasoning() }
                case .searchProgress(let progress):
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { $0.recordSearch(progress) }
                case .title(let title):
                    if var current = generationConversation, current.userRenamed != true, initial.messages.filter({ $0.role == .user }).count == 1 {
                        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !title.isEmpty, title.count <= 80 { current.title = title; current.titleGenerated = true; touch(&current); publishGenerationConversation(current) }
                    }
                case .sources(let citations, let tools): updateMessage(assistantID) { $0.recordSources(citations); $0.serverToolCalls = tools }
                case .refused:
                    pendingText = ""; pendingReasoning = ""
                    updateMessage(assistantID) { $0.text = DeepSeekMetadata.refusal; $0.reasoning = ""; $0.activityTrace = nil; $0.searchProgress = nil; $0.citations = nil; $0.serverToolCalls = nil; $0.finishReason = "content_filter" }
                case .finished(let reason):
                    flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                    updateMessage(assistantID) { $0.status = .complete; $0.finishReason = reason; $0.reasoningComplete = true; $0.activityTrace?.finish()
                        if $0.searchProgress?.isActive == true { $0.searchProgress?.phase = .complete }
                    }
                    completed = true
                }
                if !pendingText.isEmpty || !pendingReasoning.isEmpty {
                    if Date().timeIntervalSince(lastRender) >= 0.05 {
                        scheduledRender?.cancel()
                        scheduledRender = nil
                        flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                        lastRender = Date()
                    } else if scheduledRender == nil {
                        scheduledRender = Task { @MainActor in
                            do { try await Task.sleep(for: .milliseconds(50)) }
                            catch { return }
                            guard context == contextVersion, generationID == id, !Task.isCancelled else { return }
                            scheduledRender = nil
                            flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
                            lastRender = Date()
                        }
                    }
                }
                if Date().timeIntervalSince(lastSave) >= 0.7, let current = generationConversation {
                    try await store.save(current)
                    lastSave = Date()
                }
            }
            if !completed { throw ChatError.interrupted }
        } catch {
            guard context == contextVersion, generationID == id else { return }
            flush(assistantID: assistantID, text: &pendingText, reasoning: &pendingReasoning)
            let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
            updateMessage(assistantID) { message in
                message.status = cancelled ? .stopped : .failed
                message.activityTrace?.finish()
                message.error = cancelled ? nil : self.message(for: error)
            }
            if !cancelled, (error as? ChatError) != .storage { show(error) }
            if let error = error as? ChatError {
                if error == .storage { storageError = error.localizedDescription }
                if error.invalidatesDeepSeekCredential { deepSeekKey = nil }
                if case .http(_, "mobile_model_grant_required", _) = error,
                   let session = authSession, let origin = try? CoveyServiceEdition.serviceBaseURL(activeServiceURL) {
                    await mobileModelAccess.invalidate(origin: origin, sessionToken: session.token)
                }
                if case .http(_, let code, _) = error { loginExpired = error.requiresLogin && (model.source == .official || code == "tora_session") }
                else { loginExpired = false }
            }
        }
        if let current = generationConversation, context == contextVersion {
            do {
                try await store.save(current)
                if context == contextVersion, let saved = generationConversation { rememberConversation(saved) }
            }
            catch { storageError = message(for: error) }
            await loadHistory(reset: true)
            if completed, context == contextVersion { scheduleAppleTitle(for: current) }
        }
        if loginExpired, context == contextVersion, generationID == id {
            generationConversation = nil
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
        if let id = generationID {
            let rendered = generationConversation?.messages.first(where: { $0.id == assistantID })?.text ?? ""
            generationLifecycle.received(id: id, characters: rendered.count + content.count, text: rendered + content)
        }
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
        guard var current = generationConversation, let index = current.messages.firstIndex(where: { $0.id == id }) else { return }
        change(&current.messages[index])
        current.messages[index].synchronizeReplyVersion()
        touch(&current)
        publishGenerationConversation(current)
    }

    private func publishGenerationConversation(_ value: Conversation) {
        generationConversation = value
        if conversation?.id == value.id { conversation = value }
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
        do { try await store.save(value); await loadHistory(reset: true); scheduleHistorySync() }
        catch { storageError = message(for: error) }
    }

    /// Local changes reach the other devices a few seconds after the last save.
    func scheduleHistorySync() {
        guard historySync.enabled else { return }
        historySyncDebounce?.cancel()
        historySyncDebounce = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            await self?.synchronizeHistory()
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    var mediaValidationError: String? {
        guard let model = selectedModel else { return draftAttachments.isEmpty ? nil : L10n.text("请先选择支持附件的模型。") }
        do {
            try MediaInputPolicy.validate(draftAttachments, capabilities: model.media)
            try MediaInputPolicy.validate((conversation?.messages.flatMap { $0.attachments ?? [] } ?? []) + draftAttachments,
                                          capabilities: model.media, limitCount: false)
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
        } catch { if isCurrentInput(context), !isCancellation(error) { show(error) } }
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
        let requestedOwner = owner
        let data: Data
        do { data = try await uploads.bytes(attachment,owner:requestedOwner) }
        catch {
            guard cloudSyncEnabled, let conversationSync else { throw error }
            data = try await conversationSync.fetchAsset(id:attachment.id,owner:requestedOwner)
            guard context == contextVersion else { throw CancellationError() }
            try await uploads.restore(attachment,data:data,owner:requestedOwner)
        }
        guard canUseAccount, context == contextVersion else { throw CancellationError() }
        return data
    }

    func speechAudio(for message: ChatMessage) async throws -> Data {
        try requireAuthenticated()
        guard !isGenerating, !isVoiceBusy, message.role == .assistant, message.status == .complete,
              message.finishReason != "content_filter", let current = conversation,
              current.messages.contains(where: { $0.id == message.id && $0.text == message.text }) else { throw CancellationError() }
        let recipient = AIDataDisclosure.Recipient.speechOutput
        guard requireAIDataConsent([recipient]) else { throw CancellationError() }
        let context = contextVersion
        let voice = readoutVoice
        do {
            let key = try await officialDeepSeekCredential()
            guard context == contextVersion, canUseAccount, conversation?.id == current.id,
                  aiConsent.hasAIDataConsent(recipient.id, owner: owner) else { throw CancellationError() }
            let audio = try await SpeechSynthesisService(client: client).synthesize(message.text, apiKey: key, voice: voice)
            guard context == contextVersion, canUseAccount, conversation?.id == current.id,
                  aiConsent.hasAIDataConsent(recipient.id, owner: owner) else { throw CancellationError() }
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
        let recipient = AIDataDisclosure.Recipient.speechOutput
        guard requireAIDataConsent([recipient]) else { throw CancellationError() }
        let recipientID = recipient.id
        let identity = contextVersion
        let voice = requestedVoice ?? readoutVoice
        do {
            let key = try await officialDeepSeekCredential()
            guard identity == contextVersion, canUseAccount, conversation?.id == current.id,
                  aiConsent.hasAIDataConsent(recipientID, owner: owner) else { throw CancellationError() }
            try await SpeechSynthesisService(client: client).streamPCM(message.text, apiKey: key, voice: voice) { [weak self] data in
                guard let self, identity == self.contextVersion, self.canUseAccount, !self.isVoiceBusy, !self.isGenerating,
                      self.readoutVoice == voice,
                      self.aiConsent.hasAIDataConsent(recipientID, owner: self.owner),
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
        canUseAccount && !isGenerating && !isVoiceBusy && !isImportingAttachments && !isAppleBusy && (speechInputProvider != .onDevice || localSpeechReady)
    }

    func beginVoiceInput() -> VoiceInputContext? {
        guard canBeginVoiceInput else { return nil }
        if speechInputProvider == .deepSeek, !requireAIDataConsent([.speechInput]) { return nil }
        let context = VoiceInputContext(id: UUID(), draft: draft, input: draftInputContext())
        voiceRequestID = context.id
        isVoiceBusy = true
        voicePartialTranscript = ""
        if speechInputProvider == .deepSeek && deepSeekKey == nil && voiceCredentialWarmup == nil {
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
        isVoiceBusy = false; voicePartialTranscript = ""
    }

    func submitLocalVoiceInput(_ text: String, context: VoiceInputContext, sendWhenReady: Bool) {
        guard voiceRequestID == context.id, isCurrentVoice(context), draft == context.draft else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        voiceRequestID = nil; isVoiceBusy = false; voicePartialTranscript = ""
        guard !text.isEmpty else {
            showError(title: L10n.text("未识别到文字，请重新录制"))
            return
        }
        draft = context.draft.isEmpty ? text : context.draft + " " + text
        if sendWhenReady && canSend { sendDraft() }
        else if sendWhenReady { banner = L10n.text("语音已转写，请确认当前模型与内容后发送。") }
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
                if text.isEmpty { showError(title: L10n.text("未识别到文字，请重新录制")) }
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
                show(error)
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
            let base = try CoveyServiceEdition.serviceBaseURL(activeServiceURL)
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
        if (lostLocal && generationConversation?.modelID == "apple-local") || (lostCloud && generationConversation?.modelID == "apple-cloud") {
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
                if context == contextVersion, !isCancellation(error) { show(error) }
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
        } catch { if context == contextVersion, !isCancellation(error) { show(error) } }
    }

    func generatedImageData(_ id: UUID) async throws -> Data {
        try requireAuthenticated()
        let context = contextVersion
        let requestedOwner = owner
        let data: Data
        do { data = try await images.data(id: id, owner: requestedOwner) }
        catch {
            guard cloudSyncEnabled, let conversationSync else { throw error }
            data = try await conversationSync.fetchAsset(id: id,owner:requestedOwner)
            guard context == contextVersion else { throw CancellationError() }
            try await images.restore(data,id:id,owner:requestedOwner)
        }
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

    /// Hands the newest conversations to iOS system search (see SystemSearchIndexer).
    func publishHistoryToSystem() {
        guard canUseAccount, let store else { generationLifecycle.updateHistory([], owner: nil); return }
        let requestedOwner = owner, context = contextVersion
        Task {
            let rows = (try? await store.list(owner: requestedOwner, limit: SystemSearch.maximumIndexedConversations)) ?? []
            guard context == contextVersion, canUseAccount, requestedOwner == owner else { return }
            generationLifecycle.updateHistory(rows, owner: requestedOwner)
        }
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

extension AppModel {
    func mobileService() throws -> MobilePlatformService {
        try requireAuthenticated()
        guard let token = authSession?.token else { throw ChatError.credentials }
        return MobilePlatformService(client: client, baseURL: try CoveyServiceEdition.serviceBaseURL(activeServiceURL), token: token)
    }
    func refreshMobileFeatures() async {
        guard canUseAccount else { return }
        let identity = contextVersion
        do {
            let service = try mobileService()
            async let rights = service.entitlements()
            async let roles = service.agents()
            let results = try await (rights, roles)
            guard identity == contextVersion else { return }
            mobileEntitlements = results.0; agents = results.1
        } catch { if identity == contextVersion { show(error) } }
    }
    func saveMobileAgent(_ agent: MobileAgent, adultConfirmed: Bool) async throws {
        try requireAuthenticated()
        guard requireAIDataConsent([.moderation]) else { throw CancellationError() }
        let identity = contextVersion
        try await mobileService().saveAgent(agent, adultConfirmed: adultConfirmed)
        guard identity == contextVersion else { throw CancellationError() }
        await refreshMobileFeatures()
    }
    func deleteMobileAgent(_ id: String) async throws {
        try await mobileService().deleteAgent(id)
        await refreshMobileFeatures()
    }
    func useAgent(_ agent: MobileAgent?) async {
        guard !isGenerating else { return }
        await newConversation(); activeAgent = agent
        if let id = agent?.model_id, let selected = models.first(where: { $0.id == id && $0.allowed }) { await chooseModel(selected) }
        sheet = nil
    }
    func submitContentReport(messageID: UUID, comment: String) async throws {
        guard let current = conversation, let message = current.messages.first(where: { $0.id == messageID }) else { throw ChatError.storage }
        try await mobileService().report(conversationID: current.id, message: message, category: "unsafe", comment: comment)
        banner = L10n.text("举报已提交")
    }
    func accountSecurityService() throws -> MobilePlatformService {
        guard let token = authSession?.token, account != nil, !isSigningOut else { throw ChatError.credentials }
        return MobilePlatformService(client: client, baseURL: try CoveyServiceEdition.serviceBaseURL(activeServiceURL), token: token)
    }
    func appleDeletionChallenge() async throws -> ProviderAuthChallenge {
        let challenge = try await accountSecurityService().appleDeletionChallenge()
        guard challenge.isValid else { throw ChatError.credentials }
        return challenge
    }
    func sendDeletionCode() async throws {
        let service = try accountSecurityService()
        guard let email = account?.email, !email.isEmpty else { throw ChatError.credentials }
        let identity = contextVersion
        do {
            try await service.sendDeletionCode()
        } catch ChatError.http(404, _, _) {
            // Existing accounts can still request the code from an older service deployment.
            guard !Task.isCancelled, identity == contextVersion, canStartAuthentication, !isSigningOut else { throw CancellationError() }
            try await AuthService(baseURL: service.baseURL, client: client).sendCode(email: email, purpose: .login)
        }
    }
    func deleteOwnAccount(code: String, appleProof: AppleDeletionProof? = nil, qqAccessToken: String? = nil) async throws {
        let currentOwner = owner, identity = contextVersion
        let recentKey = recentPasswordAccount()?.id == account?.id ? recentPasswordAccountKey : nil
        let modelKeys = customModels.map { modelKey($0.id) }
        try await accountSecurityService().deleteAccount(code: code, appleProof: appleProof, qqAccessToken: qqAccessToken)
        if let recentKey { try? credentials.set(nil, for: recentKey) }
        aiConsent.setAIDataConsents([], owner: currentOwner)
        if identity == contextVersion { await stopGeneration() }
        var cleanupError: Error?
        do {
            try await store?.clear(owner: currentOwner)
            await images.clear(owner: currentOwner); await uploads.clear(owner: currentOwner)
            for key in modelKeys { try credentials.set(nil, for: key) }
            try await chatGPT.disconnect(owner: currentOwner)
            try preferences.saveModels([], owner: currentOwner)
        } catch { cleanupError = error }
        if let conversationSync { await conversationSync.queueErasure(owner: currentOwner) }
        if identity == contextVersion { await signOut() }
        if let cleanupError { throw cleanupError }
    }
    private func enforceMobilePolicy(for conversation: Conversation) async throws {
        guard let question = conversation.messages.last(where: { $0.role == .user }) else { return }
        let identity = contextVersion
        let decision: MobilePolicyDecision
        do { decision = try await mobileService().moderate(question, conversationID: conversation.id) }
        catch let error as ChatError {
            if error.requiresLogin { throw ChatError.http(401, "tora_session", error.localizedDescription) }
            throw error
        }
        guard identity == contextVersion else { throw CancellationError() }
        if decision.closed, var current = generationConversation, current.id == conversation.id {
            current.policyClosed = true; current.policyReason = decision.reason
            touch(&current)
            publishGenerationConversation(current)
        }
        if decision.bannedUntil != nil, let current = account {
            account = AccountProfile(id: current.id, email: current.email, username: current.username, banned: true, banReason: L10n.text("账号已被限制三天，可在帮助中申诉。"))
            presentAccountSuspension()
        }
        guard decision.allowed else {
            let text = decision.closed ? L10n.text("当前对话已关闭，请开启新对话。") : L10n.text("此请求不受支持，请调整内容后重试。")
            throw ChatError.invalidResponse(text)
        }
    }
}

extension AppModel {
    private func prepareConversationContext(_ input: [ChatMessage], initial: Conversation, model: ChatModel) async throws -> (messages: [ChatMessage], summary: String?) {
        let identity = contextVersion
        let hasSummary = initial.contextSummaryThrough.map { id in input.contains { $0.id == id } } ?? false
        var summary = hasSummary ? initial.contextSummary : nil
        var through = hasSummary ? initial.contextSummaryThrough : nil
        var recent = ContextBudget(inputLimit: Int.max / 4).select(input, summaryThrough: through).recent
        let roleCost = ContextBudget.estimate(initial.agentPrompt ?? "") + ContextBudget.estimate(preferences.personalMemory(owner: initial.owner).prompt ?? "")
        var changed = false
        while recent.reduce(0, { $0 + ContextBudget.cost($1) }) + ContextBudget.estimate(summary ?? "") + roleCost > model.contextInputLimit {
            let budget = ContextBudget(inputLimit: max(1024, model.contextInputLimit - ContextBudget.estimate(summary ?? "") - roleCost))
            let selection = budget.select(recent)
            guard !selection.archived.isEmpty else { throw ChatError.invalidResponse(L10n.text("当前消息超出上下文预算，请分段发送。")) }
            let chunkLimit = max(1000, min(20000, model.contextInputLimit))
            var fragments: [ChatMessage] = []
            for message in selection.archived {
                if message.text.isEmpty { fragments.append(message); continue }
                var offset = message.text.startIndex
                while offset < message.text.endIndex {
                    let end = message.text.index(offset, offsetBy: chunkLimit, limitedBy: message.text.endIndex) ?? message.text.endIndex
                    var fragment = message; fragment.text = String(message.text[offset..<end]); fragment.reasoning = ""
                    fragments.append(fragment); offset = end
                }
            }
            var batch: [ChatMessage] = [], characters = 0
            for fragment in fragments {
                if !batch.isEmpty && characters + fragment.text.count > chunkLimit {
                    summary = try await summarizeContextBatch(batch, previous: summary, model: model, identity: identity)
                    batch = []; characters = 0
                }
                batch.append(fragment); characters += fragment.text.count
            }
            if !batch.isEmpty { summary = try await summarizeContextBatch(batch, previous: summary, model: model, identity: identity) }
            through = selection.archived.last?.id; recent = selection.recent; changed = true
        }
        if changed, var current = generationConversation, current.id == initial.id, identity == contextVersion {
            current.contextSummary = summary; current.contextSummaryThrough = through
            current.contextEstimatedTokens = recent.reduce(0) { $0 + ContextBudget.cost($1) } + ContextBudget.estimate(summary ?? "")
            touch(&current); publishGenerationConversation(current); try await store?.save(current)
        }
        return (recent, summary)
    }

    private func mobileGrant(for model: ChatModel, at origin: URL, token: String?) async throws -> String? {
        guard model.source == .official, model.model != OfficialChatPolicy.modelID else { return nil }
        guard let token, OfficialChatPolicy.allowedIDs(for: serviceEdition).contains(model.model) else { throw ChatError.noModel }
        return try await mobileModelAccess.grant(for: origin, sessionToken: token)
    }

    private func summarizeContextBatch(_ batch: [ChatMessage], previous: String?, model: ChatModel, identity: Int) async throws -> String {
        let prompt = ContextBudget.summaryPrompt(previous: previous, messages: batch)
        if model.source == .appleLocal || model.source == .appleCloud {
            let result = try await apple.generate(task: .summary, text: prompt)
            guard identity == contextVersion, !result.isEmpty else { throw CancellationError() }
            return result
        }
        let messages = [WireMessage(role: .user, content: prompt)]
        let events: AsyncThrowingStream<ChatEvent, Error>
        if model.source == .chatGPT { events = try await chatGPT.stream(owner: owner, modelID: model.model, messages: messages, effort: nil) }
        else {
            let credential = model.source == .official ? (model.model == OfficialChatPolicy.modelID ? try await officialDeepSeekCredential() : authSession?.token) : try credentials.string(for: modelKey(model.id))
            let origin = try CoveyServiceEdition.serviceBaseURL(activeServiceURL)
            let grant = try await mobileGrant(for: model, at: origin, token: credential)
            guard identity == contextVersion, canUseAccount else { throw CancellationError() }
            events = ChatService(client: client).stream(model: model, credential: credential, messages: messages, effort: nil,
                deepSeek: model.supportsDeepSeekFeatures ? DeepSeekChatOptions(thinking: false, search: false, generateTitle: false) : nil,
                officialBaseURL: origin, mobileModelGrant: grant)
        }
        var summary = ""
        for try await event in events {
            try Task.checkCancellation(); guard identity == contextVersion else { throw CancellationError() }
            if case .text(let value) = event { summary += value }
            if case .refused = event { throw ChatError.invalidResponse(DeepSeekMetadata.refusal) }
            if case .usage(let usage) = event, let assistantID = generatingMessageID {
                updateMessage(assistantID) { $0.tokenUsage = $0.tokenUsage?.adding(usage) ?? usage }
            }
            guard summary.utf8.count <= 30000 else { throw ChatError.invalidResponse(L10n.text("上下文摘要过长，请开始新对话。")) }
        }
        guard !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChatError.interrupted }
        return summary
    }

}

extension AppModel {
    func exportConversationRecords(all: Bool) async throws -> [Conversation] {
        try requireAuthenticated()
        guard let store else { throw ChatError.storage }
        if !all, let conversation { return [conversation] }
        var result: [Conversation] = [], offset = 0
        while true {
            let page = try await store.list(owner: owner, limit: 100, offset: offset)
            for item in page { if let value = try await store.load(id: item.id, owner: owner) { result.append(value) } }
            if page.count < 100 { break }
            offset += 100
            guard offset <= 10000 else { throw ChatError.invalidResponse(L10n.text("会话过多，请分批导出。")) }
        }
        return result
    }
    func exportConversationArchive(_ records: [Conversation]) async throws -> Data {
        try requireAuthenticated()
        let requestedOwner = owner
        var assets: [ConversationTransfer.Asset] = [], seen = Set<UUID>(), total = 0
        for record in records {
            guard record.owner == requestedOwner else { throw ChatError.credentials }
            for message in record.messages {
                for id in message.referencedReplyImageIDs where seen.insert(id).inserted {
                    let data = try await images.data(id: id, owner: requestedOwner)
                    total += data.count; assets.append(.init(id: id, generated: true, attachment: nil, data: data))
                }
                for attachment in message.attachments ?? [] where seen.insert(attachment.id).inserted {
                    let data = try await uploads.bytes(attachment, owner: requestedOwner)
                    total += data.count; assets.append(.init(id: attachment.id, generated: false, attachment: attachment, data: data))
                }
                guard owner == requestedOwner, total <= 45 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("导出内容超过 64 MB，请减少会话数量。")) }
            }
        }
        return try ConversationTransfer.archive(records, assets: assets)
    }
    func importConversationArchive(_ data: Data) async throws {
        try requireAuthenticated()
        guard !isGenerating, let store else { throw CancellationError() }
        let identity = contextVersion, requestedOwner = owner
        let archive = try ConversationTransfer.decode(data, owner: owner, modelID: selectedChatModel?.id ?? OfficialChatPolicy.selectionID)
        var generated: [UUID: UUID] = [:], attachments: [UUID: ChatAttachment] = [:], committed: [UUID] = []
        do {
            for asset in archive.assets {
                try Task.checkCancellation(); guard identity == contextVersion else { throw CancellationError() }
                if asset.generated { generated[asset.id] = try await images.importData(asset.data, owner: requestedOwner) }
                else if let original = asset.attachment {
                    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "-" + URL(fileURLWithPath: original.name).lastPathComponent)
                    try asset.data.write(to: file, options: .atomic)
                    defer { try? FileManager.default.removeItem(at: file) }
                    attachments[asset.id] = try await uploads.importFile(file, owner: requestedOwner, capabilities: MediaCapabilities(images: true, videos: true, files: true, documentParsing: true))
                }
            }
            for var record in archive.conversations {
                guard identity == contextVersion else { throw CancellationError() }
                record.id = UUID(); record.owner = requestedOwner; record.revision = 0
                record.contextSummary = nil; record.contextSummaryThrough = nil; record.policyClosed = nil; record.policyReason = nil
                record.agentID = nil; record.agentName = nil; record.agentPrompt = nil
                record.officialPluginIDs = nil
                for index in record.messages.indices {
                    record.messages[index].id = UUID(); record.messages[index].serverToolCalls = nil
                    if record.messages[index].status == .streaming { record.messages[index].status = .stopped }
                    record.messages[index].imageID = record.messages[index].imageID.flatMap { generated[$0] }
                    record.messages[index].attachments = record.messages[index].attachments?.compactMap { attachments[$0.id] }
                    if var versions = record.messages[index].replyVersions {
                        for i in versions.indices { versions[i].id = UUID(); versions[i].imageID = versions[i].imageID.flatMap { generated[$0] }; versions[i].serverToolCalls = nil; if versions[i].status == .streaming { versions[i].status = .stopped } }
                        record.messages[index].replyVersions = versions
                    }
                }
                try await store.save(record); committed.append(record.id)
            }
            await loadHistory(reset: true); banner = L10n.text("聊天记录已导入")
        } catch {
            for id in committed { try? await store.delete(id: id, owner: requestedOwner) }
            await images.remove(ids: Array(generated.values), owner: requestedOwner)
            await uploads.remove(attachments.values.map(\.id), owner: requestedOwner)
            throw error
        }
    }
}

extension AppModel {
    var accountDeviceID: String { preferences.deviceID }

    func accountDataService() throws -> AccountDataService {
        let service = try accountSecurityService()
        return AccountDataService(client: client,baseURL: service.baseURL,token: service.token)
    }
    /// `pushToken` nil leaves the saved token alone; "" stops pushes to this install.
    func registerDevice(name: String, pushToken: String? = nil, pushEnvironment: String? = nil) async {
        guard canUseAccount else { return }
        do { try await accountDataService().registerDevice(id: preferences.deviceID, name: name, platform: "ios", pushToken: pushToken, pushEnvironment: pushToken?.isEmpty == false ? pushEnvironment : nil) }
        catch { /* A registration failure must not revoke an already-verified chat session. */ }
    }
    func logoutEveryDevice() async throws {
        let identity = contextVersion
        try await accountDataService().logoutAll()
        guard identity == contextVersion else { throw CancellationError() }
        await signOut()
    }
}

extension AppModel {
    var personalMemory: PersonalMemory {
        get { preferences.personalMemory(owner: owner) }
        set { objectWillChange.send(); preferences.setPersonalMemory(newValue, owner: owner) }
    }

    /// Saves a line from the conversation as a remembered fact and says what happened.
    func remember(_ text: String) {
        var memory = personalMemory
        switch memory.remember(text) {
        case .saved:
            if !memory.enabled { memory.enabled = true }
            personalMemory = memory
            banner = L10n.text("已添加到记忆")
        case .duplicate: banner = L10n.text("记忆中已有这条内容")
        case .full: banner = L10n.text("记忆已满，请先在设置中删除一些")
        case .empty: break
        }
    }

    /// Looks at the account's access at most every 30 minutes and shows the reminder near a promotion's end.
    func refreshPromotionNotice(force: Bool = false) async {
        guard canUseAccount else { promotionNotice = nil; return }
        let identity = contextVersion, owner = owner
        if !force, let checked = promotionCheckedAt, checked.owner == owner, Date().timeIntervalSince(checked.date) < 1800 {
            if let notice = promotionNotice, notice.endsAt <= Date() { promotionNotice = nil }
            return
        }
        guard let quota = try? await accountDataService().quota(), identity == contextVersion else { return }
        promotionCheckedAt = (owner, Date())
        promotionNotice = PromotionNotice.evaluate(quota.subscription, dismissed: preferences.dismissedPromotionNotices)
    }

    func dismissPromotionNotice() {
        guard let notice = promotionNotice else { return }
        preferences.dismissedPromotionNotices.insert(notice.id)
        promotionNotice = nil
    }

    func restoreCloudPreference() { cloudSyncEnabled = preferences.cloudSyncEnabled(owner: owner) }
    func synchronizeCloud() async {
        guard canUseAccount, cloudSyncEnabled, !cloudSyncing, !isGenerating, !isVoiceBusy, let conversationSync, let store else { return }
        let identity = contextVersion, currentOwner = owner
        cloudSyncing = true; cloudSyncError = nil
        defer { cloudSyncing = false }
        do {
            let local = try await exportConversationRecords(all:true)
            let deleted = try await store.deletedIDs(owner:currentOwner)
            let draft = SyncedDraft(id:preferences.deviceID + "-" + syncDraftID,owner:currentOwner,conversationID:conversation?.id,modelID:selectedChatModel?.id,text:self.draft,attachments:draftAttachments,updatedAt:draftUpdatedAt)
            let images = self.images, uploads = self.uploads
            let result = try await conversationSync.synchronize(owner:currentOwner,conversations:local,deletedIDs:deleted,draft:draft) { reference in
                if reference.generated { return try await images.data(id:reference.id,owner:currentOwner) }
                guard let item = reference.attachment else { throw ChatError.storage }
                return try await uploads.bytes(item,owner:currentOwner)
            }
            guard identity == contextVersion, cloudSyncEnabled, !isGenerating else { throw CancellationError() }
            for id in result.deletedIDs { try await store.delete(id:id,owner:currentOwner) }
            for value in result.conversations {
                let current = try await store.load(id:value.id,owner:currentOwner)
                if current?.messages.contains(where: { $0.status == .streaming }) == true { continue }
                if let current, current == value { continue }
                try await store.save(value)
                if conversation?.id == value.id { conversation = value }
            }
            if let id = conversation?.id, result.deletedIDs.contains(id) { conversation = nil }
            remoteDrafts = result.drafts.filter { $0.id != draft.id && (!$0.text.isEmpty || !$0.attachments.isEmpty) }.sorted { $0.updatedAt > $1.updatedAt }
            await conversationSync.acknowledge(owner:currentOwner,token:result.token)
            await loadHistory(reset:true)
        } catch {
            if identity == contextVersion, !(error is CancellationError) { cloudSyncError = error.localizedDescription }
        }
    }
    func useSyncedDraft(_ value: SyncedDraft) async {
        guard value.owner == owner, !isGenerating, canUseAccount else { return }
        if let id = value.conversationID { await openConversation(id) } else { await newConversation() }
        draft = value.text; draftAttachments = value.attachments; sheet = nil; requestComposerFocus()
    }
}


// MARK: - Chat-history sync with Covey for desktop

struct HistorySyncViewState: Equatable {
    struct Device: Equatable, Identifiable {
        let id: String; let name: String; let platform: String; let trusted: Bool; let current: Bool; let code: String?
    }
    var enabled = false
    var joined = false
    var code = ""
    var devices: [Device] = []
    var bytes = 0
    var limit = 0
    var lastSync: Date?
    var error: String?
}

extension AppModel {
    private var historySyncDevice: String { "ios-" + preferences.deviceID.lowercased() }
    private var historySyncOwnerKey: String {
        Data(SHA256.hash(data: Data(owner.utf8))).base64URL.prefix(24).description
    }
    private var historySyncStateURL: URL {
        URL.applicationSupportDirectory.appending(path: "Covey/history-sync/\(historySyncOwnerKey).json")
    }
    private func loadHistorySyncState() -> HistorySyncState {
        (try? JSONDecoder().decode(HistorySyncState.self, from: Data(contentsOf: historySyncStateURL))) ?? HistorySyncState()
    }
    private func saveHistorySyncState(_ state: HistorySyncState) {
        try? FileManager.default.createDirectory(at: historySyncStateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(state).write(to: historySyncStateURL, options: [.atomic, .completeFileProtection])
    }
    /// The device's P-256 key and the account's sync key live in the Keychain, per account.
    private func historySyncPrivateKey() throws -> P256.KeyAgreement.PrivateKey {
        let name = "history-sync.device." + historySyncOwnerKey
        if let saved = try credentials.string(for: name), let raw = Data(base64URL: saved),
           let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) { return key }
        let key = P256.KeyAgreement.PrivateKey()
        try credentials.set(key.rawRepresentation.base64URL, for: name)
        return key
    }
    private func historySyncKey() -> Data? {
        (try? credentials.string(for: "history-sync.key." + historySyncOwnerKey)).flatMap { $0 }.flatMap { Data(base64URL: $0) }
    }
    private func setHistorySyncKey(_ key: Data?) throws {
        try credentials.set(key?.base64URL, for: "history-sync.key." + historySyncOwnerKey)
    }
    private func historySyncAPI() throws -> HistorySyncAPI {
        let service = try accountSecurityService()
        return HistorySyncAPI(client: client, baseURL: service.baseURL, token: service.token, device: historySyncDevice)
    }

    func refreshHistorySyncStatus() async {
        let state = loadHistorySyncState()
        var view = historySync
        view.enabled = state.enabled
        view.joined = state.enabled && historySyncKey() != nil
        view.lastSync = state.lastSync
        if let key = try? historySyncPrivateKey() { view.code = HistorySyncCrypto.pairingCode(HistorySyncCrypto.publicKey(key)) }
        guard state.enabled, canUseAccount else { historySync = view; return }
        do {
            let remote = try await historySyncAPI().status()
            view.bytes = remote.bytes; view.limit = remote.limit
            view.devices = remote.devices.map { device in
                .init(id: device.device_id, name: device.name, platform: device.platform, trusted: device.trusted,
                      current: device.device_id == historySyncDevice, code: device.trusted ? nil : HistorySyncCrypto.pairingCode(device.public_key))
            }
            view.error = nil
        } catch { view.error = error.localizedDescription }
        historySync = view
    }

    /// Creates the account's sync space, or asks a device that already syncs to approve this one.
    func enableHistorySync() async {
        guard canUseAccount else { return }
        do {
            let api = try historySyncAPI()
            let privateKey = try historySyncPrivateKey()
            let publicKey = HistorySyncCrypto.publicKey(privateKey)
            let name = UIDevice.current.name
            let remote = try await api.status()
            if !remote.enabled {
                let key = HistorySyncCrypto.newSyncKey()
                try await api.setup(publicKey: publicKey, keyCheck: HistorySyncCrypto.keys(key).keyCheck, name: name)
                try setHistorySyncKey(key)
            } else {
                try await api.register(publicKey: publicKey, name: name)
                if let key = historySyncKey(), HistorySyncCrypto.keys(key).keyCheck != remote.keyCheck { try setHistorySyncKey(nil) }
            }
            var state = HistorySyncState(); state.enabled = true
            saveHistorySyncState(state)
            await refreshHistorySyncStatus()
            await synchronizeHistory()
        } catch { historySync.error = error.localizedDescription }
    }

    func approveHistorySyncDevice(_ id: String) async {
        do {
            let api = try historySyncAPI()
            guard let key = historySyncKey(), let target = try await api.status().devices.first(where: { $0.device_id == id }) else { return }
            let privateKey = try historySyncPrivateKey()
            let wrapped = try HistorySyncCrypto.wrap(key, privateKey: privateKey, targetPublicKey: target.public_key, targetDevice: target.device_id)
            try await api.approve(target: target, wrapped: wrapped, senderKey: HistorySyncCrypto.publicKey(privateKey))
        } catch { historySync.error = error.localizedDescription }
        await refreshHistorySyncStatus()
    }

    func removeHistorySyncDevice(_ id: String) async {
        do { try await historySyncAPI().remove(id) } catch { historySync.error = error.localizedDescription }
        await refreshHistorySyncStatus()
    }

    /// Stops syncing on this iPhone; `erase` also deletes the encrypted copy for every device.
    func disableHistorySync(erase: Bool) async {
        do {
            let api = try historySyncAPI()
            if erase { try await api.reset() } else { try? await api.remove(historySyncDevice) }
        } catch { historySync.error = error.localizedDescription }
        try? setHistorySyncKey(nil)
        saveHistorySyncState(HistorySyncState())
        await refreshHistorySyncStatus()
    }

    /// A message for a task that runs in Covey for desktop: it is sent there, not to a model here.
    func sendToDesktopTask() {
        guard canSend, var current = conversation, current.isDesktopTask else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = ChatMessage(role: .user, text: text)
        message.syncFrom = "ios"; message.syncPending = true
        current.messages.append(message)
        touch(&current)
        conversation = current
        draft = ""
        draftEpoch = UUID()
        Task { await save(current); await synchronizeHistory() }
    }

    private func localHistoryRecords() async throws -> [String: HistorySyncRecord] {
        var out: [String: HistorySyncRecord] = [:]
        for value in try await exportConversationRecords(all: true) {
            let conv = value.syncRemoteID ?? value.id.uuidString.lowercased()
            out["c:\(conv)"] = HistorySyncRecord(t: "c", id: conv, title: value.title, origin: value.syncOrigin ?? "ios",
                kind: value.isDesktopTask ? "task" : "chat", createdAt: HistorySyncRecord.string(value.createdAt), updatedAt: HistorySyncRecord.string(value.updatedAt))
            for message in value.messages where message.role != .tool && message.status != .streaming {
                guard !message.text.isEmpty || message.syncTools != nil else { continue }
                let id = message.syncRemoteID ?? message.id.uuidString.lowercased()
                out["m:\(conv):\(id)"] = HistorySyncRecord(t: "m", id: id, conv: conv, role: message.role.rawValue, text: String(message.text.prefix(60_000)),
                    tools: message.syncTools, from: message.syncFrom ?? "ios", status: message.status == .failed ? "error" : nil,
                    run: message.syncPending == true ? true : nil, createdAt: HistorySyncRecord.string(message.createdAt),
                    updatedAt: HistorySyncRecord.string(message.createdAt))
            }
        }
        return out
    }

    private func applyHistoryRecord(_ record: HistorySyncRecord) async throws {
        guard let store else { return }
        if record.t == "c" {
            let id = historySyncUUID(record.id)
            var value = try await store.load(id: id, owner: owner) ?? {
                var created = Conversation(owner: owner, title: record.title ?? "", modelID: selectedChatModel?.id ?? selectedModelID ?? OfficialChatPolicy.selectionID)
                created.id = id
                created.createdAt = HistorySyncRecord.date(record.createdAt) ?? Date()
                created.syncOrigin = record.origin == "desktop" ? "desktop" : nil
                created.syncRemoteID = UUID(uuidString: record.id) == nil ? record.id : nil
                return created
            }()
            if let title = record.title, !title.isEmpty { value.title = String(title.prefix(120)) }
            value.updatedAt = max(value.updatedAt, HistorySyncRecord.date(record.updatedAt) ?? value.updatedAt)
            try await store.save(value)
            if conversation?.id == value.id, conversation?.messages.contains(where: { $0.status == .streaming }) != true { conversation = value }
            return
        }
        guard record.t == "m", let conv = record.conv, var value = try await store.load(id: historySyncUUID(conv), owner: owner),
              !value.messages.contains(where: { $0.status == .streaming }) else { return }
        let localID = historySyncUUID(record.id)
        let role: MessageRole = record.role == "assistant" ? .assistant : .user
        if let index = value.messages.firstIndex(where: { $0.id == localID }) {
            // Another device edited its own message; this device's own messages are never rewritten.
            guard value.messages[index].syncFrom != nil, value.messages[index].syncFrom != "ios" || record.from == "ios",
                  value.messages[index].text != (record.text ?? "") || value.messages[index].syncTools != record.tools else { return }
            value.messages[index].text = record.text ?? ""
            value.messages[index].syncTools = record.tools
        } else {
            var message = ChatMessage(role: role, text: record.text ?? "")
            message.id = localID
            message.createdAt = HistorySyncRecord.date(record.createdAt) ?? Date()
            message.status = record.status == "error" ? .failed : .complete
            message.syncRemoteID = UUID(uuidString: record.id) == nil ? record.id : nil
            message.syncFrom = record.from ?? "desktop"
            message.syncTools = record.tools
            message.syncPending = record.run == true ? true : nil
            value.messages.append(message)
            value.messages.sort { $0.createdAt < $1.createdAt }
        }
        touch(&value)
        try await store.save(value)
        if conversation?.id == value.id { conversation = value }
    }

    private func applyHistoryTombstone(_ recordKey: String) async throws {
        guard let store else { return }
        let parts = recordKey.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count >= 2 else { return }
        let conversationID = historySyncUUID(parts[1])
        if parts[0] == "c" {
            try await store.delete(id: conversationID, owner: owner)
            if conversation?.id == conversationID { conversation = nil }
            return
        }
        guard parts.count == 3, var value = try await store.load(id: conversationID, owner: owner),
              !value.messages.contains(where: { $0.status == .streaming }) else { return }
        let localID = historySyncUUID(parts[2])
        guard value.messages.contains(where: { $0.id == localID }) else { return }
        value.messages.removeAll { $0.id == localID }
        touch(&value)
        try await store.save(value)
        if conversation?.id == value.id { conversation = value }
    }

    /// Pulls and applies other devices' changes, then pushes this iPhone's. Safe to call often.
    func synchronizeHistory() async {
        var state = loadHistorySyncState()
        guard state.enabled, canUseAccount, !historySyncRunning, !isGenerating, store != nil else { return }
        historySyncRunning = true
        defer { historySyncRunning = false }
        let identity = contextVersion
        do {
            let api = try historySyncAPI()
            if historySyncKey() == nil {
                guard let grant = try? await api.grant() else { await refreshHistorySyncStatus(); return }
                let key = try HistorySyncCrypto.unwrap(grant.wrapped, privateKey: try historySyncPrivateKey(), senderPublicKey: grant.senderKey, device: historySyncDevice)
                guard try await api.status().keyCheck == HistorySyncCrypto.keys(key).keyCheck else {
                    historySync.error = L10n.text("同步密钥校验失败，请在已同步的设备上重新确认。"); return
                }
                try setHistorySyncKey(key)
            }
            guard let key = historySyncKey() else { return }
            let keys = HistorySyncCrypto.keys(key)
            // Pull.
            var byID = Dictionary(uniqueKeysWithValues: state.records.map { ($0.value.id, $0.key) })
            var applied = Set<String>()
            while true {
                let page = try await api.pull(since: state.since)
                guard identity == contextVersion else { return }
                for item in page.items {
                    if item.deleted == true {
                        if let recordKey = byID[item.id] {
                            try await applyHistoryTombstone(recordKey)
                            state.records[recordKey] = nil; byID[item.id] = nil
                        }
                        continue
                    }
                    guard let payload = item.payload, let record = try? keys.open(payload, id: item.id),
                          keys.recordID(record.recordKey) == item.id else { continue }
                    if state.records[record.recordKey]?.hash == record.digest { continue }
                    try await applyHistoryRecord(record)
                    state.records[record.recordKey] = .init(id: item.id, hash: record.digest)
                    byID[item.id] = record.recordKey
                    applied.insert(record.recordKey)
                }
                state.since = page.seq
                if !page.more { break }
            }
            // Push: anything that differs from what was last exchanged, and tombstones for what is gone.
            let local = try await localHistoryRecords()
            for recordKey in applied { if let value = local[recordKey] { state.records[recordKey]?.hash = value.digest } }
            var outgoing: [(String, HistorySyncAPI.Item, String?)] = []
            let now = HistorySyncRecord.string(Date())
            for (recordKey, value) in local where state.records[recordKey]?.hash != value.digest {
                var stamped = value
                stamped.updatedAt = now
                let id = state.records[recordKey]?.id ?? keys.recordID(recordKey)
                outgoing.append((recordKey, .init(id: id, payload: try keys.seal(stamped, id: id)), value.digest))
            }
            for (recordKey, known) in state.records where local[recordKey] == nil {
                outgoing.append((recordKey, .init(id: known.id, deleted: true), nil))
            }
            for start in stride(from: 0, to: outgoing.count, by: 100) {
                let slice = Array(outgoing[start..<min(start + 100, outgoing.count)])
                try await api.push(slice.map(\.1))
                for (recordKey, item, digest) in slice { state.records[recordKey] = digest.map { .init(id: item.id, hash: $0) } }
            }
            state.lastSync = Date()
            saveHistorySyncState(state)
            historySync.error = nil
            if !applied.isEmpty { await loadHistory(reset: true) }
        } catch {
            saveHistorySyncState(state)
            if !(error is CancellationError) { historySync.error = error.localizedDescription }
        }
        await refreshHistorySyncStatus()
    }
}
