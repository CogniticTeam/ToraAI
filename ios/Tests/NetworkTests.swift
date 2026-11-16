import Foundation
import XCTest
@testable import ToraChatCore

final class NetworkTests: XCTestCase {
    private let origin = URL(string: "https://api.fixture.invalid")!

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

    func testDoubaoOfficialStreamUsesAuthenticatedGatewayAndThinkingSetting() async throws {
        let model = ChatModel(id: "official-" + OfficialChatPolicy.doubaoID, name: "Doubao Seed 2.1 Lite", model: OfficialChatPolicy.doubaoID,
                              source: .official, baseURL: nil, efforts: ["low", "medium", "high"], allowed: true)
        XCTAssertTrue(model.supportsThinkingToggle)
        XCTAssertFalse(model.supportsDeepSeekFeatures)
        let service = ChatService(client: TestURLProtocol.client())
        for thinking in [true, false] {
            TestURLProtocol.install { request in
                XCTAssertEqual(request.url?.absoluteString, "https://api.fixture.invalid/tochat/v1/chat/completions")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tora-session-only")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-tochat-mode"), "chat")
                XCTAssertEqual(request.value(forHTTPHeaderField: "x-tochat-message-id"), "reply-version-fixture")
                let body = try fixtureRequestBody(request)
                XCTAssertEqual(body["model"] as? String, OfficialChatPolicy.doubaoID)
                XCTAssertEqual((body["thinking"] as? [String: String])?["type"], thinking ? "enabled" : "disabled")
                XCTAssertEqual(body["reasoning_effort"] as? String, thinking ? "medium" : nil)
                XCTAssertNil(body["safety_check"]); XCTAssertNil(body["tools"])
                return .stream([try fixtureDelta(reasoning: "豆包思考摘要"), try fixtureDelta(text: "豆包回答", finish: "stop"), "[DONE]"])
            }
            var events: [ChatEvent] = []
            for try await event in service.stream(model: model, credential: "tora-session-only", messages: [WireMessage(role: .user, content: "测试")],
                effort: thinking ? "medium" : nil, messageID: "reply-version-fixture", officialBaseURL: origin, thinking: thinking) { events.append(event) }
            XCTAssertEqual(events, [.reasoning("豆包思考摘要"), .text("豆包回答"), .finished("stop")])
        }
        TestURLProtocol.install { _ in try .json(["detail": "登录过期"], status: 401) }
        do {
            for try await _ in service.stream(model: model, credential: "expired-tora-token", messages: [], effort: nil, officialBaseURL: origin) {}
            XCTFail("Gateway authentication failure must propagate")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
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
                return try .json(["token": "email-session-fixture", "id": 999])
            }
            let service = AuthService(baseURL: origin, client: TestURLProtocol.client())
            let session: AuthSession
            if isRegistration {
                session = try await service.signUp(email: "person@fixture.invalid", code: "123456", password: "signup-password-fixture")
            } else {
                session = try await service.emailLogin(email: "person@fixture.invalid", code: "123456")
            }
            XCTAssertEqual(session.profile.id, 77, "The token response must not substitute for auth/me")
            XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, [isRegistration ? "/auth/signup" : "/auth/email-login", "/auth/me"])
        }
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
