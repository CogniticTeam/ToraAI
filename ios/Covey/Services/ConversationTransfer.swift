import Foundation

enum ConversationTransfer {
    static let maximumBytes = 64 * 1024 * 1024
    struct Asset: Codable, Sendable {
        var id: UUID
        var generated: Bool
        var attachment: ChatAttachment?
        var data: Data
    }
    struct PortableMessage: Codable, Sendable {
        var role: String
        var content: String
        var timestamp: String
    }
    struct Archive: Codable, Sendable {
        var format = "tora-chat"
        var version = 1
        var title: String
        var messages: [PortableMessage]
        var conversations: [Conversation]
        var assets: [Asset]
    }
    static func archive(_ conversations: [Conversation], assets: [Asset]) throws -> Data {
        var cleaned = conversations
        for index in cleaned.indices {
            cleaned[index].owner = ""
            cleaned[index].officialPluginIDs = nil
            for message in cleaned[index].messages.indices {
                cleaned[index].messages[message].serverToolCalls = nil
                if var versions = cleaned[index].messages[message].replyVersions {
                    for index in versions.indices { versions[index].serverToolCalls = nil }
                    cleaned[index].messages[message].replyVersions = versions
                }
            }
        }
        let formatter = ISO8601DateFormatter()
        let portable = cleaned.first?.messages.filter { $0.role != .tool }.map { PortableMessage(role: $0.role.rawValue, content: $0.text, timestamp: formatter.string(from: $0.createdAt)) } ?? []
        let envelope = Archive(title: cleaned.first?.title ?? "Covey", messages: portable, conversations: cleaned, assets: assets)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(envelope)
        guard data.count <= maximumBytes else { throw ChatError.invalidResponse(L10n.text("导出内容超过 64 MB，请减少会话数量。")) }
        return data
    }
    static func decode(_ data: Data, owner: String, modelID: String) throws -> Archive {
        guard data.count <= maximumBytes else { throw ChatError.invalidResponse(L10n.text("单次导入最大 64 MB。")) }
        if var archive = try? JSONDecoder().decode(Archive.self, from: data), archive.format == "tora-chat" {
            guard archive.version == 1, archive.conversations.count <= 1000, archive.assets.count <= 1000, Set(archive.assets.map(\.id)).count == archive.assets.count else { throw ChatError.invalidResponse(L10n.text("不支持此备份格式。")) }
            for i in archive.conversations.indices {
                archive.conversations[i].owner = owner
                guard archive.conversations[i].messages.count <= 20000, archive.conversations[i].messages.allSatisfy({ $0.role != .tool }) else { throw ChatError.storage }
            }
            return archive
        }
        var rows: [[String: Any]] = []
        if let object = try? JSONSerialization.jsonObject(with: data) {
            if let root = object as? [String: Any] { rows = root["messages"] as? [[String: Any]] ?? root["entries"] as? [[String: Any]] ?? [root] }
            else { rows = object as? [[String: Any]] ?? [] }
        } else if let text = String(data: data, encoding: .utf8) {
            rows = text.components(separatedBy: .newlines).compactMap { line in
                guard let bytes = line.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            }
        }
        guard !rows.isEmpty, rows.count <= 200000 else { throw ChatError.invalidResponse(L10n.text("无法识别此聊天记录。")) }
        func text(_ value: Any?) -> String {
            if let text = value as? String { return text }
            return (value as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        var messages: [ChatMessage] = []
        for row in rows {
            let payload = row["payload"] as? [String: Any] ?? row
            let item = payload["item"] as? [String: Any] ?? payload
            let body = row["message"] as? [String: Any] ?? item
            var role = body["role"] as? String ?? row["type"] as? String
            if item["type"] as? String == "UserMessage" || payload["type"] as? String == "user_message" { role = "user" }
            if item["type"] as? String == "AgentMessage" || payload["type"] as? String == "agent_message" { role = "assistant" }
            guard let role, ["user","assistant"].contains(role), payload["phase"] as? String != "analysis", item["phase"] as? String != "analysis" else { continue }
            let content = text(body["content"] ?? body["text"] ?? payload["message"])
            guard !content.isEmpty, content.utf8.count <= 2_000_000 else { continue }
            let message = ChatMessage(role: role == "user" ? .user : .assistant, text: content)
            if messages.last?.role == message.role && messages.last?.text == message.text { continue }
            messages.append(message)
        }
        guard !messages.isEmpty, messages.count <= 20000 else { throw ChatError.invalidResponse(L10n.text("无法识别此聊天记录。")) }
        let conversation = Conversation(owner: owner, title: String(messages.first!.text.prefix(40)), modelID: modelID, messages: messages)
        return Archive(title: conversation.title, messages: [], conversations: [conversation], assets: [])
    }
    static func markdown(_ conversations: [Conversation]) -> String {
        conversations.map { conversation in
            "# " + conversation.title + "\n\n" + conversation.messages.filter { $0.role != .tool }.map {
                "## " + ($0.role == .user ? "User" : "Assistant") + "\n\n" + $0.text + "\n" + ($0.attachments ?? []).map { "[Attachment: \($0.name)]" }.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }.joined(separator: "\n\n---\n\n")
    }
}
