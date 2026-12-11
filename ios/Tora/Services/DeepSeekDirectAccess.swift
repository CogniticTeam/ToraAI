import Foundation

enum DeepSeekEndpoint {
    static let chat = URL(string: "https://api.deepseek.com/chat/completions")!
    static let asr = URL(string: "https://api.deepseek.com/v1/tools/asr")!
    static let tts = URL(string: "https://api.deepseek.com/v1/tools/tts")!
    static let search = URL(string: "https://api.deepseek.com/v1/tools/search")!
    static let files = URL(string: "https://api.deepseek.com/files")!
}

struct DeepSeekDirectAccess: Decodable {
    let api_key: String

    static func load(client: HTTPClient, baseURL: URL, sessionToken: String) async throws -> String {
        let result = try await client.response(at: baseURL.appending(path: "tochat/deepseek/direct"), token: sessionToken,
                                               maxBytes: 16_384, rejectRedirects: true)
        switch result.response.statusCode {
        case 200: break
        case 401: throw ChatError.http(401, nil, L10n.text("登录已过期，请重新登录。"))
        case 403: throw ChatError.http(403, nil, L10n.text("此账号暂时无法使用官方服务。"))
        default: throw ChatError.invalidResponse(L10n.text("无法获取 DeepSeek 直连凭证，请稍后重试。"))
        }
        guard result.response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("application/json") == true,
              let access = try? JSONDecoder().decode(Self.self, from: result.data),
              !access.api_key.isEmpty, access.api_key.utf8.count <= 8192,
              access.api_key.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil else {
            throw ChatError.invalidResponse(L10n.text("DeepSeek 直连凭证无效，请稍后重试。"))
        }
        return access.api_key
    }
}
