import Foundation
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
    static let doubaoID = "doubao-seed-2-1-lite-260915"
    static let modelIDs: Set<String> = [modelID, doubaoID]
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
    var media: MediaCapabilities {
        var result = MediaCapabilities.resolve(model: model, types: inputTypes)
        if supportsDeepSeekFeatures && (source == .official || result.canUpload) {
            result.files = true; result.documentParsing = true
        }
        return result
    }
    var supportsDeepSeekFeatures: Bool {
        guard model == OfficialChatPolicy.modelID else { return false }
        if source == .official { return true }
        guard source == .custom, let baseURL, let url = URL(string: baseURL), url.scheme == "https", url.host == "api.deepseek.com" else { return false }
        return ["", "/", "/v1", "/v1/"].contains(url.path) && url.user == nil && url.password == nil
    }

    var supportsDoubaoSearch: Bool { model.hasPrefix("doubao-") }
    var supportsThinkingToggle: Bool { supportsDeepSeekFeatures || (source == .official && model == OfficialChatPolicy.doubaoID) }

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
    var workspace: ChatWorkspace?
    var inputMode: ChatWorkspace?
    var imageModelID: String?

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
    var content: String
    var attachments: [WireAttachment] = []
    var latestReminder: String? = nil
    var serverToolCalls: [JSONValue]? = nil
    var reasoning: String? = nil
    var hasWebContext = false
    var writingFocus = false
    var imageGenerationContext = false
    var allowsImageTool = false
    var imageFocus = false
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
    case history, models, settings, login, verification, appleResult
    var id: String { rawValue }
    var isModalSheet: Bool { self != .history && self != .login }

    func showsRootClose(confirmationOwnsTrailing: Bool) -> Bool {
        !confirmationOwnsTrailing && (self == .history || self == .models || self == .settings || self == .appleResult)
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

    var hasTrailingStatusRegion: Bool {
        let frame = statusBarFrame
        return frame.width > 0 && frame.width <= width * 0.25 && frame.height > 0 && frame.height <= height * 0.5
            && frame.maxX >= width - 2 && frame.minY <= topInset + 2
    }

    var isExpandedPhone: Bool {
        guard width >= 680, height >= 480 else { return false }
        let trailingRail = trailingInset >= 44 && trailingInset <= width * 0.25 && leadingInset < trailingInset * 0.5
        return isPhone || hasDisplayFold || hasTrailingStatusRegion || trailingRail
    }

    func canvasWidth(available: Double) -> Double {
        let available = max(0, available)
        guard isExpandedPhone else { return available }
        let missingWidth = width - available
        return missingWidth >= 0 && missingWidth <= leadingInset + trailingInset + 2 ? width : available
    }

    /// Insets for this particular toolbar band, rather than a reserved strip down the entire screen.
    func headerClearance(columnStart: Double, columnWidth: Double) -> AppHeaderClearance {
        guard isExpandedPhone, columnWidth > 0 else { return AppHeaderClearance() }
        let band = CGRect(x: columnStart, y: topInset, width: columnWidth, height: 64)
        var result = AppHeaderClearance()
        if occlusionFrames.isEmpty {
            if columnStart < 1 { result.leading = max(0, leadingInset) }
            if columnStart + columnWidth >= width - 1 { result.trailing = headerTrailingInset }
            return result
        }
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
        guard isExpandedPhone else { return 0 }
        let statusWidth = hasTrailingStatusRegion ? Double(statusBarFrame.width) : 0
        return min(width * 0.25, max(0, trailingInset, statusWidth))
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
        expandedHandset ? min(320, max(260, (width * 0.30).rounded())) : min(320, max(260, (width * 0.28).rounded()))
    }
    var openingGestureWidth: Double { min(width, expandedHandset ? 96 : 72) }
    var dividerGestureWidth: Double { 64 }
    var drawerWidth: Double { max(0, min(340, width * 0.78, width - 44)) }
    var historyWidth: Double { usesDockedSidebar ? dockedSidebarWidth : drawerWidth }
    var authenticationWidth: Double { min(560, width) }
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
        return velocityX > 0 && (startX <= layout.openingGestureWidth || (layout.expandedHandset && startY < 64))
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
