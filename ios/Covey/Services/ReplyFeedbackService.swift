import Foundation

struct ReplyFeedbackRequest: Encodable, Sendable {
    let conversation_id: String
    let message_id: String
    let version_id: String
    let model_id: String
    let rating: Int
    let reasons: [ReplyFeedbackReason]
    let comment: String
    let question: String
    let answer: String
}

struct ReplyFeedbackService: Sendable {
    let client: HTTPClient
    struct Receipt: Decodable { let ok: Bool; let id: String; let rating: Int }

    func submit(_ value: ReplyFeedbackRequest, baseURL: URL, token: String) async throws -> Receipt {
        let result = try await client.response(at: baseURL.appending(path: "tochat/feedback"), method: "POST",
            token: token, body: JSONEncoder().encode(value), maxBytes: 16384, rejectRedirects: true)
        guard (200..<300).contains(result.response.statusCode) else {
            throw ChatError.http(result.response.statusCode, nil, L10n.text("反馈提交未确认，请稍后重试。"))
        }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: result.data),
              receipt.ok, UUID(uuidString: receipt.id) != nil, receipt.rating == value.rating else {
            throw ChatError.invalidResponse(L10n.text("反馈提交未确认，请稍后重试。"))
        }
        return receipt
    }
}
