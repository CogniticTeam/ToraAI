import Foundation

struct ChatService: Sendable {
    let client: HTTPClient

    func stream(model: ChatModel, credential: String?, messages: [WireMessage], effort: String?,
                messageID: String = UUID().uuidString, requestID: String = UUID().uuidString,
                deepSeek: DeepSeekChatOptions? = nil, officialBaseURL: URL? = nil, thinking: Bool? = nil, nativeSearch: Bool = false, allowToolCalls: Bool = true,
                deepSeekToolDecision: Bool = false) -> AsyncThrowingStream<ChatEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(256)) { continuation in
            let task = Task {
                do {
                    guard model.allowed else { throw ChatError.noModel }
                    let url: URL
                    var headers: [String: String] = [:]
                    if model.source == .official {
                        guard OfficialChatPolicy.modelIDs.contains(model.model) else { throw ChatError.noModel }
                        guard let credential, !credential.isEmpty else { throw ChatError.invalidResponse(model.model == OfficialChatPolicy.modelID ? L10n.text("DeepSeek 直连凭证尚未就绪。") : L10n.text("登录凭据无效，请重新登录。")) }
                        if model.model == OfficialChatPolicy.modelID { url = DeepSeekEndpoint.chat }
                        else {
                            guard let officialBaseURL else { throw ChatError.invalidURL }
                            url = try HTTPClient.httpsURL(officialBaseURL.absoluteString, originOnly: true).appending(path: "tochat/v1/chat/completions")
                            headers = ["x-tochat-mode": "chat", "x-tochat-message-id": messageID, "x-tochat-request-id": requestID]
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
                    let separateDecision = options?.thinking == false && allowToolCalls && !deepSeekToolDecision && messages.contains(where: \.allowsImageTool)
                    if separateDecision {
                        // DeepSeek rejects client functions mixed with its chatbot features
                        // when thinking is disabled. Keep the user's thinking setting and
                        // make a function-only decision first. Unreviewed draft text from
                        // that decision is never shown; ordinary replies use safety/title.
                        var call: ChatToolCall?, draft = ""
                        let decisionMessages = messages.map { message in
                            var copy = message
                            copy.serverToolCalls = nil; copy.reasoning = nil
                            return copy
                        }
                        for try await event in stream(model: model, credential: credential, messages: decisionMessages, effort: nil,
                            messageID: messageID, deepSeek: DeepSeekChatOptions(thinking: false, search: false, generateTitle: false),
                            officialBaseURL: officialBaseURL, thinking: false, allowToolCalls: true, deepSeekToolDecision: true) {
                            if case .toolCall(let value) = event { call = value }
                            if case .text(let value) = event { draft += value }
                        }
                        try Task.checkCancellation()
                        if let call {
                            var assistant = WireMessage(role: .assistant, content: draft)
                            assistant.toolCalls = [call]
                            var pending = WireMessage(role: .tool, content: "{\"status\":\"pending_review\",\"image_displayed\":false,\"instruction\":\"The image has NOT been generated yet. Briefly describe the intended composition, without claiming completion.\"}")
                            pending.toolCallID = call.id
                            var refused = false
                            // This native-feature round reviews the original user request
                            // AND the proposed image prompt before any paid image request.
                            for try await event in stream(model: model, credential: credential, messages: messages + [assistant, pending], effort: nil,
                                messageID: messageID, deepSeek: deepSeek, officialBaseURL: officialBaseURL, thinking: false, allowToolCalls: false) {
                                if case .finished = event { continue }
                                if case .refused = event { refused = true }
                                try emit(event)
                            }
                            if !refused { try emit(.toolCall(call)) }
                            try emit(.finished(refused ? "content_filter" : "tool_calls"))
                            continuation.finish(); return
                        }
                    }
                    let request = CompletionRequest(model: model.model, messages: messages, reasoning_effort: options?.thinking == false ? nil : effort, options: options, thinking: model.source == .official && model.model == OfficialChatPolicy.doubaoID ? thinking : nil, nativeSearch: nativeSearch, allowToolCalls: allowToolCalls,
                        exposeImageTools: options == nil || (!separateDecision && allowToolCalls), deepSeekToolDecision: deepSeekToolDecision)
                    let body = try JSONEncoder().encode(request)
                    var searchTracker = DeepSeekSearchTracker()
                    var finishReason: String?
                    var ended = false
                    var hasContent = false
                    var filtered = false
                    var imageCall = ImageToolAccumulator()
                    let imageTools = messages.contains(where: \.allowsImageTool)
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
                        if imageTools, let context = chunk.tora_response_items { try emit(.providerContext(context)) }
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
                                guard imageTools, allowToolCalls else { throw ChatError.invalidResponse(L10n.text("此聊天接口返回了未启用的工具调用。请检查模型配置。")) }
                                for tool in tools { try imageCall.append(index: tool.index, id: tool.id, name: tool.function?.name, arguments: tool.function?.arguments) }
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
                    let call = filtered ? nil : try imageCall.finish()
                    if let call { try emit(.toolCall(call)) }
                    guard hasContent || call != nil || messages.contains(where: { $0.role == .tool }) || finishReason == "content_filter" else { throw ChatError.invalidResponse(L10n.text("模型未返回正文，请检查模型配置或重试。")) }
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
    let thinking: Bool?
    let nativeSearch: Bool
    let allowToolCalls: Bool
    let exposeImageTools: Bool
    let deepSeekToolDecision: Bool
    enum Keys: String, CodingKey { case model, messages, stream, max_tokens, reasoning_effort, thinking, tools, safety_check, title, web_search_options, tool_choice }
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
        try c.encode(8192, forKey: .max_tokens)
        try c.encodeIfPresent(reasoning_effort, forKey: .reasoning_effort)
        var rows = c.nestedUnkeyedContainer(forKey: .messages)
        try rows.encode(SystemMessage(content: CoveyPrompt.render(webSearch: options?.search == true || nativeSearch, providedSearchResults: messages.contains(where: \.hasWebContext), writingFocus: messages.contains(where: \.writingFocus), imageGenerationContext: messages.contains(where: \.imageGenerationContext), imageToolsAvailable: exposeImageTools && messages.contains(where: \.allowsImageTool), imageFocus: messages.contains(where: \.imageFocus))))
        for message in messages {
            if options != nil, message.role == .user, let reminder = message.latestReminder { try rows.encode(Reminder(content: reminder)) }
            try rows.encode(message)
        }
        if nativeSearch { try c.encode([String: String](), forKey: .web_search_options) }
        if let thinking, options == nil { try c.encode(Thinking(type: thinking ? "enabled" : "disabled"), forKey: .thinking) }
        var tools: [JSONValue] = []
        if exposeImageTools && messages.contains(where: \.allowsImageTool) { tools.append(ImageGenerationTool.chatDefinition) }
        if let options {
            try c.encode(Thinking(type: options.thinking ? "enabled" : "disabled"), forKey: .thinking)
            if !deepSeekToolDecision { try c.encode(Safety(), forKey: .safety_check) }
            if options.search { tools += [.object(["type": .string("deepseek_web_search")]), .object(["type": .string("deepseek_read_url")])] }
            if options.generateTitle { try c.encode(Flag(), forKey: .title) }
        }
        if !tools.isEmpty {
            try c.encode(tools, forKey: .tools)
            try c.encode(allowToolCalls ? "auto" : "none", forKey: .tool_choice)
        } else if !allowToolCalls {
            try c.encode("none", forKey: .tool_choice)
        }
    }
}

private struct CompletionChunk: Decodable {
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
