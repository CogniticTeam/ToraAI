import Foundation

enum ReplyFeedbackReason: String, Codable, CaseIterable, Sendable {
    case unsafe, inaccurate, unhelpful, other
    var title: String {
        switch self {
        case .unsafe: L10n.text("有害 / 不安全")
        case .inaccurate: L10n.text("虚假信息")
        case .unhelpful: L10n.text("没有帮助")
        case .other: L10n.text("其他")
        }
    }
}

struct ReplyFeedback: Codable, Equatable, Sendable {
    let rating: Int
    let reasons: [ReplyFeedbackReason]
    let comment: String
    let receiptID: String
    let submittedAt: Date
}

struct AssistantReplyVersion: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var text = ""
    var reasoning = ""
    var createdAt = Date()
    var status: MessageStatus = .streaming
    var error: String?
    var finishReason: String?
    var imageID: UUID?
    var serverToolCalls: [JSONValue]?
    var citations: [ChatCitation]?
    var modelID: String?
    var feedback: ReplyFeedback?
    var reasoningComplete: Bool?
    var searchProgress: SearchProgress?
    var activityTrace: ReplyActivityTrace?
    var pluginActivities: [LegacyPluginActivity]?
    var imageGeneration: Bool?
    var tokenUsage: ChatTokenUsage?
}

extension ChatMessage {
    var replyVersionCount: Int { max(1, replyVersions?.count ?? 0) }
    var replyVersionIndex: Int { min(max(0, selectedReplyVersion ?? 0), replyVersionCount - 1) }
    var replyVersionID: UUID {
        guard let versions = replyVersions, !versions.isEmpty else { return id }
        return versions[replyVersionIndex].id
    }
    var referencedReplyImageIDs: [UUID] {
        Array(Set(([imageID] + (replyVersions ?? []).map(\.imageID)).compactMap { $0 }))
    }

    func replySnapshot(id: UUID) -> AssistantReplyVersion {
        AssistantReplyVersion(id: id, text: text, reasoning: reasoning, createdAt: createdAt, status: status,
            error: error, finishReason: finishReason, imageID: imageID, serverToolCalls: serverToolCalls,
            citations: citations, modelID: responseModelID, feedback: feedback, reasoningComplete: reasoningComplete, searchProgress: searchProgress, activityTrace: activityTrace, pluginActivities: pluginActivities, imageGeneration: imageGeneration, tokenUsage: tokenUsage)
    }

    mutating func synchronizeReplyVersion() {
        guard var versions = replyVersions, !versions.isEmpty else { return }
        let index = replyVersionIndex
        versions[index] = replySnapshot(id: versions[index].id)
        replyVersions = versions
    }

    mutating func beginReplyVersion(modelID: String) {
        synchronizeReplyVersion()
        var versions = replyVersions?.isEmpty == false ? replyVersions! : [replySnapshot(id: id)]
        let next = AssistantReplyVersion(modelID: modelID)
        versions.append(next)
        replyVersions = versions
        selectedReplyVersion = versions.count - 1
        applyReplyVersion(next)
    }

    mutating func selectReplyVersion(_ index: Int) {
        guard let versions = replyVersions, versions.indices.contains(index), status != .streaming else { return }
        synchronizeReplyVersion()
        selectedReplyVersion = index
        applyReplyVersion(replyVersions![index])
    }

    private mutating func applyReplyVersion(_ version: AssistantReplyVersion) {
        text = version.text; reasoning = version.reasoning; createdAt = version.createdAt
        status = version.status; error = version.error; finishReason = version.finishReason
        imageID = version.imageID; serverToolCalls = version.serverToolCalls; citations = version.citations
        responseModelID = version.modelID; feedback = version.feedback; tokenUsage = version.tokenUsage
        reasoningComplete = version.reasoningComplete; searchProgress = version.searchProgress; activityTrace = version.activityTrace; imageGeneration = version.imageGeneration ?? (version.imageID != nil)
        pluginActivities = version.pluginActivities
    }
}
