
import Foundation

// Retain the stored values for conversations saved by earlier app versions.
enum ChatWorkspace: String, Codable, Sendable {
    case chat, writing, images
}
import CoreGraphics

enum AppAppearance: String, CaseIterable, Codable, Sendable {
    case system, light, dark

    var title: String {
        switch self {
        case .system: L10n.text("跟随系统")
        case .light: L10n.text("浅色")
        case .dark: L10n.text("深色")
        }
    }
}

enum ModelSource: String, Codable, Sendable {
    case official, custom
    case chatGPT = "chatgpt"
    case appleLocal, appleCloud

    var selectionLabel: String {
        switch self {
        case .official: L10n.text("官方")
        case .custom: L10n.text("自定义")
        case .chatGPT: "ChatGPT"
        case .appleLocal, .appleCloud: "Apple"
        }
    }
}

enum OfficialChatPolicy {
    static let modelID = "deepseek-flash"
    static let selectionID = "official-deepseek-flash"
    static let deepSeekProID = "deepseek-v4-pro"
    static let modelIDs: Set<String> = [modelID, deepSeekProID]

    static func allowedIDs(for edition: CoveyServiceEdition?) -> Set<String> {
        switch edition {
        case .china: [modelID]
        case .global: modelIDs
        case nil: [modelID]
        }
    }
}

struct ComposerThinkingStep: Identifiable, Equatable {
    let title: String
    let effort: String?
    let modelID: String?
    var id: String { (modelID ?? "") + ":" + (effort ?? "none") }

    static var deepSeek: [Self] {
        [
            .init(title: L10n.text("关闭"), effort: nil, modelID: OfficialChatPolicy.modelID),
            .init(title: L10n.text("轻度"), effort: "low", modelID: OfficialChatPolicy.modelID),
            .init(title: L10n.text("中"), effort: "high", modelID: OfficialChatPolicy.modelID),
            .init(title: L10n.text("高"), effort: "max", modelID: OfficialChatPolicy.modelID),
            .init(title: L10n.text("最高"), effort: "max", modelID: OfficialChatPolicy.deepSeekProID),
        ]
    }

    static var reasoning: [Self] {
        [
            .init(title: L10n.text("轻度"), effort: "low", modelID: nil),
            .init(title: L10n.text("中"), effort: "medium", modelID: nil),
            .init(title: L10n.text("高"), effort: "high", modelID: nil),
            .init(title: L10n.text("极高"), effort: "xhigh", modelID: nil),
            .init(title: "Max", effort: "max", modelID: nil),
        ]
    }
}

enum ConversationSearchIntent {
    case automatic, requested, disabled

    init(_ prompt: String, privatePlugins: Bool = false) {
        let text = prompt.lowercased()
        if ["不要联网", "不用联网", "禁止联网", "不要搜索", "无需搜索", "do not browse", "don't browse", "without web search", "no web search"].contains(where: text.contains) {
            self = .disabled
        } else if ["联网", "上网查", "搜索网页", "search the web", "search online", "browse the web", "verify online"].contains(where: text.contains)
                    || (!privatePlugins && ["帮我搜", "搜索一下", "请搜索", "查一下", "查证", "查最新", "look up"].contains(where: text.contains)) {
            self = .requested
        } else {
            self = .automatic
        }
    }
}

struct ChatModel: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let model: String
    let source: ModelSource
    let baseURL: String?
    let efforts: [String]
    let allowed: Bool
    var providerID: String? = nil
    var inputTypes: [String]? = nil
    var isRetiredDoubao: Bool { RetiredDoubao.matches(id) || RetiredDoubao.matches(model) || RetiredDoubao.matches(providerID ?? "") || RetiredDoubao.endpoint(baseURL) }
    var isGPTModel: Bool { Self.isGPTModelID(model) || Self.isGPTModelID(id) }

    static func isGPTModelID(_ identifier: String) -> Bool {
        identifier.range(of: #"(^|[^a-z0-9])(?:chat)?gpt(?:$|[-_.0-9])"#,
                         options: [.regularExpression, .caseInsensitive]) != nil
    }
    var contextInputLimit: Int { source == .appleLocal ? 2000 : source == .official ? 48000 : source == .chatGPT ? 32000 : 8000 }
    var media: MediaCapabilities {
        var result = MediaCapabilities.resolve(model: model, types: inputTypes)
        if model == OfficialChatPolicy.modelID && supportsDeepSeekFeatures && (source == .official || result.canUpload) {
            result.files = true; result.documentParsing = true
        }
        return result
    }
    var supportsDeepSeekFeatures: Bool {
        guard model == OfficialChatPolicy.modelID || (source == .official && model == OfficialChatPolicy.deepSeekProID) else { return false }
        if source == .official { return true }
        guard source == .custom, let baseURL, let url = URL(string: baseURL), url.scheme == "https", url.host == "api.deepseek.com" else { return false }
        return ["", "/", "/v1", "/v1/"].contains(url.path) && url.user == nil && url.password == nil
    }

    var supportsThinkingToggle: Bool { supportsDeepSeekFeatures }

    var sourceLabel: String {
        switch source {
        case .official: L10n.text("官方模型")
        case .custom: L10n.text("自定义 · 仅此设备")
        case .chatGPT: L10n.text("ChatGPT 账户额度")
        case .appleLocal: L10n.text("Apple · 本机")
        case .appleCloud: "Apple · Private Cloud Compute"
        }
    }
}

struct CustomModel: Identifiable, Codable, Equatable, Sendable {
    var id = "custom-" + UUID().uuidString.lowercased()
    var name: String
    var model: String
    var baseURL: String
    var providerID: String? = nil
    var enabled: Bool? = nil
    var credentialID: String? = nil
    var inputTypes: [String]? = nil

    var option: ChatModel {
        let native = model == OfficialChatPolicy.modelID && URL(string: baseURL)?.host == "api.deepseek.com"
        return ChatModel(id: id, name: name, model: model, source: .custom, baseURL: baseURL, efforts: native ? ["low", "high", "max"] : [], allowed: enabled != false, providerID: providerID, inputTypes: inputTypes)
    }
}

struct AccountProfile: Codable, Equatable, Sendable {
    let id: Int
    let email: String
    let username: String?
    let banned: Bool?
    let banReason: String?
    var avatar: String? = nil

    var displayName: String {
        if let username, !username.isEmpty { return username }
        return email.components(separatedBy: "@").first ?? email
    }
}

enum MessageRole: String, Codable, Sendable {
    case user, assistant, tool
}

enum MessageStatus: String, Codable, Sendable {
    case streaming, complete, stopped, failed
}

// Retained to decode and round-trip conversation history from older releases.
struct LegacyPluginActivity: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case running, complete, failed }
    let id: UUID
    let plugin: String
    let tool: String
    let status: Status
    let detail: String?
}

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var role: MessageRole
    var text = ""
    var reasoning = ""
    var createdAt = Date()
    var status: MessageStatus = .complete
    var error: String?
    var finishReason: String?
    var imageID: UUID?
    var attachments: [ChatAttachment]?
    var latestReminder: String?
    var serverToolCalls: [JSONValue]?
    var citations: [ChatCitation]?
    var replyVersions: [AssistantReplyVersion]?
    var selectedReplyVersion: Int?
    var responseModelID: String?
    var feedback: ReplyFeedback?
    var imageGeneration: Bool?
    var reasoningComplete: Bool?
    var searchProgress: SearchProgress?
    var activityTrace: ReplyActivityTrace?
    var pluginActivities: [LegacyPluginActivity]?
    var tokenUsage: ChatTokenUsage?
    /// Chat-history sync: the id on the device that wrote the message when it is not a UUID,
    /// which device wrote it, the tools a desktop reply used, and a message still waiting for
    /// Covey for desktop to run it.
    var syncRemoteID: String?
    var syncFrom: String?
    var syncTools: String?
    var syncPending: Bool?
}

struct Conversation: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var owner: String
    var title: String
    var modelID: String
    var reasoningEffort: String?
    var createdAt = Date()
    var updatedAt = Date()
    var revision = 0
    var messages: [ChatMessage] = []
    var thinkingEnabled: Bool?
    var webSearchEnabled: Bool?
    var userRenamed: Bool?
    var titleGenerated: Bool?
    var contextSummary: String?
    var contextSummaryThrough: UUID?
    var contextEstimatedTokens: Int?
    var policyClosed: Bool?
    var policyReason: String?
    var agentID: String?
    var agentName: String?
    var agentPrompt: String?
    // Older conversations can contain private plugin results in their history.
    var officialPluginIDs: [String]?
    var workspace: ChatWorkspace?
    var inputMode: ChatWorkspace?
    var imageModelID: String?
    /// "desktop" for a task that runs in Covey for desktop; its replies come from there.
    var syncOrigin: String?
    /// The conversation's id on the device that created it, when that is not this UUID.
    var syncRemoteID: String?

    var isDesktopTask: Bool { syncOrigin == "desktop" }

    var summary: ConversationSummary {
        ConversationSummary(
            id: id, title: title,
            preview: messages.last(where: { !$0.text.isEmpty })?.text.replacingOccurrences(of: "\n", with: " ").prefix(120).description ?? "",
            modelID: modelID, createdAt: createdAt, updatedAt: updatedAt, revision: revision
        )
    }
}

struct ConversationSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let preview: String
    let modelID: String
    let createdAt: Date
    let updatedAt: Date
    let revision: Int
}

struct WireMessage: Encodable, Equatable, Sendable {
    let role: MessageRole
    var rolePrompt: String? = nil
    var personalPrompt: String? = nil
    var content: String
    var attachments: [WireAttachment] = []
    var latestReminder: String? = nil
    var serverToolCalls: [JSONValue]? = nil
    var reasoning: String? = nil
    var hasWebContext = false
    var toolCalls: [ChatToolCall]? = nil
    var toolCallID: String? = nil
    var providerContext: [JSONValue]? = nil

    func expandingTextDocuments() throws -> Self {
        guard attachments.contains(where: \.isTextDocument) else { return self }
        guard role == .user else { throw ChatError.invalidResponse(L10n.text("附件只能放在用户消息中。")) }
        var paragraphs = content.isEmpty ? [] : [content]
        for item in attachments where item.isTextDocument {
            guard let text = String(data: item.data, encoding: .utf8) else { throw ChatError.invalidResponse(L10n.text("文本文件必须使用 UTF-8 编码。")) }
            paragraphs.append("[文件：\(item.name)]\n\(text)")
        }
        var expanded = self
        expanded.content = paragraphs.joined(separator: "\n\n")
        expanded.attachments = attachments.filter { !$0.isTextDocument }
        return expanded
    }

    func encode(to encoder: Encoder) throws {
        enum Keys: String, CodingKey { case role, content; case serverToolCalls = "server_tool_calls"; case reasoning = "reasoning_content"; case toolCalls = "tool_calls"; case toolCallID = "tool_call_id"; case providerContext = "tora_response_items" }
        var container = encoder.container(keyedBy: Keys.self)
        try container.encode(role, forKey: .role)
        if role == .tool { try container.encodeIfPresent(toolCallID, forKey: .toolCallID) }
        if role == .assistant {
            try container.encodeIfPresent(toolCalls?.map { $0.chatValue() }, forKey: .toolCalls)
            try container.encodeIfPresent(providerContext, forKey: .providerContext)
            try container.encodeIfPresent(serverToolCalls, forKey: .serverToolCalls)
            try container.encodeIfPresent(reasoning, forKey: .reasoning)
        }
        if attachments.isEmpty { try container.encode(content, forKey: .content); return }
        guard role == .user else { throw ChatError.invalidResponse(L10n.text("附件只能放在用户消息中。")) }
        var parts: [MediaWirePart] = []
        if !content.isEmpty { parts.append(MediaWirePart(type: "text", text: content)) }
        for item in attachments {
            switch item.kind {
            case .image: parts.append(MediaWirePart(type: "image_url", image_url: .init(url: item.dataURL)))
            case .video:
                let url = item.dataURL.replacingOccurrences(of: "data:video/quicktime;", with: "data:video/mov;")
                parts.append(MediaWirePart(type: "input_video", video_url: url, fps: 1))
            case .file:
                if let fileID = item.deepSeekFileID {
                    parts.append(MediaWirePart(type: "file", file_id: fileID))
                } else if item.mimeType.hasPrefix("text/") || item.mimeType == "application/json" {
                    guard let text = String(data: item.data, encoding: .utf8) else { throw ChatError.invalidResponse(L10n.text("文本文件必须使用 UTF-8 编码。")) }
                    parts.append(MediaWirePart(type: "text", text: "[文件：\(item.name)]\n\(text)"))
                } else { parts.append(MediaWirePart(type: "file", file: .init(filename: item.name, file_data: item.dataURL))) }
            }
        }
        try container.encode(parts, forKey: .content)
    }
}

private struct MediaWirePart: Encodable {
    let type: String
    var text: String? = nil
    var image_url: ImageURL? = nil
    var video_url: String? = nil
    var fps: Int? = nil
    var file: FileContent? = nil
    var file_id: String? = nil
    struct ImageURL: Encodable { let url: String }
    struct FileContent: Encodable { let filename: String; let file_data: String }
}

enum ChatEvent: Equatable, Sendable {
    case text(String)
    case reasoning(String)
    case reasoningComplete
    case searchProgress(SearchProgress)
    case finished(String?)
    case title(String)
    case sources([ChatCitation], [JSONValue])
    case refused
    case toolCall(ChatToolCall)
    case providerContext([JSONValue])
    case usage(ChatTokenUsage)
}

struct OfficialCatalog: Decodable, Sendable {
    let models: [OfficialModel]
    let humanVerification: HumanVerification?
}

struct OfficialModel: Decodable, Sendable {
    let id: String
    let name: String
    let efforts: [String]
    let enabled: Bool
    let allowed: Bool
    let modes: [String]
    var input_modalities: [String]? = nil

    var option: ChatModel {
        ChatModel(id: "official-" + id, name: name, model: id, source: .official, baseURL: nil, efforts: efforts, allowed: allowed, inputTypes: input_modalities)
    }
}

struct HumanVerification: Decodable, Sendable {
    let required: Bool
    let verified: Bool
}

enum VerificationPurpose: String, Sendable {
    case login, register
    case trial = "free_trial"
}

enum AppSheet: String, Identifiable {
    case history, models, settings, subscription, login, verification, appleResult, agents
    var id: String { rawValue }
    var isModalSheet: Bool { self != .history && self != .login }

    func showsRootClose(confirmationOwnsTrailing: Bool) -> Bool {
        !confirmationOwnsTrailing && self != .login && self != .verification
    }
}

struct AppWindowGeometry: Equatable, Sendable {
    var width: Double
    var height: Double
    var topInset: Double = 0
    var leadingInset: Double = 0
    var bottomInset: Double = 0
    var trailingInset: Double = 0
    var isPhone: Bool = false
    var statusBarFrame: CGRect = .zero
    var occlusionFrames: [CGRect] = []
    var hasDisplayFold = false

    private var hasVerticalStatusRegion: Bool {
        let frame = statusBarFrame
        return frame.width > 0 && frame.width <= width * 0.25 && frame.height > 0
            && frame.height <= height * 0.5 && frame.minY <= topInset + 2
    }

    var hasTrailingStatusRegion: Bool {
        hasVerticalStatusRegion && statusBarFrame.maxX >= width - 2
    }

    private var hasLeadingStatusRegion: Bool {
        hasVerticalStatusRegion && statusBarFrame.minX <= 2
    }

    var isExpandedPhone: Bool {
        if hasDisplayFold { return true }
        guard width >= 680, height >= 480 else { return false }
        let trailingRail = trailingInset >= 44 && trailingInset <= width * 0.25 && leadingInset < trailingInset * 0.5
        return isPhone || hasTrailingStatusRegion || hasLeadingStatusRegion || trailingRail
    }

    func horizontalClearance(columnStart: Double, columnWidth: Double) -> AppHeaderClearance {
        guard isExpandedPhone, columnWidth > 0 else { return AppHeaderClearance() }
        let statusWidth = Double(statusBarFrame.width)
        let safeLeading = min(width * 0.25, max(0, leadingInset, hasLeadingStatusRegion ? statusWidth : 0))
        let safeTrailing = min(width * 0.25, max(0, trailingInset, hasTrailingStatusRegion ? statusWidth : 0))
        let leading = min(columnWidth, max(0, safeLeading - columnStart))
        let trailing = min(columnWidth - leading, max(0, columnStart + columnWidth - (width - safeTrailing)))
        return AppHeaderClearance(leading: leading, trailing: trailing)
    }

    /// Insets for this particular toolbar band, rather than a reserved strip down the entire screen.
    func headerClearance(columnStart: Double, columnWidth: Double) -> AppHeaderClearance {
        guard isExpandedPhone, columnWidth > 0 else { return AppHeaderClearance() }
        let band = CGRect(x: columnStart, y: topInset, width: columnWidth, height: 64)
        var result = horizontalClearance(columnStart: columnStart, columnWidth: columnWidth)
        for region in occlusionFrames {
            let intersection = band.intersection(region)
            guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { continue }
            if region.midX < band.midX {
                result.leading = max(result.leading, Double(intersection.maxX - band.minX))
            } else {
                result.trailing = max(result.trailing, Double(band.maxX - intersection.minX))
            }
        }
        return result
    }

    var headerTrailingInset: Double {
        horizontalClearance(columnStart: 0, columnWidth: width).trailing
    }
}

struct AppHeaderClearance: Equatable, Sendable {
    var leading: Double = 0
    var trailing: Double = 0
}

struct AppWindowLayout: Equatable, Sendable {
    let width: Double
    let compactHeight: Bool
    let accessibilityText: Bool
    let expandedHandset: Bool
    let headerTrailingInset: Double

    init(width: Double, compactHeight: Bool = false, accessibilityText: Bool = false,
         expandedHandset: Bool = false, headerTrailingInset: Double = 0) {
        self.width = max(0, width)
        self.compactHeight = compactHeight
        self.accessibilityText = accessibilityText
        self.expandedHandset = expandedHandset
        self.headerTrailingInset = max(0, headerTrailingInset)
    }

    var usesDockedSidebar: Bool {
        guard !accessibilityText || width >= 1000 else { return false }
        return expandedHandset ? width >= 680 : !compactHeight && width >= 720
    }

    var usesFormPresentation: Bool { (expandedHandset || !compactHeight) && width >= 600 }
    var dockedSidebarWidth: Double {
        // The reference sidebar spans 960 pixels of the 2,853-pixel window.
        (width * (960.0 / 2853.0)).rounded()
    }
    var openingGestureWidth: Double { min(width, expandedHandset ? 96 : 72) }
    var dividerGestureWidth: Double { 64 }
    var drawerWidth: Double { max(0, min(340, width * 0.78, width - 44)) }
    var historyWidth: Double { usesDockedSidebar ? dockedSidebarWidth : drawerWidth }
    var authenticationWidth: Double { min(652, width) }
    var verificationInset: Double { min(24, max(0, (width - 300) / 2)) }

    func authenticationHeight(available: Double) -> Double {
        min(860, max(0, available))
    }

    func hasDockedSidebar(collapsed: Bool) -> Bool {
        usesDockedSidebar && !collapsed
    }

    func hasOverlayHistory(open: Bool) -> Bool {
        !usesDockedSidebar && open
    }

    func historyVisible(collapsed: Bool, open: Bool) -> Bool {
        hasDockedSidebar(collapsed: collapsed) || hasOverlayHistory(open: open)
    }

    func chatWidth(sidebarCollapsed: Bool) -> Double {
        max(0, width - (hasDockedSidebar(collapsed: sidebarCollapsed) ? dockedSidebarWidth + 1 : 0))
    }

    func chatOffset(sidebarCollapsed: Bool, historyOpen: Bool) -> Double {
        if hasDockedSidebar(collapsed: sidebarCollapsed) { return dockedSidebarWidth + 1 }
        return hasOverlayHistory(open: historyOpen) ? drawerWidth : 0
    }

    func chatWidth(historyProgress: Double) -> Double {
        let progress = min(1, max(0, historyProgress))
        return usesDockedSidebar ? max(0, width - (dockedSidebarWidth + 1) * progress) : width
    }

    func chatOffset(historyProgress: Double) -> Double {
        min(1, max(0, historyProgress)) * (usesDockedSidebar ? dockedSidebarWidth + 1 : drawerWidth)
    }
}

struct AppSidebarState: Equatable, Sendable {
    var isOpen = false
    var dragProgress: Double?
    var progress: Double { dragProgress ?? (isOpen ? 1 : 0) }

    mutating func setOpen(_ value: Bool) {
        isOpen = value
        dragProgress = nil
    }

    mutating func updateDrag(translation: Double, width: Double) {
        dragProgress = SidebarDragPolicy.progress(initiallyOpen: isOpen, translation: translation, width: width)
    }

    mutating func cancelDrag() { dragProgress = nil }
}

enum SidebarDragPolicy {
    /// Decide before recognition so vertical lists, text editing and horizontal code scrolling keep their gestures.
    static func canBegin(startX: Double, startY: Double, velocityX: Double, velocityY: Double,
                         isOpen: Bool, layout: AppWindowLayout) -> Bool {
        guard startX >= 0, startX <= layout.width, startY >= 0,
              abs(velocityX) > 0, abs(velocityX) > abs(velocityY) * 1.35 else { return false }
        if isOpen {
            return velocityX < 0 && (!layout.usesDockedSidebar || startX <= layout.historyWidth + layout.dividerGestureWidth / 2)
        }
        return velocityX > 0
    }

    static func progress(initiallyOpen: Bool, translation: Double, width: Double) -> Double {
        guard width > 0 else { return initiallyOpen ? 1 : 0 }
        return min(1, max(0, (initiallyOpen ? 1 : 0) + translation / width))
    }

    static func shouldOpen(initiallyOpen: Bool, translation: Double, predictedTranslation: Double, width: Double) -> Bool {
        let actual = progress(initiallyOpen: initiallyOpen, translation: translation, width: width)
        let predicted = progress(initiallyOpen: initiallyOpen, translation: predictedTranslation, width: width)
        return (actual + predicted) / 2 >= 0.5
    }

    static func isHorizontal(x: Double, y: Double) -> Bool {
        abs(x) >= 12 && abs(x) > abs(y) * 1.2
    }
}

struct AppPresentationState: Equatable, Sendable {
    var historyOpen = false

    mutating func transition(from previous: AppSheet?, to destination: AppSheet?) -> AppSheet? {
        if destination == .history {
            historyOpen = true
        } else if destination == nil {
            if previous == .history || previous == .login {
                historyOpen = false
            } else if previous?.isModalSheet == true && historyOpen {
                return .history
            }
        }
        return destination
    }

    mutating func clearTransientHistory(current: AppSheet?) -> AppSheet? {
        historyOpen = false
        return current == .history ? nil : current
    }

    func modal(for destination: AppSheet?) -> AppSheet? {
        destination?.isModalSheet == true ? destination : nil
    }

    func dismissing(_ presented: AppSheet?, current: AppSheet?) -> AppSheet? {
        guard let presented, presented.isModalSheet, presented == current else { return current }
        return historyOpen ? .history : nil
    }
}


enum ChatError: LocalizedError, Equatable {
    case invalidURL
    case invalidResponse(String)
    case http(Int, String?, String)
    case interrupted
    case noModel
    case storage
    case credentials

    var errorDescription: String? {
        switch self {
        case .invalidURL: L10n.text("请输入有效的 HTTPS 服务地址。")
        case .invalidResponse(let message): message
        case .http(_, _, let message): message
        case .interrupted: L10n.text("连接中断，已保留收到的内容。可以重试，不会自动重复发送。")
        case .noModel: L10n.text("请先选择可用的模型。")
        case .storage: L10n.text("无法保存聊天记录，请检查设备存储空间后重试。")
        case .credentials: L10n.text("无法安全读取或保存凭据，请解锁设备后重试。")
        }
    }

    var requiresLogin: Bool {
        if case .http(401, let code, _) = self { return code != "deepseek_credentials" }
        return false
    }

    var invalidatesDeepSeekCredential: Bool {
        if case .http(_, "deepseek_credentials", _) = self { return true }
        return false
    }

    var requiresVerification: Bool {
        if case .http(403, "human_verification_required", _) = self { return true }
        return false
    }
}
