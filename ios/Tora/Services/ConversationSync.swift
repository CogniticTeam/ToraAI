import Foundation

struct SyncedDraft: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var owner: String
    var conversationID: UUID?
    var modelID: String?
    var text: String
    var attachments: [ChatAttachment]
    var updatedAt: Date
}
struct SyncAssetReference: Codable, Sendable {
    var id: UUID
    var generated: Bool
    var attachment: ChatAttachment?
}
struct ConversationSyncResult: Sendable {
    var conversations: [Conversation]
    var deletedIDs: [UUID]
    var drafts: [SyncedDraft]
    var token: Data?
}
protocol ConversationSyncing: Sendable {
    func synchronize(owner: String, conversations: [Conversation], deletedIDs: [UUID], draft: SyncedDraft,
                     loadAsset: @escaping @Sendable (SyncAssetReference) async throws -> Data) async throws -> ConversationSyncResult
    func acknowledge(owner: String, token: Data?) async
    func fetchAsset(id: UUID, owner: String) async throws -> Data
    func queueErasure(owner: String) async
    func erase(owner: String) async throws
}
enum ConversationSyncMerge {
    static func merge(_ local: Conversation, _ remote: Conversation) throws -> Conversation {
        guard local.id == remote.id, local.owner == remote.owner else { throw ChatError.credentials }
        guard Set(local.messages.map(\.id)).count == local.messages.count, Set(remote.messages.map(\.id)).count == remote.messages.count else { throw ChatError.storage }
        if local == remote { return local }
        let remoteWins: Bool
        if remote.updatedAt == local.updatedAt {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let localData = try encoder.encode(local)
            let remoteData = try encoder.encode(remote)
            remoteWins = localData.lexicographicallyPrecedes(remoteData)
        } else {
            remoteWins = remote.updatedAt > local.updatedAt
        }
        let latest = remoteWins ? remote : local
        var result = latest
        var messages = Dictionary(uniqueKeysWithValues: local.messages.map { ($0.id,$0) })
        for message in remote.messages {
            if let existing = messages[message.id], existing != message {
                var picked = remoteWins ? message : existing
                if picked.role == .assistant {
                    var versions = picked.replyVersions ?? [picked.replySnapshot(id: picked.id)]
                    let other = remoteWins ? existing : message
                    let candidates = other.replyVersions ?? [other.replySnapshot(id: other.id)]
                    for version in candidates where !versions.contains(where: { $0.id == version.id }) { versions.append(version) }
                    picked.replyVersions = versions
                }
                messages[message.id] = picked
            } else { messages[message.id] = message }
        }
        let order = Dictionary(uniqueKeysWithValues: latest.messages.enumerated().map { ($0.element.id,$0.offset) })
        result.messages = messages.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            if let left = order[$0.id], let right = order[$1.id] { return left < right }
            if $0.role != $1.role { return $0.role == .user }
            return $0.id.uuidString < $1.id.uuidString
        }
        if result == latest { return latest }
        result.revision = max(local.revision, remote.revision) + 1
        return result
    }
}
