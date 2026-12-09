import Foundation

struct GitHubAuthFlow: Decodable, Sendable {
    static let callbackScheme = "cognitic-tora"
    private static let gitHubOrigin = URL(string: "https://github.com")!
    private static let redirectURI = "https://api.cogniticteam.com/auth/github/callback"
    static var invalidAuthorization: ChatError { .http(401, "github_authorization_invalid", "") }

    let authorization_url: URL
    let state: String
    let handoff_token: String

    var isValid: Bool {
        guard Self.isFlowKey(state), Self.isFlowKey(handoff_token), state != handoff_token,
              HTTPClient.sameOrigin(Self.gitHubOrigin, authorization_url),
              let components = URLComponents(url: authorization_url, resolvingAgainstBaseURL: false),
              components.percentEncodedPath == "/login/oauth/authorize", components.fragment == nil,
              let query = components.queryItems, query.count == 7 else { return false }
        return Self.parameter("state", in: query) == state &&
            Self.parameter("redirect_uri", in: query) == Self.redirectURI &&
            Self.parameter("response_type", in: query) == "code" &&
            Self.parameter("scope", in: query) == "user:email" &&
            Self.parameter("code_challenge_method", in: query) == "S256" &&
            Self.parameter("code_challenge", in: query)?.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil &&
            Self.parameter("client_id", in: query)?.isEmpty == false
    }

    func authorizationCode(from callback: URL) throws -> String {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              components.scheme == Self.callbackScheme, components.host == "auth",
              components.percentEncodedPath == "/github", components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let query = components.queryItems, query.count == 2, Self.parameter("state", in: query) == state else {
            throw Self.invalidAuthorization
        }
        if Self.parameter("error", in: query) == "access_denied" { throw CancellationError() }
        guard let code = Self.parameter("code", in: query),
              code.range(of: #"^[A-Za-z0-9_-]{1,1024}$"#, options: .regularExpression) != nil else {
            throw Self.invalidAuthorization
        }
        return code
    }

    private static func parameter(_ name: String, in query: [URLQueryItem]) -> String? {
        let matches = query.filter { $0.name == name }
        return matches.count == 1 ? matches[0].value : nil
    }

    private static func isFlowKey(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
