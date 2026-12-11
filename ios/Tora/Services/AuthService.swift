import Foundation
import CryptoKit

struct AuthSession: Codable, Sendable {
    let token: String
    let profile: AccountProfile
}

struct RecentPasswordAccount: Codable, Equatable, Sendable {
    let id: Int
    let email: String
    let displayName: String
}

enum EmailPurpose: String {
    case login, signup, reset
}

struct ProviderAuthChallenge: Decodable, Sendable {
    let id: String
    let nonce: String
    let expires_at: Double

    var isValid: Bool {
        id.utf8.count == 64 && nonce.utf8.count == 64 && expires_at.isFinite && expires_at > 0
    }

    var nonceHash: String {
        SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct FederatedRegistration: Sendable {
    let token: String
    let baseURL: URL
    var requiresEmailVerification = false
    var allowsEmailVerification = false
}

enum FederatedAuthResult: Sendable {
    case authenticated(AuthSession)
    case registration(FederatedRegistration)
}

struct AppleAccountLink: Decodable, Equatable, Sendable {
    let linked: Bool
    let email: String?
}

struct AuthService: Sendable {
    let baseURL: URL
    let client: HTTPClient

    func appleChallenge(linking: Bool, token: String?) async throws -> ProviderAuthChallenge {
        try await post("auth/apple/challenge", ["intent": linking ? "link" : "login"], token: token)
    }

    func appleSignIn(identityToken: String, challengeID: String) async throws -> FederatedAuthResult {
        try await federatedSignIn("auth/apple/login", ["identity_token": identityToken, "challenge_id": challengeID])
    }

    func googleChallenge() async throws -> ProviderAuthChallenge {
        do {
            let challenge: ProviderAuthChallenge = try await post("auth/google/challenge", [:])
            guard challenge.isValid else { throw ChatError.invalidResponse("") }
            return challenge
        } catch ChatError.http(404, _, _) {
            throw ChatError.http(404, "google_unavailable", "")
        }
    }

    func googleSignIn(identityToken: String, challengeID: String) async throws -> FederatedAuthResult {
        do {
            return try await federatedSignIn("auth/google/login", ["identity_token": identityToken, "challenge_id": challengeID])
        } catch ChatError.http(404, _, _) {
            throw ChatError.http(404, "google_unavailable", "")
        }
    }

    func beginGitHubSignIn() async throws -> GitHubAuthFlow {
        let flow: GitHubAuthFlow = try await post("auth/github/start", [:])
        guard flow.isValid else { throw GitHubAuthFlow.invalidAuthorization }
        return flow
    }

    func completeGitHubSignIn(_ flow: GitHubAuthFlow, callback: URL) async throws -> FederatedAuthResult {
        let code = try flow.authorizationCode(from: callback)
        return try await federatedSignIn("auth/github/login", ["state": flow.state, "handoff_token": flow.handoff_token, "code": code])
    }

    func qqSignIn(accessToken: String) async throws -> FederatedAuthResult {
        do {
            return try await federatedSignIn("auth/qq/login", [
                "access_token": accessToken, "supports_optional_email": "true"
            ])
        } catch ChatError.http(404, _, _) {
            throw ChatError.http(404, "qq_unavailable", "")
        }
    }

    func sendQQRegistrationCode(_ registration: FederatedRegistration, email: String) async throws {
        guard registration.baseURL == baseURL,
              registration.requiresEmailVerification || registration.allowsEmailVerification else { throw CancellationError() }
        let result: OKResponse = try await post("auth/qq/email-code", [
            "registration_token": registration.token, "email": email
        ])
        guard result.ok else { throw ChatError.invalidResponse("") }
    }

    func completeRegistration(_ registration: FederatedRegistration, username: String, avatar: String? = nil,
                              email: String = "", code: String = "") async throws -> AuthSession {
        guard registration.baseURL == baseURL else { throw CancellationError() }
        var values = ["registration_token": registration.token, "username": username]
        if let avatar { values["avatar"] = avatar }
        if registration.requiresEmailVerification || (registration.allowsEmailVerification && !email.isEmpty) {
            values["email"] = email
            values["code"] = code
        }
        let response: TokenResponse = try await post("auth/federated/register", values)
        return try await session(token: response.token)
    }

    private func federatedSignIn(_ path: String, _ values: [String: String]) async throws -> FederatedAuthResult {
        let response: FederatedTokenResponse = try await post(path, values)
        switch (response.token, response.registration_token) {
        case (let token?, nil):
            return .authenticated(try await session(token: token))
        case (nil, let token?) where token.utf8.count == 64 && token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }):
            return .registration(FederatedRegistration(token: token, baseURL: baseURL,
                                                       requiresEmailVerification: response.requires_email_verification == true,
                                                       allowsEmailVerification: response.allows_email_verification == true))
        default:
            throw ChatError.credentials
        }
    }

    func linkApple(identityToken: String, challengeID: String, token: String) async throws -> AppleAccountLink {
        try await post("auth/apple/link", ["identity_token": identityToken, "challenge_id": challengeID], token: token)
    }

    func appleAccount(token: String) async throws -> AppleAccountLink {
        try await client.json(at: baseURL.appending(path: "auth/apple"), token: token)
    }

    static func appleMessage(for error: Error) -> String {
        if case let ChatError.http(_, code, _) = error {
            switch code {
            case "apple_revocation_unavailable": return L10n.text("Apple 账号注销服务尚未完成配置，请联系管理员。")
            case "apple_deletion_proof_required", "apple_revocation_failed": return L10n.text("请使用已绑定的 Apple 账号重新确认注销。")
            case "apple_link_required": return L10n.text("请先登录现有账号，再到账号管理中绑定 Apple。")
            case "apple_already_linked": return L10n.text("此 Apple 账号或当前账号已有其他绑定。")
            case "apple_email_required": return L10n.text("请允许 Apple 提供邮箱后重试。")
            case "apple_unavailable": return L10n.text("服务暂时不可用，请稍后重试。")
            case "account_unavailable": return L10n.text("此账号目前不可用。")
            case "unauthorized", "session_expired": return L10n.text("登录已过期，请重新登录。")
            default: break
            }
        }
        return L10n.text("Apple 授权未完成，请重试。")
    }

    func signIn(account: String, password: String) async throws -> AuthSession {
        let result: TokenResponse = try await post("auth/login", ["account": account, "password": password])
        return try await session(token: result.token)
    }

    func accountExists(_ account: String) async throws -> Bool {
        struct Result: Decodable { let registered: Bool }
        let result: Result = try await post("auth/check", ["account": account])
        return result.registered
    }

    func sendCode(email: String, purpose: EmailPurpose, verification: String? = nil) async throws {
        var values = ["email": email, "purpose": purpose.rawValue]
        if purpose == .reset {
            guard let verification, !verification.isEmpty else { throw ChatError.invalidResponse(L10n.text("重置密码需要完成安全验证。")) }
            values["cf-turnstile-response"] = verification
        }
        let result: OKResponse = try await post("auth/email-code", values)
        guard result.ok else { throw ChatError.invalidResponse(L10n.text("验证码发送失败，请重试。")) }
    }

    func emailLogin(email: String, code: String) async throws -> AuthSession {
        let result: TokenResponse = try await post("auth/email-login", ["email": email, "code": code])
        return try await session(token: result.token)
    }

    func signUp(email: String, username: String, avatar: String? = nil, code: String, password: String) async throws -> AuthSession {
        var values = ["email": email, "username": username, "code": code, "password": password]
        if let avatar { values["avatar"] = avatar }
        let result: TokenResponse = try await post("auth/signup", values)
        return try await session(token: result.token)
    }

    func resetPassword(email: String, code: String, password: String) async throws {
        let proof: ResetResponse = try await post("auth/reset-verify", ["email": email, "code": code])
        let result: OKResponse = try await post("auth/reset-password", ["email": email, "resetToken": proof.resetToken, "password": password])
        guard result.ok else { throw ChatError.invalidResponse(L10n.text("重置未完成，请重新验证。")) }
    }

    func session(token: String) async throws -> AuthSession {
        guard !token.isEmpty, token.count <= 1024, token.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw ChatError.invalidResponse(L10n.text("登录凭据无效，请重新登录。"))
        }
        let profile: AccountProfile = try await client.json(at: baseURL.appending(path: "auth/me"), token: token)
        guard profile.id > 0, !profile.email.isEmpty || AuthInputPolicy.username(profile.username ?? "") != nil else {
            throw ChatError.invalidResponse(L10n.text("账号信息无效，请更新登录服务。"))
        }
        return AuthSession(token: token, profile: profile)
    }

    func logout(token: String) async throws {
        let result: OKResponse = try await post("auth/logout", [:], token: token)
        guard result.ok else { throw ChatError.invalidResponse(L10n.text("服务端退出未确认。")) }
    }

    func catalog(token: String) async throws -> OfficialCatalog {
        try await client.json(at: baseURL.appending(path: "tochat/quota"), token: token)
    }

    func mobileModelCatalog(token: String) async throws -> OfficialCatalog {
        try await client.json(at: baseURL.appending(path: "mobile/official-models"), token: token, timeout: 5)
    }

    func verifyTrial(token: String, verification: String) async throws {
        let result: VerificationResponse = try await post("auth/human-verification", ["cf-turnstile-response": verification], token: token)
        guard result.ok, result.verified else { throw ChatError.invalidResponse(L10n.text("验证尚未完成，请重试。")) }
    }

    func verificationURL(purpose: VerificationPurpose, dark: Bool) -> URL {
        let url = baseURL.appending(path: "auth/mobile/verification")
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "action", value: purpose.rawValue), URLQueryItem(name: "theme", value: dark ? "dark" : "light")]
        return components.url!
    }

    static func errorMessage(for failure: Error, passwordReset: Bool = false) -> String {
        guard let failure = failure as? ChatError else { return L10n.text("无法连接登录服务，请检查网络后重试。") }
        switch failure {
        case .http(let status, let code, let detail):
            switch code {
            case "invalid_username": return L10n.text("用户名需为 2–32 位字母、数字、下划线或连字符。")
            case "username_taken": return L10n.text("该用户名已被使用，请换一个。")
            case "registration_expired": return L10n.text("授权已过期，请重新授权后注册。")
            case "identity_registered": return L10n.text("此账号已注册，请重新登录。")
            case "google_authorization_invalid": return L10n.text("Google 授权未完成，请重试。")
            case "google_unavailable": return L10n.text("Google 登录暂不可用，请稍后重试。")
            case "google_email_required": return L10n.text("请使用已验证邮箱的 Google 账号。")
            case "github_authorization_invalid": return L10n.text("GitHub 授权未完成，请重试。")
            case "github_email_required": return L10n.text("请先验证 GitHub 账号的邮箱。")
            case "github_not_configured": return L10n.text("GitHub 登录暂未配置。")
            case "qq_authorization_invalid": return L10n.text("QQ 授权未完成，请重试。")
            case "qq_unavailable": return L10n.text("QQ 登录暂不可用，请稍后重试。")
            case "email_unavailable": return L10n.text("验证码发送失败，请重试。")
            case "invalid_code": return L10n.text("验证码错误或已过期。")
            case "account_unavailable": return L10n.text("此账号目前不可用。")
            default: break
            }
            switch status {
            case 400, 422: return L10n.text("填写的信息未通过验证，请检查账号、密码或验证码后重试。")
            case 401: return L10n.text("账号、密码或验证码无效，或登录已失效。请检查后重试。")
            case 403:
                let code = code?.lowercased() ?? ""
                if ["account_banned", "account_disabled", "account_suspended"].contains(code) {
                    return L10n.text("账号已被停用，请查看账号状态或联系支持。")
                }
                let verification = ["human_verification_failed", "human_verification_required", "captcha_required", "turnstile_required"].contains(code)
                    || detail.contains("人机") || detail.localizedCaseInsensitiveContains("turnstile")
                    || detail.localizedCaseInsensitiveContains("captcha")
                if verification {
                    return passwordReset
                        ? L10n.text("安全验证未通过或已过期，请重新完成验证后提交重置请求。")
                        : L10n.text("登录服务仍要求旧版人机验证，但当前客户端已移除登录和注册验证。请更新服务端后重试，这不代表账号被停用。")
                }
                if code == "gateway_challenge" {
                    return L10n.text("登录请求被服务网关拦截（HTTP 403），请检查网络或稍后重试。这不代表账号被停用。")
                }
                return L10n.text("登录服务拒绝了本次请求（HTTP 403），请检查网络或服务配置后重试。")
            case 409: return L10n.text("此账号已注册或当前信息无法使用，请尝试登录或重置密码。")
            case 429: return L10n.text("请求过于频繁，请稍后重试。")
            case 500...599: return L10n.text("登录服务暂时不可用，请稍后重试。")
            default: return L10n.text("请求未完成，请检查输入或稍后重试。")
            }
        case .invalidURL: return L10n.text("登录服务地址无效，请通过帮助联系支持。")
        case .invalidResponse: return L10n.text("登录服务未能确认请求结果，请稍后重试。")
        case .credentials: return L10n.text("无法安全读取或保存登录凭据，请解锁设备后重试。")
        case .storage: return L10n.text("无法保存本机账号数据，请检查设备存储空间后重试。")
        case .interrupted: return L10n.text("连接已中断，请检查网络后重试。")
        case .noModel: return L10n.text("暂时无法完成登录，请稍后重试。")
        }
    }

    private func post<T: Decodable>(_ path: String, _ values: [String: String], token: String? = nil) async throws -> T {
        try await client.json(at: baseURL.appending(path: path), method: "POST", token: token, body: JSONEncoder().encode(values))
    }
}

private struct TokenResponse: Decodable { let token: String }
private struct FederatedTokenResponse: Decodable {
    let token: String?
    let registration_token: String?
    let requires_email_verification: Bool?
    let allows_email_verification: Bool?
}
private struct OKResponse: Decodable { let ok: Bool }
private struct ResetResponse: Decodable { let resetToken: String }
private struct VerificationResponse: Decodable { let ok: Bool; let verified: Bool }
