import Foundation

struct SpeechSynthesisService: Sendable {
    let client: HTTPClient
    /// DeepSeek streams signed 16-bit mono PCM at 24 kHz; deliver small frames without buffering the whole reply.
    func streamPCM(_ text: String, apiKey: String, voice: SpeechVoice = .stella,
                   receive: @escaping @MainActor @Sendable (Data) async throws -> Void) async throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.unicodeScalars.count <= 10_000 else {
            throw ChatError.invalidResponse(L10n.text("每次朗读支持 1 至 10000 个字符。"))
        }
        struct Body: Encodable { let text: String; let voice_id: String; let format = "pcm"; let filter_markdown = true }
        let body = try JSONEncoder().encode(Body(text: text, voice_id: voice.rawValue))
        guard body.count <= 65_536 else { throw ChatError.invalidResponse(L10n.text("朗读文本过长。")) }
        let result = try await client.bytes(at: DeepSeekEndpoint.tts, method: "POST", token: apiKey, body: body,
            headers: ["Accept": "audio/pcm"], timeout: 190, rejectRedirects: true)
        defer { result.bytes.task.cancel() }
        guard (200..<300).contains(result.response.statusCode) else {
            if [401, 403].contains(result.response.statusCode) {
                throw ChatError.http(result.response.statusCode, "deepseek_credentials", L10n.text("DeepSeek 语音凭证暂不可用，请稍后重试。"))
            }
            throw ChatError.invalidResponse(L10n.text("DeepSeek 语音合成暂不可用，请稍后重试。"))
        }
        guard result.response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("audio/pcm") == true else {
            throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。"))
        }
        var buffer = Data(); var total = 0
        for try await byte in result.bytes {
            try Task.checkCancellation()
            total += 1
            guard total <= 32 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。")) }
            buffer.append(byte)
            if buffer.count == 8192 { try await receive(buffer); buffer.removeAll(keepingCapacity: true) }
        }
        guard total > 0, buffer.count % 2 == 0 else { throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。")) }
        if !buffer.isEmpty { try await receive(buffer) }
        if let length = result.response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length != total {
            throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。"))
        }
    }
    func synthesize(_ text: String, apiKey: String, voice: SpeechVoice = .stella) async throws -> Data {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.unicodeScalars.count <= 10_000 else {
            throw ChatError.invalidResponse(L10n.text("每次朗读支持 1 至 10000 个字符。"))
        }
        struct Body: Encodable { let text: String; let voice_id: String; let format = "wav"; let filter_markdown = true }
        let body = try JSONEncoder().encode(Body(text: text, voice_id: voice.rawValue))
        guard body.count <= 65_536 else { throw ChatError.invalidResponse(L10n.text("朗读文本过长。")) }
        let result = try await client.response(at: DeepSeekEndpoint.tts, method: "POST", token: apiKey,
                                               body: body, contentType: "application/json", headers: ["Accept": "audio/wav"], maxBytes: 32 * 1024 * 1024, rejectRedirects: true, timeout: 190)
        guard (200..<300).contains(result.response.statusCode) else {
            switch result.response.statusCode {
            case 401, 403: throw ChatError.http(result.response.statusCode, "deepseek_credentials", L10n.text("DeepSeek 语音凭证暂不可用，请稍后重试。"))
            case 400: throw ChatError.invalidResponse(L10n.text("文本内容未通过语音服务检查。"))
            case 429: throw ChatError.invalidResponse(L10n.text("朗读请求过于频繁，请稍后重试。"))
            default: throw ChatError.invalidResponse(L10n.text("DeepSeek 语音合成暂不可用，请稍后重试。"))
            }
        }
        guard result.data.count >= 44, result.data.starts(with: Data("RIFF".utf8)), result.data.dropFirst(8).starts(with: Data("WAVE".utf8)) else {
            throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。"))
        }
        if let length = result.response.value(forHTTPHeaderField: "Content-Length").flatMap(Int.init), length != result.data.count {
            throw ChatError.invalidResponse(L10n.text("语音响应不完整，请重试。"))
        }
        return result.data
    }
}
