import Foundation

enum ChatWorkspace: String, Codable, Sendable { case chat, writing, images }

struct ImageGenerationModel: Identifiable, Sendable {
    let id: String
    let name: String
    let cost: Double
    static let all: [Self] = [
        .init(id: "doubao-seedream-5-0-flash-260915", name: "Doubao-Seedream-5.0-flash", cost: 0.5),
        .init(id: "doubao-seedream-5-5-261028", name: "Doubao-Seedream-5.5", cost: 2),
        .init(id: "doubao-seedream-5-0-pro-260628", name: "Doubao-Seedream-5.0-pro", cost: 5),
    ]
    var shortName: String {
        name.replacingOccurrences(of: "Doubao-Seedream-", with: "Seedream ")
            .replacingOccurrences(of: "-flash", with: " Flash").replacingOccurrences(of: "-pro", with: " Pro")
    }
    var option: ChatModel {
        ChatModel(id: id, name: name, model: id, source: .official, baseURL: "https://ark.cn-beijing.volces.com/api/v3",
                  efforts: [], allowed: true, providerID: "volcengine", inputTypes: ["text", "image"])
    }
}

struct ImageGenerationQuota: Decodable, Equatable, Sendable {
    let available: Double
    let limit: Double
    let day: String
    let resets_at: Double
    let server_now: Double?
    var secondsUntilReset: Double { max(1, (resets_at - (server_now ?? Date().timeIntervalSince1970 * 1000)) / 1000) }
    var resetDate: Date { Date(timeIntervalSince1970: resets_at / 1000) }
    var displayAmount: String { available.formatted(.number.precision(.fractionLength(0...1))) }
}

struct ImageGenerationReceipt: Decodable, Sendable {
    let request_id: String
    let status: String
    let model: String
    let url: String?
    let code: String?
    let quota: ImageGenerationQuota
}

struct ImageGenerationService: Sendable {
    let client: HTTPClient
    let baseURL: URL
    let token: String

    func quota() async throws -> ImageGenerationQuota {
        try await client.json(at: baseURL.appending(path: "tochat/images/quota"), token: token)
    }
    func submit(id: UUID, model: String, prompt: String, images: [String]) async throws -> ImageGenerationReceipt {
        struct Input: Encodable { let request_id: String; let model: String; let prompt: String; let images: [String] }
        return try await client.json(at: baseURL.appending(path: "tochat/images/generations"), method: "POST", token: token,
            body: JSONEncoder().encode(Input(request_id: id.uuidString, model: model, prompt: prompt, images: images)), timeout: 240)
    }
    func receipt(id: UUID) async throws -> ImageGenerationReceipt {
        try await client.json(at: baseURL.appending(path: "tochat/images/requests/\(id.uuidString)"), token: token)
    }
    func download(_ raw: String) async throws -> Data {
        guard let url = URL(string: raw), url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { throw ChatError.invalidURL }
        // A CDN request never receives the Tora session or provider credential.
        let result = try await client.response(at: url, maxBytes: 30_000_000, timeout: 90)
        guard (200..<300).contains(result.response.statusCode),
              result.response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("image/") == true else {
            throw ChatError.invalidResponse(L10n.text("无法读取生成的图片。"))
        }
        return result.data
    }
}
