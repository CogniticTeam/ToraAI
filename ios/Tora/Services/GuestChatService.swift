import Foundation

struct GuestMessage: Identifiable, Encodable, Equatable, Sendable {
    var id = UUID()
    let role: MessageRole
    var content: String

    private enum CodingKeys: String, CodingKey { case role, content }
}

struct GuestChatService: Sendable {
    let baseURL: URL
    let client: HTTPClient

    func reply(to messages: [GuestMessage], append: @MainActor (String) -> Void) async throws {
        struct RequestBody: Encodable { let messages: [GuestMessage] }
        let url = baseURL.appending(path: "mobile/guest/chat")
        let body = try JSONEncoder().encode(RequestBody(messages: messages))
        var receivedText = false
        var finished = false
        for try await payload in client.events(at: url, token: nil, body: body) {
            try Task.checkCancellation()
            let text = payload.trimmingCharacters(in: .whitespacesAndNewlines)
            if text == "[DONE]" { finished = true; break }
            if text.isEmpty { continue }
            let chunk = try JSONDecoder().decode(GuestChunk.self, from: Data(text.utf8))
            if chunk.error != nil { throw ChatError.interrupted }
            for choice in chunk.choices ?? [] where choice.index == nil || choice.index == 0 {
                if choice.finish_reason == "content_filter" { throw ChatError.interrupted }
                if let text = choice.delta?.content, !text.isEmpty {
                    receivedText = true
                    await append(text)
                }
                if choice.finish_reason != nil { finished = true }
            }
        }
        guard receivedText, finished else { throw ChatError.interrupted }
    }
}

private struct GuestChunk: Decodable {
    struct Choice: Decodable {
        struct Delta: Decodable { let content: String? }
        let index: Int?
        let delta: Delta?
        let finish_reason: String?
    }
    let choices: [Choice]?
    let error: JSONValue?
}
