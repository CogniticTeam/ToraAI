import AuthenticationServices
import Foundation
import UIKit

/// Passkey sign-in with Apple's system sheet, on the same flow API Covey for Mac uses.
///
/// 1. `POST /auth/passkeys/start` opens a five-minute flow (`id` + `pollSecret`, secret stays in memory).
/// 2. `POST /auth/passkeys/options` returns WebAuthn options bound to the flow.
/// 3. The system sheet signs the challenge for relying party `cogniticteam.com`.
/// 4. `POST /auth/passkeys/verify` checks the assertion and hands back a one-time return code.
/// 5. `POST /auth/passkeys/poll` with that code releases the session token.
///
/// Needs `webcredentials:cogniticteam.com` in the entitlements and this app listed under
/// `webcredentials` in https://cogniticteam.com/.well-known/apple-app-site-association.
enum PasskeySignIn {
    static let relyingParty = "cogniticteam.com"

    enum Failure: LocalizedError {
        case canceled, noCredential, unavailable, rejected(String?)
        var errorDescription: String? {
            switch self {
            case .canceled: L10n.text("已取消通行密钥登录。")
            case .noCredential: L10n.text("没有找到 Covey 的通行密钥。请先用其他方式登录，再在桌面版添加通行密钥。")
            case .unavailable: L10n.text("通行密钥登录暂时不可用，请使用其他方式登录。")
            case .rejected(let detail): detail ?? L10n.text("无法验证此通行密钥，请重试。")
            }
        }
    }

    struct Flow: Decodable { let id: String; let pollSecret: String }
    struct Challenge: Decodable {
        struct Options: Decodable {
            let challenge: String
            let rpId: String?
            let allowCredentials: [Credential]?
            struct Credential: Decodable { let id: String }
        }
        let id: String
        let options: Options
    }
    struct Verified: Decodable { let verified: Bool; let code: String? }
    struct Poll: Decodable { let status: String; let token: String? }
}

extension Data {
    init?(base64URL value: String) {
        var base64 = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

extension AuthService {
    /// Runs the whole passkey ceremony and returns the signed-in session.
    @MainActor
    func passkeySignIn(anchor: ASPresentationAnchor, language: String) async throws -> AuthSession {
        struct Start: Encodable { let purpose = "login"; let language: String }
        let flow: PasskeySignIn.Flow = try await client.json(at: baseURL.appending(path: "auth/passkeys/start"), method: "POST",
                                                           body: JSONEncoder().encode(Start(language: language)))
        var finished = false
        defer {
            // A flow that did not finish is canceled so its challenge cannot be used later.
            if !finished {
                let client = self.client, url = baseURL.appending(path: "auth/passkeys/cancel")
                let body = try? JSONEncoder().encode(["id": flow.id, "pollSecret": flow.pollSecret])
                Task.detached { _ = try? await client.json(at: url, method: "POST", body: body) as OKResult }
            }
        }
        let challenge: PasskeySignIn.Challenge = try await client.json(at: baseURL.appending(path: "auth/passkeys/options"), method: "POST",
                                                                      body: JSONEncoder().encode(["flow": flow.id]))
        guard challenge.options.rpId == nil || challenge.options.rpId == PasskeySignIn.relyingParty,
              let challengeBytes = Data(base64URL: challenge.options.challenge) else { throw PasskeySignIn.Failure.unavailable }

        let credential = try await PasskeyAssertion(anchor: anchor).run(
            challenge: challengeBytes,
            allowed: (challenge.options.allowCredentials ?? []).compactMap { Data(base64URL: $0.id) })
        let id = credential.credentialID.base64URL
        var response: [String: String] = [
            "clientDataJSON": credential.rawClientDataJSON.base64URL,
            "authenticatorData": (credential.rawAuthenticatorData ?? Data()).base64URL,
            "signature": (credential.signature ?? Data()).base64URL,
        ]
        if let handle = credential.userID, !handle.isEmpty { response["userHandle"] = handle.base64URL }
        struct Verify: Encodable {
            let flow: String; let id: String; let response: Response
            struct Response: Encodable {
                let id: String; let rawId: String; let type = "public-key"; let authenticatorAttachment = "platform"
                let clientExtensionResults: [String: String] = [:]; let response: [String: String]
            }
        }
        let verified: PasskeySignIn.Verified
        do {
            verified = try await client.json(at: baseURL.appending(path: "auth/passkeys/verify"), method: "POST",
                body: JSONEncoder().encode(Verify(flow: flow.id, id: challenge.id, response: .init(id: id, rawId: id, response: response))))
        } catch ChatError.http(_, _, let detail) {
            throw PasskeySignIn.Failure.rejected(detail)
        }
        guard verified.verified, let code = verified.code else { throw PasskeySignIn.Failure.rejected(nil) }
        struct PollBody: Encodable { let id: String; let pollSecret: String; let code: String }
        let poll: PasskeySignIn.Poll = try await client.json(at: baseURL.appending(path: "auth/passkeys/poll"), method: "POST",
            body: JSONEncoder().encode(PollBody(id: flow.id, pollSecret: flow.pollSecret, code: code)))
        guard poll.status == "complete", let token = poll.token else { throw PasskeySignIn.Failure.rejected(nil) }
        finished = true
        return try await session(token: token)
    }
}

private struct OKResult: Decodable { let ok: Bool }

/// One assertion request on Apple's passkey sheet.
@MainActor
private final class PasskeyAssertion: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    private var continuation: CheckedContinuation<ASAuthorizationPlatformPublicKeyCredentialAssertion, Error>?
    private var controller: ASAuthorizationController?

    init(anchor: ASPresentationAnchor) { self.anchor = anchor }

    func run(challenge: Data, allowed: [Data]) async throws -> ASAuthorizationPlatformPublicKeyCredentialAssertion {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: PasskeySignIn.relyingParty)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        request.userVerificationPreference = .required
        request.allowedCredentials = allowed.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                controller.performRequests()
            }
        } onCancel: {
            Task { @MainActor in self.controller?.cancel() }
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        if let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion {
            continuation?.resume(returning: credential)
        } else {
            continuation?.resume(throwing: PasskeySignIn.Failure.unavailable)
        }
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let failure: Error
        switch (error as? ASAuthorizationError)?.code {
        case .canceled: failure = PasskeySignIn.Failure.canceled
        case .failed, .notHandled, .invalidResponse: failure = PasskeySignIn.Failure.noCredential
        default: failure = PasskeySignIn.Failure.unavailable
        }
        continuation?.resume(throwing: failure)
        continuation = nil
    }
}
