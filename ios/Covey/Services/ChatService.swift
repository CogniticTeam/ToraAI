import Foundation

struct ChatService: Sendable {
    let client: HTTPClient

    func stream(model: ChatModel, credential: String?, messages: [WireMessage], effort: String?,
                messageID: String = UUID().uuidString, requestID: String = UUID().uuidString,
                deepSeek: DeepSeekChatOptions? = nil, officialBaseURL: URL? = nil, thinking: Bool? = nil,
                mobileModelGrant: String? = nil, nativeWebSearch: Bool = false) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(256)) { continuation in
            let task = Task {
                do {
                    guard model.allowed, !model.isRetiredDoubao, !model.isGPTModel else { throw ChatError.noModel }
                    let url: URL
                    var headers: [String: String] = [:]
                    if model.source == .official {
                        guard OfficialChatPolicy.modelIDs.contains(model.model) else { throw ChatError.noModel }
                        guard let credential, !credential.isEmpty else { throw ChatError.invalidResponse(model.model == OfficialChatPolicy.modelID ? L10n.text("DeepSeek 直连凭证尚未就绪。") : L10n.text("登录凭据无效，请重新登录。")) }
                        if model.model == OfficialChatPolicy.modelID { url = DeepSeekEndpoint.chat }
                        else {
                            guard let officialBaseURL, let edition = CoveyServiceEdition.officialEdition(for: officialBaseURL.absoluteString),
                                  OfficialChatPolicy.allowedIDs(for: edition).contains(model.model),
                                  let mobileModelGrant, !mobileModelGrant.isEmpty else { throw ChatError.noModel }
                            url = officialBaseURL.appending(path: "mobile/official-models/chat/completions")
                            headers = ["x-tochat-mode": "chat", "x-tochat-message-id": messageID, "x-tochat-request-id": requestID,
                                       "x-tora-ios-model-grant": mobileModelGrant]
                            if model.model.hasPrefix("gpt-") {
                                // Keep small SSE deltas out of intermediary compression buffers.
                                headers["Accept-Encoding"] = "identity"
                            }
                        }
                    } else {
                        guard let base = model.baseURL else { throw ChatError.invalidURL }
                        url = try HTTPClient.httpsURL(base).appending(path: "chat/completions")
                    }
                    guard effort == nil || model.efforts.contains(effort!) else { throw ChatError.invalidResponse(L10n.text("所选模型不支持这个思考强度。")) }
                    func emit(_ event: ChatEvent) throws {
                        switch continuation.yield(event) {
                        case .dropped: throw ChatError.invalidResponse(L10n.text("响应接收超限，请重试。"))
                        case .terminated: throw CancellationError()
                        case .enqueued: break
                        @unknown default: throw CancellationError()
                        }
                    }
                    let options = model.supportsDeepSeekFeatures ? (deepSeek ?? DeepSeekChatOptions()) : nil
                    let request = CompletionRequest(model: model.model, messages: messages,
                                                    reasoning_effort: options?.thinking == false ? nil : effort,
                                                    options: options, nativeWebSearch: nativeWebSearch)
                    let body = try JSONEncoder().encode(request)
                    var latestUsage: ChatTokenUsage?
                    var searchTracker = DeepSeekSearchTracker()
                    var finishReason: String?
                    var ended = false
                    var hasContent = false
                    var filtered = false
                    for try await payload in client.events(at: url, token: credential, body: body, headers: headers, maxEventBytes: options == nil ? 1_048_576 : 3 * 1_048_576) {
                        try Task.checkCancellation()
                        if payload.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                            ended = true
                            break
                        }
                        if payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                        let chunk: CompletionChunk
                        do { chunk = try JSONDecoder().decode(CompletionChunk.self, from: Data(payload.utf8)) }
                        catch { throw ChatError.invalidResponse(L10n.text("模型返回了无法解析的流式数据，已保留此前内容。")) }
                        if let usage = chunk.usage?.value { latestUsage = usage }
                        if let progress = chunk.search_progress { try emit(.searchProgress(progress)) }
                        if chunk.reasoning_done == true { try emit(.reasoningComplete) }
                        if let error = chunk.error {
                            var message = String((error.message ?? L10n.text("模型返回错误，请稍后重试。")).prefix(500))
                            if let credential, !credential.isEmpty { message = message.replacingOccurrences(of: credential, with: L10n.text("[已隐藏]")) }
                            throw ChatError.invalidResponse(message)
                        }
                        for choice in chunk.choices ?? [] where choice.index == nil || choice.index == 0 {
                            if let tool = choice.server_tool_event {
                                if tool.type == "step_reasoning_done" { try emit(.reasoningComplete) }
                                if let progress = searchTracker.consume(type: tool.type, step: tool.step, call: tool.call) { try emit(.searchProgress(progress)) }
                            }
                            if choice.finish_reason == "content_filter" { filtered = true; finishReason = "content_filter"; try emit(.refused); continue }
                            if filtered { continue }
                            if let tools = choice.delta?.tool_calls, !tools.isEmpty {
                                throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。"))
                            }
                            if let text = choice.delta?.reasoning_content, !text.isEmpty { try emit(.reasoning(text)) }
                            if let text = choice.delta?.content, !text.isEmpty {
                                hasContent = true
                                try emit(.text(text))
                            }
                            if let tools = choice.delta?.server_tool_calls, tools.count > 256 { throw ChatError.invalidResponse(L10n.text("联网工具返回内容过多。")) }
                            if choice.delta?.annotations != nil || choice.delta?.server_tool_calls != nil {
                                let citations = (choice.delta?.annotations ?? []).prefix(100).compactMap { annotation -> ChatCitation? in
                                    guard annotation.type == "url_citation", let c = annotation.url_citation, let url = c.url else { return nil }
                                    let citation = ChatCitation(url: url, title: c.title ?? url, startIndex: c.start_index ?? 0, endIndex: c.end_index ?? 0)
                                    return citation.safeURL == nil ? nil : citation
                                }
                                try emit(.sources(citations, choice.delta?.server_tool_calls ?? []))
                            }
                            if let title = choice.delta?.title, !title.isEmpty { try emit(.title(title)) }
                            if let reason = choice.finish_reason { finishReason = reason }
                        }
                    }
                    try Task.checkCancellation()
                    guard ended || finishReason != nil else { throw ChatError.interrupted }
                    guard hasContent || messages.contains(where: { $0.role == .tool }) || finishReason == "content_filter" else { throw ChatError.invalidResponse(L10n.text("模型未返回正文，请检查模型配置或重试。")) }
                    if let usage = latestUsage { try emit(.usage(usage)) }
                    try emit(.finished(finishReason))
                    continuation.finish()
                } catch {
                    if model.source == .official, model.model == OfficialChatPolicy.modelID, (error as? ChatError)?.requiresLogin == true {
                        continuation.finish(throwing: ChatError.http(401, "deepseek_credentials", L10n.text("DeepSeek 直连凭证已失效，请稍后重试。")))
                        return
                    }
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct CompletionRequest: Encodable {
    let model: String
    let messages: [WireMessage]
    let reasoning_effort: String?
    let options: DeepSeekChatOptions?
    let nativeWebSearch: Bool
    enum Keys: String, CodingKey { case model, messages, stream, stream_options, max_tokens, reasoning_effort, thinking, tools, safety_check, title, web_search_options, tool_choice }
    struct Thinking: Encodable { let type: String }
    struct Safety: Encodable { let level = "high" }
    struct Flag: Encodable { let enabled = true }
    struct Tool: Encodable { let type: String }
    struct Reminder: Encodable { let role = "latest_reminder"; let content: String }
    struct SystemMessage: Encodable { let role = "system"; let content: String }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(model, forKey: .model)
        try c.encode(true, forKey: .stream)
        try c.encode(["include_usage": true], forKey: .stream_options)
        try c.encode(8192, forKey: .max_tokens)
        try c.encodeIfPresent(reasoning_effort, forKey: .reasoning_effort)
        var rows = c.nestedUnkeyedContainer(forKey: .messages)
        try rows.encode(SystemMessage(content: CoveyPrompt.render(webSearch: options?.search == true || nativeWebSearch, providedSearchResults: messages.contains(where: \.hasWebContext), rolePrompt: messages.compactMap(\.rolePrompt).first, personalContext: messages.compactMap(\.personalPrompt).first)))
        for message in messages {
            if options != nil, message.role == .user, let reminder = message.latestReminder { try rows.encode(Reminder(content: reminder)) }
            try rows.encode(message)
        }
        var tools: [JSONValue] = []
        if nativeWebSearch { tools.append(.object(["type": .string("web_search")])) }
        if let options {
            try c.encode(Thinking(type: options.thinking ? "enabled" : "disabled"), forKey: .thinking)
            try c.encode(Safety(), forKey: .safety_check)
            if options.search { tools += [.object(["type": .string("deepseek_web_search")]), .object(["type": .string("deepseek_read_url")])] }
            if options.generateTitle { try c.encode(Flag(), forKey: .title) }
        }
        if !tools.isEmpty {
            try c.encode(tools, forKey: .tools)
            try c.encode("auto", forKey: .tool_choice)
        }
    }
}

private struct CompletionChunk: Decodable {
    struct Usage: Decodable {
        let prompt_tokens: Int?
        let completion_tokens: Int?
        let input_tokens: Int?
        let output_tokens: Int?
        var value: ChatTokenUsage? {
            guard let input = prompt_tokens ?? input_tokens, let output = completion_tokens ?? output_tokens,
                  (0...100_000_000).contains(input), (0...100_000_000).contains(output) else { return nil }
            return ChatTokenUsage(inputTokens: input, outputTokens: output)
        }
    }
    let usage: Usage?
    let choices: [Choice]?
    let error: Failure?
    let search_progress: SearchProgress?
    let reasoning_done: Bool?
    let tora_response_items: [JSONValue]?

    struct Failure: Decodable { let message: String? }
    struct Choice: Decodable {
        let index: Int?
        let delta: Delta?
        let finish_reason: String?
        let server_tool_event: ToolEvent?
    }
    struct ToolEvent: Decodable { let type: String; let step: Int?; let call: JSONValue? }
    struct Delta: Decodable {
        let content: String?
        let reasoning_content: String?
        let tool_calls: [ToolCall]?
        let server_tool_calls: [JSONValue]?
        let annotations: [Annotation]?
        let title: String?
    }
    struct Annotation: Decodable {
        let type: String?
        let url_citation: Citation?
        struct Citation: Decodable { let url: String?; let title: String?; let start_index: Int?; let end_index: Int? }
    }
    struct ToolCall: Decodable {
        let index: Int?; let id: String?; let function: Function?
        struct Function: Decodable { let name: String?; let arguments: String? }
    }
}
