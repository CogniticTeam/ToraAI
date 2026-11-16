import Foundation
import CoreFoundation

struct ChatGPTDeviceFlow: Identifiable, Sendable {
    let id: String
    let userCode: String
    let verificationURL: URL
    let expiresAt: Date
    let interval: TimeInterval
}

struct ChatGPTCatalogModel: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let context: Int
    let maxOutput: Int
    let efforts: [String]
    let effortsDeclared: Bool
    let vision: Bool
}

struct ChatGPTAccountStatus: Sendable {
    let connected: Bool
    let needsReauth: Bool
    let email: String
    let models: [ChatGPTCatalogModel]
    let selectedModelIDs: [String]
}

enum ChatGPTLoginResult: Equatable, Sendable {
    case pending(interval: TimeInterval)
    case connected
}

// Deliberately separate from ChatError: an upstream 401 must never log out Tora.
// No case carries an upstream body, URL, token, or underlying localized error.
enum ChatGPTAccountError: LocalizedError, Equatable, Sendable {
    case requiresReauthentication
    case permissionDenied
    case quota
    case expired
    case network
    case invalidResponse
    case storage
    case invalidOwner
    case invalidSelection
    case noModels
    case unsupportedTools
    case interrupted
    case responseFailed
    case incomplete

    var errorDescription: String? {
        switch self {
        case .requiresReauthentication: L10n.text("ChatGPT 连接已失效，请重新连接 ChatGPT 账户。")
        case .permissionDenied: L10n.text("ChatGPT 未授权，请检查订阅权限和设备码授权设置。")
        case .quota: L10n.text("ChatGPT 账户额度不足或请求过于频繁，请稍后重试。")
        case .expired: L10n.text("ChatGPT 设备授权已取消或过期，请重新开始。")
        case .network: L10n.text("无法连接 ChatGPT，请检查网络后重试；请求不会自动重发。")
        case .invalidResponse: L10n.text("ChatGPT 返回了无效响应，已停止接收。")
        case .storage: L10n.text("无法安全读取或保存 ChatGPT 凭据，请解锁设备后重试。")
        case .invalidOwner: L10n.text("请先登录 Tora，再连接 ChatGPT 账户。")
        case .invalidSelection: L10n.text("此 ChatGPT 模型未启用或已不在账户目录中，请重新选择。")
        case .noModels: L10n.text("当前 ChatGPT 账户没有返回可用模型，请检查订阅权限。")
        case .unsupportedTools: L10n.text("ChatGPT 返回了此纯聊天客户端未启用的工具调用，已停止；不会执行任何工具。")
        case .interrupted: L10n.text("ChatGPT 响应中断，已保留收到的内容；不会自动重发。")
        case .responseFailed: L10n.text("ChatGPT 回复失败，请检查订阅权限或稍后重试。")
        case .incomplete: L10n.text("ChatGPT 回复未完成，已保留收到的内容；不会自动重发。")
        }
    }
}

enum ChatGPTProtocol {
    // These are the desktop codex-protocol.js / codex-auth.js public client identity.
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let clientVersion = "0.159.0"
    static let userCodeURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/usercode")!
    static let deviceTokenURL = URL(string: "https://auth.openai.com/api/accounts/deviceauth/token")!
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    static let verificationURL = URL(string: "https://auth.openai.com/codex/device")!
    static let callbackURL = "https://auth.openai.com/deviceauth/callback"
    static let modelsURL = URL(string: "https://chatgpt.com/backend-api/codex/models?client_version=\(clientVersion)")!
    static let responsesURL = URL(string: "https://chatgpt.com/backend-api/codex/responses")!
    static let efforts: Set<String> = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

    static func number(_ value: Any?) -> Double? {
        if let value = value as? String, let number = Double(value), number.isFinite { return number }
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    static func integer(_ value: Any?, minimum: Int, maximum: Int) -> Int? {
        guard let number = number(value), number.rounded(.towardZero) == number,
              number >= Double(minimum), number <= Double(maximum) else { return nil }
        return Int(number)
    }

    static func json(_ data: Data) throws -> Any {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024, String(data: data, encoding: .utf8) != nil else {
            throw ChatGPTAccountError.invalidResponse
        }
        do { return try JSONSerialization.jsonObject(with: data) }
        catch { throw ChatGPTAccountError.invalidResponse }
    }

    static func object(_ data: Data) throws -> [String: Any] {
        guard let object = try json(data) as? [String: Any] else { throw ChatGPTAccountError.invalidResponse }
        return object
    }

    static func models(_ data: Data) throws -> [ChatGPTCatalogModel] {
        let body = try json(data)
        let object = body as? [String: Any]
        let entries = object?["models"] ?? object?["data"] ?? object?["items"] ?? body
        let list: [Any]
        if let array = entries as? [Any] { list = array }
        else if let dictionary = entries as? [String: Any] {
            list = dictionary.keys.sorted().compactMap { id -> [String: Any]? in
                guard var value = dictionary[id] as? [String: Any] else { return nil }
                value["id"] = id
                return value
            }
        } else { throw ChatGPTAccountError.invalidResponse }
        guard list.count <= 5000 else { throw ChatGPTAccountError.invalidResponse }
        var seen: Set<String> = []
        var models: [ChatGPTCatalogModel] = []
        for entry in list {
            let value = (entry as? [String: Any]) ?? (entry as? String).map { ["id": $0] } ?? [:]
            guard let id = (value["slug"] ?? value["id"] ?? value["model"] ?? value["name"]) as? String,
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id.count <= 200,
                  id.rangeOfCharacter(from: .controlCharacters) == nil, value["visibility"] as? String != "hide",
                  seen.insert(id).inserted else { continue }
            let levels = value["supported_reasoning_levels"] as? [Any] ?? []
            var efforts: [String] = []
            for level in levels {
                if let effort = (level as? String) ?? (level as? [String: Any])?["effort"] as? String,
                   Self.efforts.contains(effort), !efforts.contains(effort) { efforts.append(effort) }
            }
            let context = integer(value["max_context_window"], minimum: 1024, maximum: 10_000_000)
                ?? integer(value["context_window"], minimum: 1024, maximum: 10_000_000) ?? 128_000
            let output = integer(value["max_output_tokens"], minimum: 1, maximum: 999_999) ?? 16_384
            let rawName = value["display_name"] as? String ?? id
            let name = rawName.rangeOfCharacter(from: .controlCharacters) == nil && !rawName.isEmpty
                ? String(rawName.prefix(500)) : id
            models.append(ChatGPTCatalogModel(id: id, name: name, context: context, maxOutput: output,
                                               efforts: efforts.isEmpty ? ["low", "medium", "high"] : efforts,
                                               effortsDeclared: !efforts.isEmpty,
                                               vision: (value["input_modalities"] as? [String])?.contains("image") == true))
        }
        guard !models.isEmpty else { throw ChatGPTAccountError.noModels }
        return models
    }
}

// Completed request usage is not a balance, subscription limit, or remaining quota.
struct ChatGPTResponseUsage: Equatable, Sendable {
    let inputTokens: Int
    let outputTokens: Int
    let totalTokens: Int
    let cachedTokens: Int
    let reasoningTokens: Int

    init(_ value: [String: Any]) {
        let maximum = Int(Int32.max)
        inputTokens = ChatGPTProtocol.integer(value["input_tokens"], minimum: 0, maximum: maximum) ?? 0
        outputTokens = ChatGPTProtocol.integer(value["output_tokens"], minimum: 0, maximum: maximum) ?? 0
        totalTokens = ChatGPTProtocol.integer(value["total_tokens"], minimum: 0, maximum: maximum) ?? inputTokens + outputTokens
        cachedTokens = ChatGPTProtocol.integer((value["input_tokens_details"] as? [String: Any])?["cached_tokens"], minimum: 0, maximum: maximum) ?? 0
        reasoningTokens = ChatGPTProtocol.integer((value["output_tokens_details"] as? [String: Any])?["reasoning_tokens"], minimum: 0, maximum: maximum) ?? 0
    }
}

// Dedicated to the fixed Codex Responses route, not ordinary Chat Completions.
// Sniff bytes, not decoded chunks: a UTF-8 scalar can span arbitrary network reads.
struct ChatGPTResponsesParser {
    var allowsImageTools = false
    private var refusalSeen = false
    private enum Format { case sse, json }
    private var format: Format?
    private var prefix = Data()
    private var jsonBody = Data()
    private var sse = SSEParser(maxEventBytes: 2 * 1024 * 1024)
    private var receivedBytes = 0
    private var items: [String: [String: Any]] = [:]
    private var itemOrder: [String] = []
    private var indices: [Int: String] = [:]
    private var text = ""
    private var reasoning = ""
    private(set) var completed = false
    private(set) var usage: ChatGPTResponseUsage?

    mutating func feed(_ bytes: Data) throws -> [ChatEvent] {
        guard !completed else { return [] }
        receivedBytes += bytes.count
        guard receivedBytes <= 16 * 1024 * 1024 else { throw ChatGPTAccountError.invalidResponse }
        if format == nil {
            prefix.append(bytes)
            guard prefix.count <= 2 * 1024 * 1024 else { throw ChatGPTAccountError.invalidResponse }
            try sniff()
            guard let format else { return [] }
            let initial = prefix
            prefix.removeAll(keepingCapacity: false)
            if format == .json { jsonBody = initial; return [] }
            return try consumeSSE(initial)
        }
        if format == .json {
            guard jsonBody.count + bytes.count <= 2 * 1024 * 1024 else { throw ChatGPTAccountError.invalidResponse }
            jsonBody.append(bytes)
            return []
        }
        return try consumeSSE(bytes)
    }

    mutating func finish() throws -> [ChatEvent] {
        if completed { return [] }
        var events: [ChatEvent] = []
        if format == .json {
            let body = try ChatGPTProtocol.object(jsonBody)
            guard body["object"] as? String == "response" || body["type"] as? String == "response" || body["output"] is [Any] else {
                throw ChatGPTAccountError.invalidResponse
            }
            events = try process(["type": "response.completed", "response": body])
        } else if format == .sse {
            let payloads: [String]
            do { payloads = try sse.finish() }
            catch { throw ChatGPTAccountError.invalidResponse }
            events = try consume(payloads)
        }
        guard completed else { throw ChatGPTAccountError.interrupted }
        return events
    }

    private mutating func sniff() throws {
        var offset = 0
        let bytes = [UInt8](prefix)
        while offset < bytes.count {
            if [0x09, 0x0A, 0x0D, 0x20].contains(bytes[offset]) { offset += 1; continue }
            if bytes[offset] == 0xEF {
                let remaining = bytes.count - offset
                if remaining < 3 {
                    guard Array([0xEF, 0xBB, 0xBF].prefix(remaining)) == Array(bytes[offset...]) else { throw ChatGPTAccountError.invalidResponse }
                    return
                }
                guard Array(bytes[offset..<(offset + 3)]) == [0xEF, 0xBB, 0xBF] else { throw ChatGPTAccountError.invalidResponse }
                offset += 3
                continue
            }
            break
        }
        guard offset < bytes.count else { return }
        let candidate = Array(bytes[offset...])
        if candidate.first == 0x7B || candidate.first == 0x5B { format = .json }
        else {
            let fields = ["data:", "event:", ":", "id:", "retry:"].map { Array($0.utf8) }
            if fields.contains(where: { candidate.starts(with: $0) }) { format = .sse }
            else if fields.contains(where: { $0.starts(with: candidate) }) { return }
            else { throw ChatGPTAccountError.invalidResponse }
        }
        prefix = Data(candidate)
    }

    private mutating func consumeSSE(_ bytes: Data) throws -> [ChatEvent] {
        let payloads: [String]
        do { payloads = try sse.feed(bytes) }
        catch { throw ChatGPTAccountError.invalidResponse }
        return try consume(payloads)
    }

    private mutating func consume(_ payloads: [String]) throws -> [ChatEvent] {
        var events: [ChatEvent] = []
        for payload in payloads {
            if completed { break }
            let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard trimmed != "[DONE]" else { throw ChatGPTAccountError.interrupted }
            events += try process(ChatGPTProtocol.object(Data(payload.utf8)))
        }
        return events
    }

    private mutating func remember(_ item: [String: Any], index: Int?) throws {
        guard let type = item["type"] as? String else { throw ChatGPTAccountError.invalidResponse }
        guard type == "message" || type == "reasoning" || (allowsImageTools && type == "function_call") else { throw ChatGPTAccountError.unsupportedTools }
        if item["function_call"] != nil || (item["tool_calls"] as? [Any])?.isEmpty == false { throw ChatGPTAccountError.unsupportedTools }
        let field = type == "message" ? "content" : "summary"
        if let raw = item[field] {
            guard let parts = raw as? [[String: Any]] else { throw ChatGPTAccountError.invalidResponse }
            for part in parts {
                try checkPart(part, allowed: type == "message" ? ["output_text", "refusal"] : ["summary_text"])
                if part["type"] as? String == "refusal" { refusalSeen = true }
            }
        }
        let key = (item["id"] as? String) ?? index.flatMap { indices[$0] } ?? "index:\(index ?? 0)"
        if let index { indices[index] = key }
        if items[key] == nil { itemOrder.append(key) }
        items[key] = item
    }

    private func checkPart(_ part: [String: Any], allowed: Set<String>) throws {
        guard let type = part["type"] as? String else { throw ChatGPTAccountError.invalidResponse }
        if type.contains("tool") || type.contains("_call") { throw ChatGPTAccountError.unsupportedTools }
        guard allowed.contains(type) else { throw ChatGPTAccountError.invalidResponse }
    }

    private mutating func process(_ event: [String: Any]) throws -> [ChatEvent] {
        guard let type = event["type"] as? String else { throw ChatGPTAccountError.invalidResponse }
        if type.hasPrefix("response.function_call_arguments.") {
            guard allowsImageTools else { throw ChatGPTAccountError.unsupportedTools }
            if type.hasSuffix(".done"), let id = event["item_id"] as? String, let value = event["arguments"] as? String { items[id]?["arguments"] = value }
            return []
        }
        if type.contains("_call") || type.contains("tool") { throw ChatGPTAccountError.unsupportedTools }
        switch type {
        case "response.content_part.added", "response.content_part.done":
            guard let part = event["part"] as? [String: Any] else { throw ChatGPTAccountError.invalidResponse }
            try checkPart(part, allowed: ["output_text", "refusal"])
            return []
        case "response.reasoning_summary_part.added", "response.reasoning_summary_part.done":
            guard let part = event["part"] as? [String: Any] else { throw ChatGPTAccountError.invalidResponse }
            try checkPart(part, allowed: ["summary_text"])
            return []
        case "response.output_text.delta", "response.refusal.delta":
            if type == "response.refusal.delta" { refusalSeen = true }
            guard let delta = event["delta"] as? String else { throw ChatGPTAccountError.invalidResponse }
            text += delta
            return delta.isEmpty ? [] : [.text(delta)]
        case "response.reasoning_summary_text.delta":
            guard let delta = event["delta"] as? String else { throw ChatGPTAccountError.invalidResponse }
            reasoning += delta
            return delta.isEmpty ? [] : [.reasoning(delta)]
        case "response.output_item.added", "response.output_item.done":
            guard let item = event["item"] as? [String: Any] else { throw ChatGPTAccountError.invalidResponse }
            try remember(item, index: ChatGPTProtocol.integer(event["output_index"], minimum: 0, maximum: 10000))
            return []
        case "response.completed":
            guard let response = event["response"] as? [String: Any] else { throw ChatGPTAccountError.invalidResponse }
            if let status = response["status"] as? String, status != "completed" { throw ChatGPTAccountError.incomplete }
            if let output = response["output"] {
                guard let output = output as? [[String: Any]], output.count <= 10000 else { throw ChatGPTAccountError.invalidResponse }
                for (index, item) in output.enumerated() { try remember(item, index: index) }
            }
            var events: [ChatEvent] = []
            // Desktop contract: snapshots are a fallback only, never a repeat of deltas.
            if text.isEmpty {
                text = itemOrder.compactMap { items[$0] }.filter { $0["type"] as? String == "message" }
                    .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                    .map { ($0["text"] as? String) ?? ($0["refusal"] as? String) ?? "" }.joined()
                if !text.isEmpty { events.append(.text(text)) }
            }
            if reasoning.isEmpty {
                reasoning = itemOrder.compactMap { items[$0] }.filter { $0["type"] as? String == "reasoning" }
                    .flatMap { $0["summary"] as? [[String: Any]] ?? [] }
                    .map { $0["text"] as? String ?? "" }.joined()
                if !reasoning.isEmpty { events.append(.reasoning(reasoning)) }
            }
            let calls = itemOrder.compactMap { items[$0] }.filter { $0["type"] as? String == "function_call" }
            guard calls.count <= 1 else { throw ChatGPTAccountError.unsupportedTools }
            if allowsImageTools, !refusalSeen {
                let contexts = itemOrder.compactMap { items[$0] }.filter { $0["type"] as? String == "reasoning" && $0["encrypted_content"] is String }
                if !contexts.isEmpty {
                    let data = try JSONSerialization.data(withJSONObject: contexts)
                    guard data.count <= 2 * 1024 * 1024 else { throw ChatGPTAccountError.invalidResponse }
                    events.append(.providerContext(try JSONDecoder().decode([JSONValue].self, from: data)))
                }
                for value in calls {
                    guard let id = value["call_id"] as? String, let name = value["name"] as? String, let arguments = value["arguments"] as? String else { throw ChatGPTAccountError.invalidResponse }
                    let call = ChatToolCall(id: id, name: name, arguments: arguments)
                    _ = try ImageGenerationTool.arguments(for: call)
                    events.append(.toolCall(call))
                }
            }
            if allowsImageTools && refusalSeen { events.append(.refused) }
            guard !text.isEmpty || (allowsImageTools && !calls.isEmpty) else { throw ChatGPTAccountError.invalidResponse }
            if let raw = response["usage"] as? [String: Any] { usage = ChatGPTResponseUsage(raw) }
            completed = true
            events.append(.finished(allowsImageTools && refusalSeen ? "content_filter" : calls.isEmpty ? "stop" : "tool_calls"))
            return events
        case "response.failed", "error": throw ChatGPTAccountError.responseFailed
        case "response.incomplete": throw ChatGPTAccountError.incomplete
        default: return [] // Lifecycle and encrypted-reasoning metadata are not displayed or replayed.
        }
    }
}
