import Foundation
import XCTest
@testable import CoveyChatCore

final class NetworkTests: XCTestCase {
    private let origin = URL(string: "https://api.fixture.invalid")!

    @MainActor
    func testGuestChatSendsOnlyTextToCoveyWithoutAUserSession() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/mobile/guest/chat")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let payload = try fixtureRequestBody(request)
            XCTAssertEqual(Set(payload.keys), ["messages"])
            XCTAssertEqual(payload["messages"] as? [[String: String]], [["role": "user", "content": "guest prompt"]])
            return .stream([try fixtureDelta(text: "fixture reply", finish: "stop"), "[DONE]"])
        }
        var reply = ""
        let service = GuestChatService(baseURL: origin, client: TestURLProtocol.client())
        try await service.reply(to: [GuestMessage(role: .user, content: "guest prompt")]) { reply += $0 }
        XCTAssertEqual(reply, "fixture reply")
    }

    func testAppStoreBindingUsesCoveyAuthorizationAndSubmitsTheSignedTransaction() async throws {
        let accountToken = UUID(uuidString: "8f4a3a49-7afb-4c6f-ae50-c4d061cbd312")!
        TestURLProtocol.install { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-tora-account")
            switch request.url?.path {
            case "/billing/app-store/account-token":
                return try .json(["appAccountToken": accountToken.uuidString])
            case "/billing/app-store/transactions":
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body.keys.sorted(), ["signedTransaction"])
                if body["signedTransaction"] as? String == "current.account.signature" {
                    return try .json(["ok": true])
                }
                return try .json(["code": "app_store_account_mismatch", "detail": "Wrong Covey account"], status: 409)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let service = AccountDataService(client: TestURLProtocol.client(), baseURL: origin, token: "fixture-tora-account")
        let token = try await service.appStoreAccountToken()
        XCTAssertEqual(token.appAccountToken, accountToken)
        try await service.syncAppStoreTransaction("current.account.signature")
        do {
            try await service.syncAppStoreTransaction("other.account.signature")
            XCTFail("A transaction bound to another account must not be acknowledged")
        } catch let error as ChatError {
            XCTAssertEqual(error, .http(409, "app_store_account_mismatch", "Wrong Covey account"))
        }
    }

    func testHTTPSAddressValidationAndOriginComparison() throws {
        XCTAssertEqual(try HTTPClient.httpsURL(" HTTPS://EXAMPLE.COM:443/v1/ ").absoluteString, "https://example.com/v1")
        XCTAssertEqual(try HTTPClient.httpsURL("https://example.com/", originOnly: true).absoluteString, "https://example.com")
        for address in ["http://example.com", "https://user:secret@example.com", "https://example.com?token=x", "https://example.com#x", "file:///tmp/example", "not a URL"] {
            XCTAssertThrowsError(try HTTPClient.httpsURL(address))
        }
        XCTAssertThrowsError(try HTTPClient.httpsURL("https://example.com/v1", originOnly: true))
        XCTAssertTrue(HTTPClient.sameOrigin(URL(string: "https://example.com/v1")!, URL(string: "https://EXAMPLE.com:443/elsewhere")!))
        for target in ["http://example.com", "https://example.com:8443", "https://example.com.evil.invalid", "https://user@example.com"] {
            XCTAssertFalse(HTTPClient.sameOrigin(URL(string: "https://example.com")!, URL(string: target)!))
        }
    }

    func testOfficialStreamDirectlyUsesDeepSeekAndSeparatesReasoning() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-tochat-mode"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-tochat-message-id"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-tochat-request-id"))
            let body = try fixtureRequestBody(request)
            XCTAssertEqual(body["model"] as? String, "deepseek-flash")
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertEqual(body["reasoning_effort"] as? String, "high")
            XCTAssertNil(body["tools"])
            return .stream([
                try fixtureDelta(reasoning: "先思考"), try fixtureDelta(text: "你好"),
                try fixtureDelta(text: "，世界。", finish: "stop"), "[DONE]"
            ])
        }
        let model = ChatModel(id: "official-deepseek-flash", name: "DeepSeek Flash", model: "deepseek-flash", source: .official, baseURL: nil, efforts: ["low", "high"], allowed: true)
        let service = ChatService(client: TestURLProtocol.client())
        var events: [ChatEvent] = []
        for try await event in service.stream(model: model, credential: "fixture-session", messages: [WireMessage(role: .user, content: "你好")], effort: "high", messageID: "message-fixture-123", requestID: "request-fixture-123") { events.append(event) }
        XCTAssertEqual(events, [.reasoning("先思考"), .text("你好"), .text("，世界。"), .finished("stop")])
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testCustomStreamUsesOnlyConfiguredEndpointAndCredential() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://custom.fixture.invalid/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer custom-fixture-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "x-tochat-mode"))
            let body = try fixtureRequestBody(request)
            XCTAssertNil(body["reasoning_effort"])
            return .stream([try fixtureDelta(text: "真实协议路径", finish: "stop"), "[DONE]"])
        }
        let service = ChatService(client: TestURLProtocol.client())
        var text = ""
        for try await event in service.stream(model: custom(), credential: "custom-fixture-key", messages: [WireMessage(role: .user, content: "Question")], effort: nil) {
            if case .text(let part) = event { text += part }
        }
        XCTAssertEqual(text, "真实协议路径")
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testIncompleteStreamKeepsPartialEventsAndFailsWithoutRetry() async throws {
        TestURLProtocol.install { _ in .stream([try fixtureDelta(text: "部分内容")]) }
        let service = ChatService(client: TestURLProtocol.client())
        var received: [ChatEvent] = []
        do {
            for try await event in service.stream(model: custom(), credential: nil, messages: [], effort: nil) { received.append(event) }
            XCTFail("An EOF without a finish marker must not become a successful reply")
        } catch { XCTAssertEqual(error as? ChatError, .interrupted) }
        XCTAssertEqual(received, [.text("部分内容")])
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testExplicitFinishReasonMayEndAStreamWithoutDone() async throws {
        TestURLProtocol.install { _ in .stream([try fixtureDelta(text: "有限回复", finish: "length")]) }
        var received: [ChatEvent] = []
        let service = ChatService(client: TestURLProtocol.client())
        for try await event in service.stream(model: custom(), credential: nil, messages: [], effort: nil) { received.append(event) }
        XCTAssertEqual(received.last, .finished("length"))
    }

    func testHTTPErrorCodesAndSecretRedaction() async throws {
        TestURLProtocol.install { _ in try .json(["code": "human_verification_required", "detail": "Do not show private-fixture-key"], status: 403) }
        let service = ChatService(client: TestURLProtocol.client())
        do {
            for try await _ in service.stream(model: custom(), credential: "private-fixture-key", messages: [], effort: nil) {}
            XCTFail("A rejected upstream must fail")
        } catch {
            let failure = try XCTUnwrap(error as? ChatError)
            XCTAssertTrue(failure.requiresVerification)
            XCTAssertFalse(failure.localizedDescription.contains("private-fixture-key"))
        }
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testMalformedOrNonStreamingResponsesNeverInventReplies() async throws {
        let fixtures = [
            try HTTPFixture.json(["choices": []]),
            HTTPFixture.stream(["not-json", "[DONE]"]),
            HTTPFixture.stream(["[DONE]"]),
            HTTPFixture.stream(["{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0}]} }]} ", "[DONE]"])
        ]
        for fixture in fixtures {
            TestURLProtocol.install { _ in fixture }
            let service = ChatService(client: TestURLProtocol.client())
            do {
                for try await _ in service.stream(model: custom(), credential: nil, messages: [], effort: nil) {}
                XCTFail("Invalid service data must fail")
            } catch { XCTAssertNotNil(error as? ChatError) }
            XCTAssertEqual(TestURLProtocol.requests.count, 1)
        }
    }

    func testUnsupportedEffortAndMissingOfficialLoginDoNotSend() async throws {
        TestURLProtocol.install { _ in XCTFail("This request must fail before transport"); return .stream([]) }
        let service = ChatService(client: TestURLProtocol.client())
        do {
            for try await _ in service.stream(model: custom(), credential: nil, messages: [], effort: "high") {}
            XCTFail("Unsupported effort must fail")
        } catch { XCTAssertNotNil(error as? ChatError) }
        let official = ChatModel(id: "official-deepseek-flash", name: "DeepSeek Flash", model: "deepseek-flash", source: .official, baseURL: nil, efforts: [], allowed: true)
        do {
            for try await _ in service.stream(model: official, credential: nil, messages: [], effort: nil) {}
            XCTFail("Official inference requires authentication")
        } catch { XCTAssertFalse((error as? ChatError)?.requiresLogin == true) }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testLoginChecksStableIdentityAfterReceivingToken() async throws {
        TestURLProtocol.install { request in
            switch request.url?.path {
            case "/auth/login":
                let values = try fixtureRequestBody(request)
                XCTAssertEqual(values["account"] as? String, "person@fixture.invalid")
                XCTAssertEqual(values["password"] as? String, "fixture-password")
                XCTAssertNil(values["cf-turnstile-response"])
                XCTAssertEqual(Set(values.keys), ["account", "password"])
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["token": "fixture-session", "email": "person@fixture.invalid"])
            case "/auth/me":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
                XCTAssertNil(request.url?.query)
                return try .json(["id": 42, "email": "person@fixture.invalid", "username": NSNull(), "banned": false])
            default: throw URLError(.unsupportedURL)
            }
        }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        let session = try await service.signIn(account: "person@fixture.invalid", password: "fixture-password")
        XCTAssertEqual(session.profile.id, 42)
        XCTAssertEqual(session.token, "fixture-session")
        XCTAssertEqual(TestURLProtocol.requests.count, 2)
    }

    func testInvalidOrVersionlessAccountDataIsNotAccepted() async throws {
        TestURLProtocol.install { _ in try .json(["email": "person@fixture.invalid"]) }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        do { _ = try await service.session(token: "fixture-session"); XCTFail("Stable id is required") }
        catch { XCTAssertNotNil(error as? ChatError) }
        TestURLProtocol.install { _ in XCTFail("Unsafe token must not reach HTTP"); return try .json([:]) }
        do { _ = try await service.session(token: "header\ninjection"); XCTFail("Unsafe token") }
        catch { XCTAssertNotNil(error as? ChatError) }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testLoginAndSignupEmailCodesDoNotRequireOrForwardCaptchaProof() async throws {
        for purpose in [EmailPurpose.login, .signup] {
            for verification in [nil, "unnecessary-proof-fixture"] as [String?] {
                TestURLProtocol.install { request in
                    XCTAssertEqual(request.url?.path, "/auth/email-code")
                    XCTAssertEqual(request.httpMethod, "POST")
                    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                    let values = try fixtureRequestBody(request)
                    XCTAssertEqual(values["email"] as? String, "person@fixture.invalid")
                    XCTAssertEqual(values["purpose"] as? String, purpose.rawValue)
                    XCTAssertEqual(Set(values.keys), ["email", "purpose"])
                    XCTAssertNil(values["cf-turnstile-response"])
                    return try .json(["ok": true])
                }
                let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
                try await service.sendCode(email: "person@fixture.invalid", purpose: purpose, verification: verification)
                XCTAssertEqual(TestURLProtocol.requests.count, 1)
            }
        }
    }

    func testResetEmailCodeRequiresProofBeforeTransportAndSendsItOnlyInBody() async throws {
        TestURLProtocol.install { _ in XCTFail("Reset without proof must not send"); return try .json(["ok": true]) }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        for verification in [nil, ""] as [String?] {
            do {
                try await service.sendCode(email: "person@fixture.invalid", purpose: .reset, verification: verification)
                XCTFail("Password reset requires security verification")
            } catch { XCTAssertNotNil(error as? ChatError) }
        }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/email-code")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let values = try fixtureRequestBody(request)
            XCTAssertEqual(values["purpose"] as? String, "reset")
            XCTAssertEqual(values["cf-turnstile-response"] as? String, "reset-proof-fixture")
            XCTAssertEqual(Set(values.keys), ["email", "purpose", "cf-turnstile-response"])
            return try .json(["ok": true])
        }
        try await service.sendCode(email: "person@fixture.invalid", purpose: .reset, verification: "reset-proof-fixture")
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testUnsafeAuthorizationCannotReachTransport() async throws {
        TestURLProtocol.install { _ in XCTFail("Invalid credentials must not reach HTTP"); return try .json([:]) }
        for key in ["key\r\ninjection", "key\tvalue", "key value", String(repeating: "k", count: 8193)] {
            do {
                let _: [String: String] = try await TestURLProtocol.client().json(at: origin, token: key)
                XCTFail("Unsafe Authorization value")
            } catch { XCTAssertEqual(error as? ChatError, .credentials) }
        }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testVerificationURLCarriesOnlyPurposeAndTheme() throws {
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        let url = service.verificationURL(purpose: .trial, dark: true)
        XCTAssertEqual(url.path, "/auth/mobile/verification")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query, [URLQueryItem(name: "action", value: "free_trial"), URLQueryItem(name: "theme", value: "dark")])
        XCTAssertNil(url.user)
        XCTAssertNil(url.fragment)
    }

    func testOfficialPolicyRejectsEveryOtherModelBeforeTransportEvenWithAValidToken() async throws {
        XCTAssertEqual(OfficialChatPolicy.modelID, "deepseek-flash")
        XCTAssertEqual(OfficialChatPolicy.selectionID, "official-deepseek-flash")
        TestURLProtocol.install { _ in XCTFail("Disallowed official model must not send or fall back"); return .stream([]) }
        let service = ChatService(client: TestURLProtocol.client())
        for modelID in ["legacy-official-model", "deepseek-chat", "deepseek-reasoner", "", "DEEPSEEK-FLASH"] {
            // Even a spoofed selection ID cannot bypass the final transport policy.
            let model = ChatModel(id: "official-deepseek-flash", name: "Old official", model: modelID,
                                  source: .official, baseURL: nil, efforts: [], allowed: true)
            do {
                for try await _ in service.stream(model: model, credential: "policy-session-fixture", messages: [], effort: nil) {}
                XCTFail("Only the native official policy model may be sent")
            } catch { XCTAssertEqual(error as? ChatError, .noModel) }
        }
        let disabled = ChatModel(id: "official-deepseek-flash", name: "Disabled", model: "deepseek-flash",
                                 source: .official, baseURL: nil, efforts: [], allowed: false)
        do {
            for try await _ in service.stream(model: disabled, credential: "policy-session-fixture", messages: [], effort: nil) {}
            XCTFail("A disabled official model must not send")
        } catch { XCTAssertEqual(error as? ChatError, .noModel) }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testQuotaAndServerErrorsNeverReplayOrLeakCredentialsForEitherChatRoute() async throws {
        let official = ChatModel(id: "official-deepseek-flash", name: "DeepSeek Flash", model: "deepseek-flash",
                                 source: .official, baseURL: nil, efforts: [], allowed: true)
        for model in [custom(), official] {
            for status in [401, 429, 503] {
                TestURLProtocol.install { _ in
                    var response = try HTTPFixture.json(["code": "fixture_rejection", "error": ["message": "Rejected secret-error-fixture"]], status: status)
                    response.headers["Retry-After"] = "1"
                    return response
                }
                let service = ChatService(client: TestURLProtocol.client())
                var received: [ChatEvent] = []
                do {
                    for try await event in service.stream(model: model, credential: "secret-error-fixture", messages: [], effort: nil) { received.append(event) }
                    XCTFail("HTTP \(status) must fail without automatic replay")
                } catch {
                    guard case .http(let actual, let code, let message) = try XCTUnwrap(error as? ChatError) else {
                        return XCTFail("Expected typed HTTP error")
                    }
                    XCTAssertEqual(actual, status)
                    XCTAssertEqual(code, model.source == .official && status == 401 ? "deepseek_credentials" : "fixture_rejection")
                    XCTAssertFalse(message.contains("secret-error-fixture"))
                }
                XCTAssertTrue(received.isEmpty)
                XCTAssertEqual(TestURLProtocol.requests.count, 1)
            }
        }
    }

    func testStreamEmbeddedErrorsAreRedactedAndDoNotReplayPartialContent() async throws {
        TestURLProtocol.install { _ in
            .stream([try fixtureDelta(text: "已收到的内容"), "{\"error\":{\"message\":\"Do not display stream-secret-fixture\"}}", "[DONE]"])
        }
        let service = ChatService(client: TestURLProtocol.client())
        var received: [ChatEvent] = []
        do {
            for try await event in service.stream(model: custom(), credential: "stream-secret-fixture", messages: [], effort: nil) { received.append(event) }
            XCTFail("An upstream error after partial content must fail")
        } catch {
            let failure = try XCTUnwrap(error as? ChatError)
            XCTAssertFalse(failure.localizedDescription.contains("stream-secret-fixture"))
        }
        XCTAssertEqual(received, [.text("已收到的内容")])
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testInsecureCustomAddressFailsBeforeTransportAndNeverFallsBackToOfficial() async throws {
        TestURLProtocol.install { _ in XCTFail("TLS policy must reject plaintext before transport"); return .stream([]) }
        let service = ChatService(client: TestURLProtocol.client())
        let model = ChatModel(id: "custom-insecure", name: "Insecure", model: "fixture-model", source: .custom,
                              baseURL: "http://custom.fixture.invalid/v1", efforts: [], allowed: true)
        do {
            for try await _ in service.stream(model: model, credential: "tls-key-fixture", messages: [], effort: nil) {}
            XCTFail("Custom providers may not downgrade TLS")
        } catch { XCTAssertEqual(error as? ChatError, .invalidURL) }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testCertificateErrorsAreNotConvertedIntoSuccessfulResponsesOrRetries() async throws {
        TestURLProtocol.install { _ in throw URLError(.serverCertificateUntrusted) }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        do {
            _ = try await service.session(token: "tls-session-fixture")
            XCTFail("A certificate validation failure must fail closed")
        } catch { XCTAssertEqual((error as? URLError)?.code, .serverCertificateUntrusted) }
        XCTAssertEqual(TestURLProtocol.requests.count, 1)
    }

    func testEmailLoginAndRegistrationBothRequireStableMeIdentityBeforeReturningSession() async throws {
        for isRegistration in [false, true] {
            TestURLProtocol.install { request in
                if request.url?.path == "/auth/me" {
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer email-session-fixture")
                    return try .json(["id": 77, "email": "person@fixture.invalid", "banned": false])
                }
                XCTAssertEqual(request.url?.path, isRegistration ? "/auth/signup" : "/auth/email-login")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let values = try fixtureRequestBody(request)
                XCTAssertEqual(values["email"] as? String, "person@fixture.invalid")
                XCTAssertEqual(values["code"] as? String, "123456")
                XCTAssertNil(values["cf-turnstile-response"])
                XCTAssertEqual(values["password"] as? String, isRegistration ? "signup-password-fixture" : nil)
                XCTAssertEqual(values["username"] as? String, isRegistration ? "chosen-name" : nil)
                return try .json(["token": "email-session-fixture", "id": 999])
            }
            let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
            let session: AuthSession
            if isRegistration {
                session = try await service.signUp(email: "person@fixture.invalid", username: "chosen-name", code: "123456", password: "signup-password-fixture")
            } else {
                session = try await service.emailLogin(email: "person@fixture.invalid", code: "123456")
            }
            XCTAssertEqual(session.profile.id, 77, "The token response must not substitute for auth/me")
            XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, [isRegistration ? "/auth/signup" : "/auth/email-login", "/auth/me"])
        }
    }

    func testFirstProviderSignInWaitsForUsernameBeforeLoadingTheAccount() async throws {
        for provider in ["apple", "google"] {
            let registrationToken = String(repeating: "ab", count: 32)
            TestURLProtocol.install { request in
                switch request.url?.path {
                case "/auth/\(provider)/login":
                    let values = try fixtureRequestBody(request)
                    XCTAssertEqual(values["identity_token"] as? String, "fixture-id-token")
                    XCTAssertEqual(values["challenge_id"] as? String, "fixture-challenge")
                    XCTAssertNil(values["username"])
                    return try .json(["registration_token": registrationToken], status: 202)
                case "/auth/federated/register":
                    let values = try fixtureRequestBody(request)
                    XCTAssertEqual(values["registration_token"] as? String, registrationToken)
                    XCTAssertEqual(values["username"] as? String, "chosen-name")
                    XCTAssertNil(values["identity_token"])
                    return try .json(["token": "fixture-session"])
                case "/auth/me":
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
                    return try .json(["id": 77, "email": "person@fixture.invalid", "username": "chosen-name"])
                default:
                    XCTFail("Unexpected path \(request.url?.path ?? "")")
                    throw URLError(.unsupportedURL)
                }
            }
            let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
            let result: FederatedAuthResult
            if provider == "apple" {
                result = try await service.appleSignIn(identityToken: "fixture-id-token", challengeID: "fixture-challenge")
            } else {
                result = try await service.googleSignIn(identityToken: "fixture-id-token", challengeID: "fixture-challenge")
            }
            guard case .registration(let registration) = result else { return XCTFail("Expected a registration proof") }
            XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, ["/auth/\(provider)/login"])
            let session = try await service.completeRegistration(registration, username: "chosen-name")
            XCTAssertEqual(session.profile.id, 77)
            XCTAssertEqual(session.profile.displayName, "chosen-name")
        }
    }

    func testQQRegistrationAcceptsAnAccountWithAUsernameAndNoEmail() async throws {
        let registrationToken = String(repeating: "ef", count: 32)
        TestURLProtocol.install { request in
            switch request.url?.path {
            case "/auth/qq/login":
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body["access_token"] as? String, "fixture-qq-token")
                XCTAssertEqual(body["supports_optional_email"] as? String, "true")
                return try .json(["registration_token": registrationToken, "allows_email_verification": true], status: 202)
            case "/auth/federated/register":
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body["registration_token"] as? String, registrationToken)
                XCTAssertEqual(body["username"] as? String, "qq-username")
                XCTAssertNil(body["email"])
                XCTAssertNil(body["code"])
                return try .json(["token": "fixture-session"])
            case "/auth/me":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
                return try .json(["id": 77, "username": "qq-username", "email": ""])
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        guard case .registration(let proof) = try await service.qqSignIn(accessToken: "fixture-qq-token") else {
            return XCTFail("QQ authorization must ask for a username before creating an account")
        }
        XCTAssertTrue(proof.allowsEmailVerification)
        XCTAssertFalse(proof.requiresEmailVerification)
        let session = try await service.completeRegistration(proof, username: "qq-username")
        XCTAssertEqual(session.profile.displayName, "qq-username")
        XCTAssertEqual(session.profile.email, "")
    }

    func testAccountDeletionCanSendQQConfirmationWithoutAnEmailCode() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-session")
            switch request.url?.path {
            case "/account/deletion/capability":
                return try .json(["appleRequired": false, "revocationAvailable": false, "emailRequired": false])
            case "/account":
                XCTAssertEqual(request.httpMethod, "DELETE")
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body["confirmation"] as? String, "DELETE")
                XCTAssertEqual(body["qqAccessToken"] as? String, "fixture-qq-deletion")
                XCTAssertEqual(body["code"] as? String, "")
                XCTAssertNil(body["appleProof"])
                return try .json(["ok": true])
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let service = MobilePlatformService(client: TestURLProtocol.client(), baseURL: origin, token: "fixture-session")
        let capability = try await service.deletionCapability()
        XCTAssertFalse(capability.requiresEmailCode)
        try await service.deleteAccount(code: "", qqAccessToken: "fixture-qq-deletion")
    }

    func testUsernameValidationFollowsTheRegistrationContract() {
        XCTAssertEqual(AuthInputPolicy.username("  真寻_23  "), "真寻_23")
        XCTAssertEqual(AuthInputPolicy.username(String(repeating: "a", count: 32))?.count, 32)
        for invalid in [" ", "a", "tora@example.invalid", "two words", "🧪", String(repeating: "a", count: 33)] {
            XCTAssertNil(AuthInputPolicy.username(invalid))
        }
    }

    func testGitHubCallbackStaysBoundToTheOriginalAuthorizationAndUsesTheRegistrationFlow() async throws {
        let state = String(repeating: "a", count: 64)
        let handoff = String(repeating: "f", count: 64)
        var authorize = URLComponents(string: "https://github.com/login/oauth/authorize")!
        authorize.queryItems = [
            URLQueryItem(name: "client_id", value: "Ov23liyHK0cQGPcKBqmO"),
            URLQueryItem(name: "redirect_uri", value: "https://api.cogniticteam.com/auth/github/callback"),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "user:email"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: String(repeating: "a", count: 43)),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        let address = try XCTUnwrap(authorize.string)
        TestURLProtocol.install { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            switch request.url?.path {
            case "/auth/github/start":
                return try .json(["authorization_url": address, "state": state, "handoff_token": handoff])
            case "/auth/github/login":
                let values = try fixtureRequestBody(request)
                XCTAssertEqual(values["code"] as? String, "fixture-code")
                XCTAssertEqual(values["state"] as? String, state)
                XCTAssertEqual(values["handoff_token"] as? String, handoff)
                return try .json(["registration_token": String(repeating: "e", count: 64)], status: 202)
            default:
                XCTFail("Unexpected GitHub login request")
                throw URLError(.unsupportedURL)
            }
        }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        let flow = try await service.beginGitHubSignIn()
        XCTAssertTrue(flow.isValid)
        for address in [
            "cognitic-tora://auth/github?state=another&code=fixture-code",
            "cognitic-tora://auth/wrong?state=\(state)&code=fixture-code",
            "cognitic-tora://auth/github?state=\(state)&code=a&code=b",
            "cognitic-tora://auth/github?state=\(state)&error=access_denied"
        ] {
            do {
                _ = try await service.completeGitHubSignIn(flow, callback: XCTUnwrap(URL(string: address)))
                XCTFail("Rejected callbacks must never contact the server")
            } catch {
                XCTAssertEqual(TestURLProtocol.requests.count, 1)
            }
        }
        let callback = try XCTUnwrap(URL(string: "cognitic-tora://auth/github?state=\(state)&code=fixture-code"))
        guard case .registration(let registration) = try await service.completeGitHubSignIn(flow, callback: callback) else {
            return XCTFail("A new GitHub identity must wait for a username")
        }
        XCTAssertEqual(registration.baseURL, origin)
        XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, ["/auth/github/start", "/auth/github/login"])
    }

    func testLoginTokenCannotBypassMeFailureOrStableIdentityValidation() async throws {
        let profiles: [[String: Any]] = [
            ["email": "person@fixture.invalid"], ["id": 0, "email": "person@fixture.invalid"],
            ["id": -1, "email": "person@fixture.invalid"], ["id": 42, "email": ""]
        ]
        for profile in profiles {
            TestURLProtocol.install { request in
                if request.url?.path == "/auth/login" { return try .json(["token": "unchecked-session-fixture", "id": 42]) }
                XCTAssertEqual(request.url?.path, "/auth/me")
                return try .json(profile)
            }
            let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
            do {
                _ = try await service.signIn(account: "person@fixture.invalid", password: "password-fixture")
                XCTFail("A token alone is not a verified identity")
            } catch { XCTAssertNotNil(error as? ChatError) }
            XCTAssertEqual(TestURLProtocol.requests.count, 2)
        }
        TestURLProtocol.install { request in
            if request.url?.path == "/auth/login" { return try .json(["token": "expired-session-fixture"]) }
            return try .json(["detail": "fixture unauthorized"], status: 401)
        }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        do {
            _ = try await service.signIn(account: "person@fixture.invalid", password: "password-fixture")
            XCTFail("A rejected me must reject the entire login")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        XCTAssertEqual(TestURLProtocol.requests.count, 2)
    }

    func testInvalidSessionTokensNeverReachMe() async throws {
        TestURLProtocol.install { _ in XCTFail("Invalid session token must be rejected locally"); return try .json([:]) }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        for token in ["", "has space", "line\nbreak", String(repeating: "x", count: 1025)] {
            do {
                _ = try await service.session(token: token)
                XCTFail("Invalid token must not be accepted")
            } catch { XCTAssertNotNil(error as? ChatError) }
        }
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    func testPasswordResetUsesVerifiedResetTokenWithoutCreatingAnAuthenticatedSession() async throws {
        TestURLProtocol.install { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.url?.query)
            let values = try fixtureRequestBody(request)
            XCTAssertEqual(values["email"] as? String, "person@fixture.invalid")
            switch request.url?.path {
            case "/auth/reset-verify":
                XCTAssertEqual(values["code"] as? String, "123456")
                XCTAssertNil(values["password"])
                return try .json(["resetToken": "reset-token-fixture"])
            case "/auth/reset-password":
                XCTAssertEqual(values["resetToken"] as? String, "reset-token-fixture")
                XCTAssertEqual(values["password"] as? String, "new-password-fixture")
                return try .json(["ok": true])
            default: XCTFail("Reset must not call auth/me or log in"); throw URLError(.unsupportedURL)
            }
        }
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        try await service.resetPassword(email: "person@fixture.invalid", code: "123456", password: "new-password-fixture")
        XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, ["/auth/reset-verify", "/auth/reset-password"])
    }

    func testFreeTrialVerificationIsStillAuthenticatedAndRequiresVerifiedSuccess() async throws {
        let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
        for verified in [false, true] {
            TestURLProtocol.install { request in
                XCTAssertEqual(request.url?.path, "/auth/human-verification")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer trial-session-fixture")
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(try fixtureRequestBody(request)["cf-turnstile-response"] as? String, "trial-proof-fixture")
                return try .json(["ok": true, "verified": verified])
            }
            if verified {
                try await service.verifyTrial(token: "trial-session-fixture", verification: "trial-proof-fixture")
            } else {
                do {
                    try await service.verifyTrial(token: "trial-session-fixture", verification: "trial-proof-fixture")
                    XCTFail("An unverified trial must not pretend success")
                } catch { XCTAssertNotNil(error as? ChatError) }
            }
            XCTAssertEqual(TestURLProtocol.requests.count, 1)
        }
    }

    private func custom() -> ChatModel {
        ChatModel(id: "custom-fixture", name: "Fixture", model: "fixture-model", source: .custom,
                  baseURL: "https://custom.fixture.invalid/v1", efforts: [], allowed: true)
    }
}
