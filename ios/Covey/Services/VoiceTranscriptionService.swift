import Foundation

struct VoiceTranscriptionService: Sendable {
    // DeepSeek detects these languages from the audio; never force the app's display language.
    static let supportedLanguageCodes = ["zh", "yue", "en", "ja", "ko", "de", "fr", "es", "pt", "it", "ru", "ar", "hi", "id", "vi", "th", "tr", "ms", "fil", "pl", "hu"]
    let client: HTTPClient
    func transcribe(wav: URL, apiKey: String) async throws -> String {
        guard wav.isFileURL else { throw ChatError.invalidURL }
        let size = try wav.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size >= 44, size <= 2 * 1024 * 1024 else { throw ChatError.invalidResponse(L10n.text("录音为空或过长，请重新录制。")) }
        let original = try Data(contentsOf: wav)
        let audio = VoiceAudioPreparation.forTranscription(original)
        guard audio.starts(with: Data("RIFF".utf8)), audio.dropFirst(8).starts(with: Data("WAVE".utf8)) else { throw ChatError.invalidResponse(L10n.text("录音格式无效。")) }
        let boundary = "Covey-" + UUID().uuidString
        var body = Data()
        func append(_ value: String) { body.append(Data(value.utf8)) }
        let filename = "voice-" + UUID().uuidString + ".wav"
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: audio/wav\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        let result = try await client.response(at: DeepSeekEndpoint.asr, method: "POST", token: apiKey,
                                             body: body, contentType: "multipart/form-data; boundary=\(boundary)", headers: ["Accept-Language": "*"], maxBytes: 1_048_576, rejectRedirects: true, timeout: 190)
        guard (200..<300).contains(result.response.statusCode) else {
            switch result.response.statusCode {
            case 401, 403: throw ChatError.http(result.response.statusCode, "deepseek_credentials", L10n.text("DeepSeek 语音凭证暂不可用，请稍后重试。"))
            case 429: throw ChatError.http(429, nil, L10n.text("语音请求过于频繁，请稍后重试。"))
            case 503: throw ChatError.http(503, nil, L10n.text("语音服务暂不可用，请稍后重试。"))
            default: throw ChatError.invalidResponse(L10n.text("语音转写失败，请检查网络后重新录制。"))
            }
        }
        let response = try JSONDecoder().decode(Transcript.self, from: result.data)
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        #if DEBUG
        if CommandLine.arguments.contains("--voice-asr-metrics") {
            let scalars = text.unicodeScalars
            let kana = scalars.contains { (0x3040...0x30ff).contains($0.value) }
            let hangul = scalars.contains { (0xac00...0xd7af).contains($0.value) }
            let han = scalars.contains { (0x4e00...0x9fff).contains($0.value) }
            print("VOICE_ASR_RESPONSE provider=deepseek request_id=\(response.request_id ?? "unknown") duration_ms=\(response.duration_ms ?? -1) original_bytes=\(original.count) sent_bytes=\(audio.count) characters=\(text.count) kana=\(kana) hangul=\(hangul) han=\(han)")
        }
        #endif
        guard text.count <= 32_000 else { throw ChatError.invalidResponse(L10n.text("转写内容过长，请缩短录音。")) }
        return text
    }
    private struct Transcript: Decodable {
        let text: String
        let request_id: String?
        let duration_ms: Int?
        enum CodingKeys: String, CodingKey { case text, request_id, duration_ms }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            text = try values.decode(String.self, forKey: .text)
            request_id = try? values.decode(String.self, forKey: .request_id)
            duration_ms = try? values.decode(Int.self, forKey: .duration_ms)
        }
    }
}
