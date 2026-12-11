import Foundation

@MainActor
final class QQAccountSignIn: NSObject, TencentSessionDelegate {
    static let shared = QQAccountSignIn()

    private var authorization: TencentOAuth?
    private var operation: UUID?
    private var result: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?

    static let privacyURL = URL(string: "https://wiki.connect.qq.com/qq%E4%BA%92%E8%81%94sdk%E9%9A%90%E7%A7%81%E4%BF%9D%E6%8A%A4%E5%A3%B0%E6%98%8E/")!

    func accessToken() async throws -> String {
        guard operation == nil else { throw CancellationError() }
        guard let appID = Bundle.main.object(forInfoDictionaryKey: "CoveyQQAppID") as? String,
              let link = Bundle.main.object(forInfoDictionaryKey: "CoveyQQUniversalLink") as? String else {
            throw ChatError.http(503, "qq_unavailable", "")
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                operation = id
                result = continuation
                TencentOAuth.setIsUserAgreedAuthorization(true)
                let oauth = TencentOAuth.sharedInstance()!
                oauth.setupAppId(appID, enableUniveralLink: true, universalLink: link, delegate: self)
                oauth.authShareType = AuthShareType_QQ
                authorization = oauth
                guard oauth.authorize(["get_simple_userinfo"]) else {
                    finish(.failure(Self.invalidAuthorization), operation: id)
                    return
                }
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    self?.finish(.failure(Self.invalidAuthorization), operation: id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(.failure(CancellationError()), operation: id)
            }
        }
    }

    @discardableResult
    static func handle(_ url: URL) -> Bool {
        guard shared.operation != nil else { return false }
        if url.scheme == "https",
           url.host == "cogniticteam.com",
           url.path.hasPrefix("/qq_conn/1906477145/"),
           TencentOAuth.canHandleUniversalLink(url) {
            return TencentOAuth.handleUniversalLink(url)
        }
        guard ["tencent1906477145", "qq71a28859"].contains(url.scheme?.lowercased() ?? ""),
              TencentOAuth.canHandleOpen(url) else { return false }
        return TencentOAuth.handleOpen(url)
    }

    nonisolated func tencentDidLogin() {
        Task { @MainActor in
            guard let operation else { return }
            if let token = authorization?.accessToken, !token.isEmpty {
                finish(.success(token), operation: operation)
            } else {
                finish(.failure(Self.invalidAuthorization), operation: operation)
            }
        }
    }

    nonisolated func tencentDidNotLogin(_ cancelled: Bool) {
        Task { @MainActor in
            guard let operation else { return }
            finish(.failure(cancelled ? CancellationError() : Self.invalidAuthorization), operation: operation)
        }
    }

    nonisolated func tencentDidNotNetWork() {
        Task { @MainActor in
            guard let operation else { return }
            finish(.failure(URLError(.notConnectedToInternet)), operation: operation)
        }
    }

    private static var invalidAuthorization: ChatError { .http(401, "qq_authorization_invalid", "") }

    private func finish(_ outcome: Result<String, Error>, operation id: UUID) {
        guard operation == id else { return }
        operation = nil
        timeout?.cancel()
        timeout = nil
        let continuation = result
        result = nil
        // Covey retains only its own session after the server verifies the QQ token.
        authorization?.sessionDelegate = nil
        authorization?.deleteCachedToken()
        authorization?.deleteOpenId()
        authorization?.logout(self)
        authorization = nil
        continuation?.resume(with: outcome)
    }
}
