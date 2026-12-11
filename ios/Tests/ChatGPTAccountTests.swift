import Foundation
import XCTest
@testable import CoveyChatCore

final class ChatGPTAccountTests: XCTestCase {
    private let owner = "tora-owner-42"

    override func tearDown() {
        ChatGPTFixtureProtocol.install { _ in throw URLError(.unsupportedURL) }
        super.tearDown()
    }

    func testDeviceLoginUsesDesktopProtocolAndKeepsSecretsOutOfMetadataAndURLs() async throws {
        let storage = ChatGPTMemoryCredentials()
        ChatGPTFixtureProtocol.install { request in
            switch request.url?.path {
            case "/api/accounts/deviceauth/usercode":
                XCTAssertEqual(try chatGPTJSONBody(request), ["client_id": ChatGPTProtocol.clientID])
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            case "/api/accounts/deviceauth/token":
                XCTAssertEqual(try chatGPTJSONBody(request), ["device_auth_id": "private-device-id", "user_code": "ABCD-EFGH"])
            case "/oauth/token":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/x-www-form-urlencoded")
                let form = try chatGPTForm(request)
                XCTAssertEqual(form["grant_type"], "authorization_code")
                XCTAssertEqual(form["code"], "private+code&=/测试")
                XCTAssertEqual(form["code_verifier"], "private+verifier&=/")
                XCTAssertEqual(form["client_id"], "app_EMoamEEZ73f0CkXaXp7hrann")
                XCTAssertEqual(form["redirect_uri"], "https://auth.openai.com/deviceauth/callback")
            default: break
            }
            return try chatGPTDefault(request)
        }
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        let flow = try await service.startLogin(owner: owner)
        XCTAssertEqual(flow.verificationURL.absoluteString, "https://auth.openai.com/codex/device")
        XCTAssertNil(flow.verificationURL.query)
        XCTAssertFalse(String(reflecting: flow).contains("private-device"))
        let login = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(login, .connected)
        _ = try await service.catalog(owner: owner)
        try await service.selectModels(["fixture-codex"], owner: owner)
        let status = try await service.status(owner: owner)
        XCTAssertTrue(status.connected)
        XCTAssertEqual(status.email, "p***@example.com")
        XCTAssertEqual(status.selectedModelIDs, ["fixture-codex"])
        let metadata = String(reflecting: status)
        for secret in ["synthetic-access", "synthetic-refresh", "private-device-id", "private+code"] { XCTAssertFalse(metadata.contains(secret)) }
        for request in ChatGPTFixtureProtocol.requests {
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertNil(request.url?.user)
            XCTAssertNil(request.url?.fragment)
            XCTAssertFalse(request.url!.absoluteString.contains("private"))
            XCTAssertFalse(request.url!.absoluteString.contains("synthetic"))
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(owner))
        }
        XCTAssertEqual(storage.entries.count, 1)
        let restored = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        let restoredStatus = try await restored.status(owner: owner)
        XCTAssertTrue(restoredStatus.connected)
        XCTAssertEqual(restoredStatus.selectedModelIDs, ["fixture-codex"])
        let otherStatus = try await restored.status(owner: "tora-owner-other")
        XCTAssertFalse(otherStatus.connected)
    }

    func testMissingOwnerFailsBeforeTransport() async throws {
        ChatGPTFixtureProtocol.install { _ in XCTFail("Invalid owner must not reach HTTP"); return try .json([:]) }
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        for value in ["", " owner", "owner\n", String(repeating: "x", count: 513)] {
            await expect(.invalidOwner) { try await service.startLogin(owner: value) }
        }
        XCTAssertTrue(ChatGPTFixtureProtocol.requests.isEmpty)
    }

    func testPollingThrottlesAndHonors429Backoff() async throws {
        let clock = ChatGPTTestClock()
        let count = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/api/accounts/deviceauth/token" {
                switch count.next() {
                case 1: return try .json([:], status: 403)
                case 2: return try .json([:], status: 429, headers: ["Retry-After": "20"])
                default: break
                }
            }
            return try chatGPTDefault(request)
        }
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials(), now: { clock.now })
        let flow = try await service.startLogin(owner: owner)
        let first = try await service.pollLogin(flow, owner: owner)
        let throttled = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(first, .pending(interval: 1))
        XCTAssertEqual(throttled, first)
        XCTAssertEqual(count.value, 1)
        clock.advance(1)
        let backedOff = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(backedOff, .pending(interval: 20))
        _ = try await service.pollLogin(flow, owner: owner)
        clock.advance(19)
        _ = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(count.value, 2)
        clock.advance(1)
        let connected = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(connected, .connected)
        XCTAssertEqual(count.value, 3)
    }

    func testConcurrentPollsShareOneExchangeAndIgnoreForgedFlowMetadata() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        let flow = try await service.startLogin(owner: owner)
        let countBefore = ChatGPTFixtureProtocol.requests.count
        await expect(.expired) { try await service.pollLogin(flow, owner: "tora-owner-other") }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, countBefore)
        let forged = ChatGPTDeviceFlow(id: flow.id, userCode: "WRONG", verificationURL: URL(string: "https://evil.invalid")!,
                                       expiresAt: .distantFuture, interval: 0)
        let gate = ChatGPTTestGate()
        let started = expectation(description: "single device poll")
        let polls = ChatGPTCounter()
        let exchanges = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/api/accounts/deviceauth/token" {
                polls.next()
                XCTAssertEqual(try chatGPTJSONBody(request)["user_code"], "ABCD-EFGH")
                started.fulfill()
                await gate.wait()
            }
            if request.url?.path == "/oauth/token" { exchanges.next() }
            return try chatGPTDefault(request)
        }
        let a = Task { try await service.pollLogin(forged, owner: self.owner) }
        let b = Task { try await service.pollLogin(flow, owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        await gate.release()
        let first = try await a.value
        let second = try await b.value
        XCTAssertEqual(first, .connected)
        XCTAssertEqual(second, .connected)
        XCTAssertEqual(polls.value, 1)
        XCTAssertEqual(exchanges.value, 1)
    }

    func testDeviceDenialExpiryAndDeadlineNeverAuthorize() async throws {
        for (status, body, expected) in [
            (403, ["error": "access_denied"], ChatGPTAccountError.permissionDenied),
            (404, ["error": "expired_token"], .expired),
            (410, [String: String](), .expired)
        ] {
            ChatGPTFixtureProtocol.install { request in
                if request.url?.path == "/api/accounts/deviceauth/token" { return try .json(body, status: status) }
                return try chatGPTDefault(request)
            }
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
            let flow = try await service.startLogin(owner: owner)
            await expect(expected) { try await service.pollLogin(flow, owner: self.owner) }
            await expect(.expired) { try await service.pollLogin(flow, owner: self.owner) }
            XCTAssertEqual(ChatGPTFixtureProtocol.requests.filter { $0.url?.path == "/oauth/token" }.count, 0)
        }
        let clock = ChatGPTTestClock()
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials(), now: { clock.now })
        let flow = try await service.startLogin(owner: owner)
        clock.advance(901)
        await expect(.expired) { try await service.pollLogin(flow, owner: self.owner) }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
    }

    func testLoginSequenceRejectsLateStartAndWrongFlowCannotCancelNewLogin() async throws {
        let gate = ChatGPTTestGate()
        let started = expectation(description: "first start")
        let count = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/api/accounts/deviceauth/usercode", count.next() == 1 {
                started.fulfill()
                await gate.wait()
            }
            return try chatGPTDefault(request)
        }
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        let first = Task { try await service.startLogin(owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        let current = try await service.startLogin(owner: owner)
        await gate.release()
        await expect(.expired) { try await first.value }
        await service.cancelLogin(owner: owner, flowID: "wrong-flow")
        let result = try await service.pollLogin(current, owner: owner)
        XCTAssertEqual(result, .connected)
    }

    func testCancelDuringTokenExchangeCannotResurrectAccount() async throws {
        installDefault()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        let flow = try await service.startLogin(owner: owner)
        let gate = ChatGPTTestGate()
        let started = expectation(description: "token exchange")
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" { started.fulfill(); await gate.wait() }
            return try chatGPTDefault(request)
        }
        let poll = Task { try await service.pollLogin(flow, owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        await service.cancelLogin(owner: owner, flowID: flow.id)
        await gate.release()
        await expectFailure { try await poll.value }
        let status = try await service.status(owner: owner)
        XCTAssertFalse(status.connected)
        XCTAssertTrue(storage.entries.isEmpty)
        await expect(.expired) { try await service.pollLogin(flow, owner: self.owner) }
    }

    func testExpiredLateDeviceResponseDoesNotExchangeCode() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials(), now: { clock.now })
        let flow = try await service.startLogin(owner: owner)
        let started = expectation(description: "device poll")
        let gate = ChatGPTTestGate()
        ChatGPTFixtureProtocol.install { request in
            started.fulfill()
            await gate.wait()
            return try chatGPTDefault(request)
        }
        let poll = Task { try await service.pollLogin(flow, owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        clock.advance(901)
        await gate.release()
        await expect(.expired) { try await poll.value }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
    }

    func testSuspendAndCoveyOwnerSwitchKeepCachesIsolatedAndInvalidatePendingLogin() async throws {
        installDefault()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        try await connect(service)
        let flow = try await service.startLogin(owner: owner)
        let started = expectation(description: "old owner exchange")
        let gate = ChatGPTTestGate()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" { started.fulfill(); await gate.wait() }
            return try chatGPTDefault(request)
        }
        let old = Task { try await service.pollLogin(flow, owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        await service.suspend(owner: owner)
        await gate.release()
        await expectFailure { try await old.value }
        installDefault()
        try await connect(service, owner: "tora-owner-99")
        let first = try await service.status(owner: owner)
        let second = try await service.status(owner: "tora-owner-99")
        XCTAssertTrue(first.connected)
        XCTAssertEqual(first.selectedModelIDs, ["fixture-codex"])
        XCTAssertTrue(second.connected)
        XCTAssertEqual(storage.entries.count, 2)
        try await service.disconnect(owner: "tora-owner-99")
        let preserved = try await service.status(owner: owner)
        XCTAssertTrue(preserved.connected)
        XCTAssertEqual(storage.entries.count, 1)
    }

    func testDifferentChatGPTSubjectInSameWorkspaceClearsOldModelsAndSelection() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let flow = try await service.startLogin(owner: owner)
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" { return try .json(chatGPTTokens(subject: "other-subject")) }
            return try chatGPTDefault(request)
        }
        _ = try await service.pollLogin(flow, owner: owner)
        let status = try await service.status(owner: owner)
        XCTAssertTrue(status.connected)
        XCTAssertTrue(status.models.isEmpty)
        XCTAssertTrue(status.selectedModelIDs.isEmpty)
        await expect(.invalidSelection) { try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil) }
    }

    func testCatalogParsesMaximumContextEffortsVisibilityAndCompatibilityFallbacks() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        ChatGPTFixtureProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://chatgpt.com/backend-api/codex/models?client_version=0.159.0")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "chatgpt-account-id"), "workspace-fixture")
            XCTAssertEqual(request.value(forHTTPHeaderField: "originator"), "codex_cli_rs")
            XCTAssertEqual(request.value(forHTTPHeaderField: "version"), "0.159.0")
            return try .json(["models": [
                ["slug": "maximum", "display_name": "Maximum", "context_window": 272000, "max_context_window": 1050000, "max_output_tokens": 128000,
                 "input_modalities": ["text", "image"], "supported_reasoning_levels": ["none", "minimal", "low", "medium", "high", "xhigh", "max", "minimal", "turbo"]],
                ["slug": "smaller", "context_window": "200000", "max_context_window": 10000001, "supported_reasoning_levels": [["effort": "minimal"], ["effort": "max"]]],
                ["slug": "undeclared", "supported_reasoning_levels": ["turbo"], "default_reasoning_level": "high"],
                ["slug": "hidden", "visibility": "hide"], ["slug": "maximum"], ["slug": ""], "string-model"
            ] as [Any]])
        }
        let models = try await service.catalog(owner: owner)
        XCTAssertEqual(models.map(\.id), ["maximum", "smaller", "undeclared", "string-model"])
        XCTAssertEqual(models[0].context, 1050000)
        XCTAssertEqual(models[0].maxOutput, 128000)
        XCTAssertEqual(models[0].efforts, ["none", "minimal", "low", "medium", "high", "xhigh", "max"])
        XCTAssertTrue(models[0].effortsDeclared)
        XCTAssertTrue(models[0].vision)
        XCTAssertEqual(models[1].context, 200000)
        XCTAssertEqual(models[1].efforts, ["minimal", "max"])
        XCTAssertEqual(models[2].context, 128000)
        XCTAssertEqual(models[2].maxOutput, 16384)
        XCTAssertFalse(models[2].effortsDeclared)
        XCTAssertEqual(models[2].efforts, ["low", "medium", "high"])
        try await service.selectModels(["maximum", "maximum", "smaller"], owner: owner)
        let status = try await service.status(owner: owner)
        XCTAssertEqual(status.selectedModelIDs, ["maximum", "smaller"])
    }

    func testCatalogAlternativeShapesAndNoModelFallback() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        await expect(.invalidSelection) { try await service.selectModels(["not-in-account"], owner: self.owner) }
        for body: Any in [["data": ["dict-model": ["max_context_window": 1000000]]], ["items": [["id": "dict-model"]]], [["id": "dict-model"]]] {
            ChatGPTFixtureProtocol.install { _ in try .json(body) }
            let models = try await service.catalog(owner: owner)
            XCTAssertEqual(models.map(\.id), ["dict-model"])
        }
        let status = try await service.status(owner: owner)
        XCTAssertEqual(status.selectedModelIDs, ["fixture-codex"], "A removed selection must remain explicit, not select another model")
        await expect(.invalidSelection) { try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil) }
        ChatGPTFixtureProtocol.install { _ in try .json(["models": []]) }
        await expect(.noModels) { try await service.catalog(owner: self.owner) }
        let preserved = try await service.status(owner: owner)
        XCTAssertEqual(preserved.models.map(\.id), ["dict-model"])
    }

    func testLateCatalogAfterSuspendOrDisconnectCannotOverwriteSafeCache() async throws {
        for disconnect in [false, true] {
            installDefault()
            let storage = ChatGPTMemoryCredentials()
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
            try await connect(service)
            let gate = ChatGPTTestGate()
            let started = expectation(description: "catalog request")
            ChatGPTFixtureProtocol.install { _ in
                started.fulfill()
                await gate.wait()
                return try .json(["models": [["slug": "late-model", "max_context_window": 1000000]]])
            }
            let late = Task { try await service.catalog(owner: self.owner) }
            await fulfillment(of: [started], timeout: 3)
            if disconnect { try await service.disconnect(owner: owner) }
            else { await service.suspend(owner: owner) }
            await gate.release()
            await expectFailure { try await late.value }
            let status = try await service.status(owner: owner)
            XCTAssertEqual(status.connected, !disconnect)
            XCTAssertEqual(status.models.map(\.id), disconnect ? [] : ["fixture-codex"])
            let restored = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
            let cached = try await restored.status(owner: owner)
            XCTAssertEqual(cached.models, status.models)
        }
    }

    func testConcurrentRefreshIsSingleFlightAndAtomicallyRotatesPersistedTokens() async throws {
        installDefault()
        let storage = ChatGPTMemoryCredentials()
        let clock = ChatGPTTestClock()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        let gate = ChatGPTTestGate()
        let started = expectation(description: "shared refresh")
        let refreshes = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                XCTAssertEqual(try chatGPTForm(request)["refresh_token"], "synthetic-refresh")
                refreshes.next()
                started.fulfill()
                await gate.wait()
                return try .json(chatGPTTokens(access: "rotated-access", refresh: "rotated-refresh"))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer rotated-access")
            return try chatGPTDefault(request)
        }
        let a = Task { try await self.collect(service) }
        let b = Task { try await self.collect(service) }
        let c = Task { try await service.catalog(owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        await gate.release()
        let firstEvents = try await a.value
        let secondEvents = try await b.value
        XCTAssertEqual(firstEvents, [.text("fixture reply"), .finished("stop")])
        XCTAssertEqual(secondEvents, [.text("fixture reply"), .finished("stop")])
        _ = try await c.value
        XCTAssertEqual(refreshes.value, 1)
        let saved = try XCTUnwrap(storage.entries.values.first)
        XCTAssertTrue(saved.contains("rotated-access"))
        XCTAssertTrue(saved.contains("rotated-refresh"))
        XCTAssertFalse(saved.contains("synthetic-refresh"))
        let refreshWrites = storage.writes.compactMap(\.value).filter { $0.contains("rotated-refresh") && !$0.contains("synthetic-refresh") }
        XCTAssertFalse(refreshWrites.isEmpty)
        let restored = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        clock.advance(3541)
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                XCTAssertEqual(try chatGPTForm(request)["refresh_token"], "rotated-refresh")
                return try .json(chatGPTTokens(access: "second-access", refresh: "second-refresh"))
            }
            return try chatGPTDefault(request)
        }
        _ = try await restored.catalog(owner: owner)
    }

    func testCancellingOneRefreshWaiterDoesNotKillRotationOrAnotherCaller() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        let gate = ChatGPTTestGate()
        let started = expectation(description: "refresh running")
        let refreshes = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                refreshes.next()
                started.fulfill()
                await gate.wait()
                return try .json(chatGPTTokens(access: "shared-access", refresh: "shared-refresh"))
            }
            return try chatGPTDefault(request)
        }
        let cancelled = Task { try await self.collect(service) }
        await fulfillment(of: [started], timeout: 3)
        let other = Task { try await service.catalog(owner: self.owner) }
        cancelled.cancel()
        _ = await cancelled.result
        await gate.release()
        let models = try await other.value
        XCTAssertEqual(models.map(\.id), ["fixture-codex"])
        XCTAssertEqual(refreshes.value, 1)
        XCTAssertTrue(storage.entries.values.first?.contains("shared-refresh") == true)
    }

    func testTemporaryRefreshFailureKeepsLoginAndInvalidGrantRequiresReauthentication() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        ChatGPTFixtureProtocol.install { _ in throw URLError(.notConnectedToInternet, userInfo: [NSLocalizedDescriptionKey: "synthetic-refresh private-oauth-value"]) }
        await expect(.network) { try await service.catalog(owner: self.owner) }
        let temporary = try await service.status(owner: owner)
        XCTAssertTrue(temporary.connected)
        XCTAssertFalse(temporary.needsReauth)
        ChatGPTFixtureProtocol.install { _ in try .json(["error": "invalid_grant", "message": "synthetic-refresh"], status: 400) }
        await expect(.requiresReauthentication) { try await service.catalog(owner: self.owner) }
        let permanent = try await service.status(owner: owner)
        XCTAssertFalse(permanent.connected)
        XCTAssertTrue(permanent.needsReauth)
        let restored = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        let restoredStatus = try await restored.status(owner: owner)
        XCTAssertTrue(restoredStatus.needsReauth)
        await expect(.requiresReauthentication) { try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil) }
    }

    func testLateRefreshCannotResurrectDisconnectedOrSuspendedAccount() async throws {
        for disconnect in [false, true] {
            installDefault()
            let clock = ChatGPTTestClock()
            let storage = ChatGPTMemoryCredentials()
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
            try await connect(service)
            clock.advance(3541)
            let gate = ChatGPTTestGate()
            let started = expectation(description: "late refresh")
            ChatGPTFixtureProtocol.install { _ in
                started.fulfill()
                await gate.wait()
                return try .json(chatGPTTokens(access: "late-access", refresh: "late-refresh"))
            }
            let late = Task { try await service.catalog(owner: self.owner) }
            await fulfillment(of: [started], timeout: 3)
            if disconnect { try await service.disconnect(owner: owner) }
            else { await service.suspend(owner: owner) }
            await gate.release()
            await expectFailure { try await late.value }
            let status = try await service.status(owner: owner)
            XCTAssertEqual(status.connected, !disconnect)
            XCTAssertFalse(storage.entries.values.contains { $0.contains("late-refresh") })
        }
    }

    func testNewChatGPTLoginInvalidatesAnOlderRefreshBeforeItCanWriteBack() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        let gate = ChatGPTTestGate()
        let started = expectation(description: "old connection refresh")
        ChatGPTFixtureProtocol.install { _ in
            started.fulfill()
            await gate.wait()
            return try .json(chatGPTTokens(access: "late-old-access", refresh: "late-old-refresh"))
        }
        let old = Task { try await service.catalog(owner: self.owner) }
        await fulfillment(of: [started], timeout: 3)
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                return try .json(chatGPTTokens(access: "other-access", refresh: "other-refresh", subject: "other-subject", account: "other-workspace"))
            }
            return try chatGPTDefault(request)
        }
        let flow = try await service.startLogin(owner: owner)
        let result = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(result, .connected)
        await gate.release()
        await expectFailure { try await old.value }
        let status = try await service.status(owner: owner)
        XCTAssertTrue(status.connected)
        XCTAssertTrue(status.models.isEmpty)
        XCTAssertTrue(status.selectedModelIDs.isEmpty)
        let saved = try XCTUnwrap(storage.entries.values.first)
        XCTAssertTrue(saved.contains("other-refresh"))
        XCTAssertFalse(saved.contains("late-old-refresh"))
        ChatGPTFixtureProtocol.install { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer other-access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "chatgpt-account-id"), "other-workspace")
            return try chatGPTDefault(request)
        }
        _ = try await service.catalog(owner: owner)
    }

    func testRefreshIdentityMismatchRequiresReauthenticationAndDoesNotCrossAccounts() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        ChatGPTFixtureProtocol.install { _ in try .json(chatGPTTokens(subject: "different-subject")) }
        await expect(.requiresReauthentication) { try await service.catalog(owner: self.owner) }
        let status = try await service.status(owner: owner)
        XCTAssertTrue(status.needsReauth)
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
    }

    func testResponsesRequestUsesDedicatedHeadersAndOnlyTextInputs() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        ChatGPTFixtureProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://chatgpt.com/backend-api/codex/responses")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-access")
            XCTAssertEqual(request.value(forHTTPHeaderField: "chatgpt-account-id"), "workspace-fixture")
            XCTAssertEqual(request.value(forHTTPHeaderField: "originator"), "codex_cli_rs")
            XCTAssertEqual(request.value(forHTTPHeaderField: "version"), "0.159.0")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, "fixture-codex")
            XCTAssertEqual(body["instructions"] as? String, CoveyPrompt.render())
            XCTAssertEqual(body["store"] as? Bool, false)
            XCTAssertEqual(body["stream"] as? Bool, true)
            XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], "minimal")
            let input = try XCTUnwrap(body["input"] as? [[String: Any]])
            XCTAssertEqual(input.map { $0["role"] as? String }, ["user", "assistant"])
            XCTAssertEqual((input[0]["content"] as? [[String: String]])?.first, ["type": "input_text", "text": "你好🙂"])
            XCTAssertEqual((input[1]["content"] as? [[String: String]])?.first, ["type": "output_text", "text": "previous"])
            for key in ["tools", "tool_choice", "parallel_tool_calls", "max_tokens", "temperature", "reasoning_effort"] { XCTAssertNil(body[key]) }
            return try chatGPTDefault(request)
        }
        let events = try await collect(service, messages: [.init(role: .user, content: "你好🙂"), .init(role: .assistant, content: "previous")], effort: "minimal")
        XCTAssertEqual(events, [.text("fixture reply"), .finished("stop")])
        let count = ChatGPTFixtureProtocol.requests.count
        await expect(.invalidSelection) { try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: "turbo") }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, count)
    }

    func testVisionCatalogEnablesRealResponsesImagesAndRejectsUnsupportedMediaBeforeHTTP() async throws {
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/backend-api/codex/models" {
                return try .json(["models": [["slug": "fixture-codex", "input_modalities": ["text", "image"]]]])
            }
            return try chatGPTDefault(request)
        }
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let image = WireAttachment(kind: .image, mimeType: "image/jpeg", name: "photo.jpg", data: Data([1, 2, 3]))
        ChatGPTFixtureProtocol.install { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
            let input = try XCTUnwrap(body["input"] as? [[String: Any]])
            let content = try XCTUnwrap(input.first?["content"] as? [[String: String]])
            XCTAssertEqual(content, [["type": "input_image", "image_url": "data:image/jpeg;base64,AQID"]])
            return try chatGPTDefault(request)
        }
        let events = try await collect(service, messages: [.init(role: .user, content: "", attachments: [image])])
        XCTAssertEqual(events, [.text("fixture reply"), .finished("stop")])
        let count = ChatGPTFixtureProtocol.requests.count
        let video = WireAttachment(kind: .video, mimeType: "video/mp4", name: "clip.mp4", data: Data([4]))
        await expect(.invalidSelection) {
            try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [.init(role: .user, content: "", attachments: [video])], effort: nil)
        }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, count)
        installDefault()
        _ = try await service.catalog(owner: owner)
        let catalogCount = ChatGPTFixtureProtocol.requests.count
        await expect(.invalidSelection) {
            try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [.init(role: .user, content: "", attachments: [image])], effort: nil)
        }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, catalogCount)
    }

    func testResponsesUnicodeStreamsBeforeEOFForAllDesktopContentTypes() async throws {
        for mime in ["text/event-stream", "text/plain", "application/json", ""] {
            installDefault()
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
            try await connect(service)
            let gate = ChatGPTTestGate()
            let textArrived = expectation(description: "delta before EOF \(mime)")
            let first = try chatGPTRawSSE([["type": "response.output_text.delta", "delta": "你好🙂e\u{301}"]], leading: ": connected\r\n\r\n")
            let last = try chatGPTRawSSE([chatGPTCompleted()])
            let chunks = [Data([0xEF]), Data([0xBB]), Data([0xBF])] + first.map { Data([$0]) } + [last]
            ChatGPTFixtureProtocol.install { _ in
                ChatGPTHTTPFixture(headers: (mime.isEmpty ? [:] : ["Content-Type": mime]).merging(["X-Content-Type-Options": "nosniff"]) { _, value in value }, chunks: chunks,
                                   pauseBeforeChunk: chunks.count - 1, gate: gate)
            }
            let task = Task { () throws -> [ChatEvent] in
                var events: [ChatEvent] = []
                let stream = try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil)
                for try await event in stream {
                    events.append(event)
                    if case .text = event { textArrived.fulfill() }
                }
                return events
            }
            await fulfillment(of: [textArrived], timeout: 3)
            await gate.release()
            let events = try await task.value
            XCTAssertEqual(events, [.text("你好🙂e\u{301}"), .finished("stop")])
        }
    }

    func testUnlabelledSSEWithoutNosniffStreamsAfterPlatformPrefixSniffing() async throws {
        // CFNetwork may sniff a short text/plain/untyped prefix before handing it to
        // URLSession (also with DataDelegate). No private API or TLS bypass is used.
        // A real SSE comment exercises incremental delivery once that sniff completes.
        for mime in ["text/plain", ""] {
            installDefault()
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
            try await connect(service)
            let gate = ChatGPTTestGate()
            let arrived = expectation(description: "unlabelled delta before EOF")
            let prefix = ": " + String(repeating: " ", count: 2048) + "\r\n\r\n"
            let first = try chatGPTRawSSE([["type": "response.output_text.delta", "delta": "增量🙂"]], leading: prefix)
            let last = try chatGPTRawSSE([chatGPTCompleted()])
            ChatGPTFixtureProtocol.install { _ in
                ChatGPTHTTPFixture(headers: mime.isEmpty ? [:] : ["Content-Type": mime], chunks: [first, last], pauseBeforeChunk: 1, gate: gate)
            }
            let task = Task { () throws -> [ChatEvent] in
                var events: [ChatEvent] = []
                let stream = try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil)
                for try await event in stream {
                    events.append(event)
                    if case .text = event { arrived.fulfill() }
                }
                return events
            }
            await fulfillment(of: [arrived], timeout: 3)
            await gate.release()
            let events = try await task.value
            XCTAssertEqual(events, [.text("增量🙂"), .finished("stop")])
        }
    }

    func testSnapshotsReasoningRefusalAndUsageDoNotDuplicateDeltas() throws {
        let output: [[String: Any]] = [
            ["type": "message", "id": "message-1", "content": [["type": "output_text", "text": "你好🙂"]]],
            ["type": "reasoning", "id": "reasoning-1", "summary": [["type": "summary_text", "text": "摘要"]], "encrypted_content": "opaque-private"]
        ]
        let completed: [String: Any] = ["type": "response.completed", "response": ["status": "completed", "output": output,
            "usage": ["input_tokens": 10, "output_tokens": 5, "input_tokens_details": ["cached_tokens": 4], "output_tokens_details": ["reasoning_tokens": 2]]]]
        var parser = ChatGPTResponsesParser()
        let bytes = try chatGPTRawSSE([["type": "response.output_text.delta", "delta": "你好🙂"],
                                       ["type": "response.reasoning_summary_text.delta", "delta": "摘要"], completed])
        var events: [ChatEvent] = []
        for byte in bytes { events += try parser.feed(Data([byte])) }
        events += try parser.finish()
        XCTAssertEqual(events, [.text("你好🙂"), .reasoning("摘要"), .usage(ChatTokenUsage(inputTokens: 10, outputTokens: 5)), .finished("stop")])
        XCTAssertEqual(parser.usage?.inputTokens, 10)
        XCTAssertEqual(parser.usage?.outputTokens, 5)
        XCTAssertEqual(parser.usage?.totalTokens, 15)
        XCTAssertEqual(parser.usage?.cachedTokens, 4)
        XCTAssertEqual(parser.usage?.reasoningTokens, 2)
        XCTAssertFalse(String(reflecting: events).contains("opaque-private"))
        var fallback = ChatGPTResponsesParser()
        let snapshotEvents = try fallback.feed(chatGPTRawSSE([completed]))
        XCTAssertEqual(snapshotEvents, [.text("你好🙂"), .reasoning("摘要"), .usage(ChatTokenUsage(inputTokens: 10, outputTokens: 5)), .finished("stop")])
        var refusal = ChatGPTResponsesParser()
        XCTAssertEqual(try refusal.feed(chatGPTRawSSE([["type": "response.refusal.delta", "delta": "不能协助"], chatGPTCompleted()])), [.text("不能协助"), .finished("stop")])
    }

    func testCompletedJSONAndUnterminatedFinalSSELineAreAcceptedOnlyOnCodexPath() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let completed = chatGPTCompleted(text: "直接返回")
        for fixture in [try ChatGPTHTTPFixture.json(completed["response"]!),
                        ChatGPTHTTPFixture(headers: ["Content-Type": "text/event-stream"], chunks: [try chatGPTRawSSE([completed], terminated: false)])] {
            ChatGPTFixtureProtocol.install { _ in fixture }
            let events = try await collect(service)
            XCTAssertEqual(events, [.text("直接返回"), .finished("stop")])
        }
        for mime in ["text/plain", "application/json", ""] {
            ChatGPTFixtureProtocol.install { _ in ChatGPTHTTPFixture(headers: mime.isEmpty ? [:] : ["Content-Type": mime], chunks: [try chatGPTRawSSE([completed])]) }
            do {
                for try await _ in ChatGPTFixtureProtocol.client().events(at: URL(string: "https://custom.invalid/v1/chat/completions")!, token: nil, body: Data("{}".utf8)) {}
                XCTFail("Ordinary Chat Completions must retain strict event-stream Content-Type checks")
            } catch { XCTAssertNotNil(error as? ChatError) }
        }
    }

    func testMissingCompletedMalformedAndTruncatedUnicodeFailWithoutInventedCompletion() throws {
        let delta = try chatGPTRawSSE([["type": "response.output_text.delta", "delta": "部分内容"]])
        var truncated = delta
        truncated.append(Data("data: {\"type\":\"response.output_text.delta\",\"delta\":\"".utf8))
        truncated.append(contentsOf: [0xF0, 0x9F])
        let badJSON = Data([0x7B, 0x22, 0x78, 0x22, 0x3A, 0x22, 0xE4, 0xBD])
        for (bytes, expected) in [(delta, ChatGPTAccountError.interrupted),
                                  (delta + Data("data: [DONE]\n\n".utf8), .interrupted),
                                  (truncated, .invalidResponse), (badJSON, .invalidResponse),
                                  (Data("data: not-json\n\n".utf8), .invalidResponse)] {
            var parser = ChatGPTResponsesParser()
            do { _ = try parser.feed(bytes); _ = try parser.finish(); XCTFail("Incomplete data must not finish successfully") }
            catch { XCTAssertEqual(error as? ChatGPTAccountError, expected) }
        }
    }

    func testFailedIncompleteErrorAndAllToolItemsAreExplicitSafeFailures() throws {
        let cases: [([String: Any], ChatGPTAccountError)] = [
            (["type": "response.failed", "response": ["error": ["message": "private-oauth-value"]]], .responseFailed),
            (["type": "response.incomplete"], .incomplete), (["type": "error", "message": "synthetic-access"], .responseFailed),
            (["type": "response.output_item.added", "item": ["type": "function_call", "name": "Bash", "arguments": "{}"]], .unsupportedTools),
            (["type": "response.function_call_arguments.delta", "delta": "{}"], .unsupportedTools),
            (["type": "response.completed", "response": ["output": [["type": "web_search_call"]]]], .unsupportedTools),
            (["type": "response.completed", "response": ["status": "incomplete", "output": []]], .incomplete)
        ]
        for (event, expected) in cases {
            var parser = ChatGPTResponsesParser()
            do { _ = try parser.feed(chatGPTRawSSE([event])); XCTFail("Unsupported or failed response must stop") }
            catch {
                XCTAssertEqual(error as? ChatGPTAccountError, expected)
                XCTAssertFalse(error.localizedDescription.contains("private-oauth"))
                XCTAssertFalse(error.localizedDescription.contains("synthetic-access"))
            }
        }
    }

    func testOnlyPreBody401ForcesRefreshAndRetriesExactlyOnce() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let attempts = ChatGPTCounter()
        let refreshes = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                refreshes.next()
                return try .json(chatGPTTokens(access: "new-access", refresh: "new-refresh"))
            }
            if attempts.next() == 1 { return try .json(["error": ["message": "synthetic-access"]], status: 401) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer new-access")
            return try .sse([chatGPTCompleted(text: "ok")])
        }
        let events = try await collect(service)
        XCTAssertEqual(events, [.text("ok"), .finished("stop")])
        XCTAssertEqual(attempts.value, 2)
        XCTAssertEqual(refreshes.value, 1)
        ChatGPTFixtureProtocol.install { _ in try .sse([["type": "error", "code": 401, "message": "private-token"]]) }
        await expect(.responseFailed) { try await self.collect(service) }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
    }

    func testSecond401IsTypedReauthenticationNotCoveyLoginAndNeverRetriesAgain() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let attempts = ChatGPTCounter()
        let refreshes = ChatGPTCounter()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" { refreshes.next(); return try .json(chatGPTTokens(access: "new-access")) }
            attempts.next()
            return try .json(["message": "synthetic-access new-access synthetic-refresh"], status: 401)
        }
        await expect(.requiresReauthentication) { try await self.collect(service) }
        XCTAssertEqual(attempts.value, 2)
        XCTAssertEqual(refreshes.value, 1)
        let status = try await service.status(owner: owner)
        XCTAssertFalse(status.connected)
        XCTAssertTrue(status.needsReauth)
    }

    func testConcurrentPreBody401SharesOneRotation() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        let oldRequests = expectation(description: "both old tokens rejected")
        oldRequests.expectedFulfillmentCount = 2
        let refreshes = ChatGPTCounter()
        let gate = ChatGPTTestGate()
        ChatGPTFixtureProtocol.install { request in
            if request.url?.path == "/oauth/token" {
                refreshes.next()
                await gate.wait()
                return try .json(chatGPTTokens(access: "shared-new-access", refresh: "shared-new-refresh"))
            }
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-access" {
                oldRequests.fulfill()
                return try .json([:], status: 401)
            }
            return try .sse([chatGPTCompleted(text: "ok")])
        }
        let a = Task { try await self.collect(service) }
        let b = Task { try await self.collect(service) }
        await fulfillment(of: [oldRequests], timeout: 3)
        await gate.release()
        _ = try await a.value
        _ = try await b.value
        XCTAssertEqual(refreshes.value, 1)
    }

    func testQuotaNetworkAndPartialOutputFailuresNeverReplayGeneration() async throws {
        installDefault()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: ChatGPTMemoryCredentials())
        try await connect(service)
        ChatGPTFixtureProtocol.install { _ in try .json(["detail": "private-oauth-value"], status: 429) }
        await expect(.quota) { try await self.collect(service) }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
        ChatGPTFixtureProtocol.install { _ in throw URLError(.networkConnectionLost, userInfo: [NSLocalizedDescriptionKey: "synthetic-access"]) }
        await expect(.network) { try await self.collect(service) }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
        let partialArrived = expectation(description: "partial output delivered before interruption")
        let gate = ChatGPTTestGate()
        ChatGPTFixtureProtocol.install { _ in
            var fixture = try ChatGPTHTTPFixture.sse([["type": "response.output_text.delta", "delta": "保留部分"]])
            fixture.gate = gate
            fixture.pauseBeforeFinish = true
            fixture.finishError = URLError(.networkConnectionLost)
            return fixture
        }
        let partial = Task { () -> ([ChatEvent], ChatGPTAccountError?) in
            var received: [ChatEvent] = []
            do {
                let stream = try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil)
                for try await event in stream {
                    received.append(event)
                    if case .text = event { partialArrived.fulfill() }
                }
                XCTFail("Interrupted body must fail")
                return (received, nil)
            } catch { return (received, error as? ChatGPTAccountError) }
        }
        await fulfillment(of: [partialArrived], timeout: 3)
        await gate.release()
        let (received, error) = await partial.value
        XCTAssertEqual(error, .interrupted)
        XCTAssertEqual(received, [.text("保留部分")])
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
    }

    func testCredentialReadLoginWriteAndDisconnectFailuresAreClosed() async throws {
        installDefault()
        let badRead = ChatGPTMemoryCredentials()
        badRead.fail(read: true)
        let unreadable = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: badRead)
        await expect(.storage) { try await unreadable.status(owner: self.owner) }
        XCTAssertTrue(ChatGPTFixtureProtocol.requests.isEmpty)
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        let flow = try await service.startLogin(owner: owner)
        storage.fail(write: true)
        await expect(.storage) { try await service.pollLogin(flow, owner: self.owner) }
        await expect(.storage) { try await service.status(owner: self.owner) }
        XCTAssertTrue(storage.entries.isEmpty)
        storage.fail()
        try await service.disconnect(owner: owner)
        try await connect(service)
        storage.fail(delete: true)
        await expect(.storage) { try await service.disconnect(owner: self.owner) }
        await expect(.storage) { try await service.status(owner: self.owner) }
        await expect(.storage) { try await service.catalog(owner: self.owner) }
        storage.fail()
        try await service.disconnect(owner: owner)
        let status = try await service.status(owner: owner)
        XCTAssertFalse(status.connected)
        XCTAssertTrue(storage.entries.isEmpty)
    }

    func testRefreshStorageFailureNeverPublishesRotatedTokensOrContinuesSending() async throws {
        installDefault()
        let clock = ChatGPTTestClock()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage, now: { clock.now })
        try await connect(service)
        clock.advance(3541)
        storage.fail(write: true)
        ChatGPTFixtureProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/oauth/token")
            return try .json(chatGPTTokens(access: "unsaved-access", refresh: "unsaved-refresh"))
        }
        await expect(.storage) { try await service.catalog(owner: self.owner) }
        await expect(.storage) { try await service.status(owner: self.owner) }
        XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, 1)
        XCTAssertFalse(storage.entries.values.contains { $0.contains("unsaved-access") || $0.contains("unsaved-refresh") })
    }

    func testMetadataStorageFailureAlsoClosesConnectionWithoutPublishingUnsavedState() async throws {
        for selecting in [false, true] {
            installDefault()
            let storage = ChatGPTMemoryCredentials()
            let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
            try await connect(service)
            let previous = storage.entries
            storage.fail(write: true)
            if selecting { await expect(.storage) { try await service.selectModels([], owner: self.owner) } }
            else {
                ChatGPTFixtureProtocol.install { _ in try .json(["models": [["id": "unsaved-model"]]]) }
                await expect(.storage) { try await service.catalog(owner: self.owner) }
            }
            XCTAssertEqual(storage.entries, previous)
            await expect(.storage) { try await service.status(owner: self.owner) }
            let count = ChatGPTFixtureProtocol.requests.count
            await expect(.storage) { try await service.stream(owner: self.owner, modelID: "fixture-codex", messages: [], effort: nil) }
            XCTAssertEqual(ChatGPTFixtureProtocol.requests.count, count)
        }
    }

    func testCorruptOrWrongOwnerStoredEnvelopeIsNotAccepted() async throws {
        installDefault()
        let storage = ChatGPTMemoryCredentials()
        let service = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        try await connect(service)
        let key = try XCTUnwrap(storage.entries.keys.first)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(storage.entries[key]!.utf8)) as? [String: Any])
        object["owner"] = "another-tora-owner"
        try storage.set(String(decoding: JSONSerialization.data(withJSONObject: object), as: UTF8.self), for: key)
        let restored = ChatGPTAccountService(client: ChatGPTFixtureProtocol.client(), credentials: storage)
        await expect(.storage) { try await restored.status(owner: self.owner) }
    }

    func testFormEncodingAndRawTransportRejectHeaderInjectionWithoutWeakeningDefaults() async throws {
        let form = HTTPClient.formEncodedBody(["value": "a+b&= /🙂~", "space": "two words"])
        let parsed = try chatGPTForm(URLRequest(url: ChatGPTProtocol.tokenURL, body: form))
        XCTAssertEqual(parsed["value"], "a+b&= /🙂~")
        XCTAssertEqual(parsed["space"], "two words")
        ChatGPTFixtureProtocol.install { _ in XCTFail("Unsafe request must not reach URLProtocol"); return try .json([:]) }
        let client = ChatGPTFixtureProtocol.client()
        for headers in [["chatgpt-account-id": "id\r\nAuthorization: evil"], ["Invalid Header": "value"], ["Authorization": "Bearer bypass"]] {
            do { _ = try await client.response(at: ChatGPTProtocol.modelsURL, headers: headers); XCTFail("Unsafe header") }
            catch { XCTAssertEqual(error as? ChatError, .credentials) }
        }
        do { _ = try await client.response(at: URL(string: "http://chatgpt.com/backend-api/codex/models")!); XCTFail("Plain HTTP") }
        catch { XCTAssertEqual(error as? ChatError, .invalidURL) }
        XCTAssertTrue(ChatGPTFixtureProtocol.requests.isEmpty)
        XCTAssertFalse(HTTPClient.sameOrigin(ChatGPTProtocol.responsesURL, URL(string: "https://evil.invalid/responses")!))
    }

    private func installDefault() { ChatGPTFixtureProtocol.install { try chatGPTDefault($0) } }

    private func connect(_ service: ChatGPTAccountService, owner: String? = nil) async throws {
        let owner = owner ?? self.owner
        let flow = try await service.startLogin(owner: owner)
        let result = try await service.pollLogin(flow, owner: owner)
        XCTAssertEqual(result, .connected)
        _ = try await service.catalog(owner: owner)
        try await service.selectModels(["fixture-codex"], owner: owner)
    }

    private func collect(_ service: ChatGPTAccountService, messages: [WireMessage] = [], effort: String? = nil) async throws -> [ChatEvent] {
        let stream = try await service.stream(owner: owner, modelID: "fixture-codex", messages: messages, effort: effort)
        var events: [ChatEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private func expect<T>(_ expected: ChatGPTAccountError, file: StaticString = #filePath, line: UInt = #line,
                           _ operation: () async throws -> T) async {
        do { _ = try await operation(); XCTFail("Expected \(expected)", file: file, line: line) }
        catch {
            XCTAssertEqual(error as? ChatGPTAccountError, expected, file: file, line: line)
            XCTAssertNil(error as? ChatError, "Subscription errors must never be Covey authentication errors", file: file, line: line)
            for secret in ["synthetic-access", "synthetic-refresh", "private-oauth-value", "unsaved-access", "private-device-id"] {
                XCTAssertFalse(error.localizedDescription.contains(secret), file: file, line: line)
            }
        }
    }

    private func expectFailure<T>(file: StaticString = #filePath, line: UInt = #line, _ operation: () async throws -> T) async {
        do { _ = try await operation(); XCTFail("Invalidated request must fail", file: file, line: line) }
        catch { XCTAssertTrue(error is CancellationError || error is ChatGPTAccountError, file: file, line: line) }
    }
}

// Dedicated upstream-only fixtures. The production service, transport and parser all run unchanged.
private struct ChatGPTHTTPFixture: @unchecked Sendable {
    var status = 200
    var headers = ["Content-Type": "application/json"]
    var chunks: [Data]
    var pauseBeforeChunk: Int?
    var pauseBeforeFinish = false
    var gate: ChatGPTTestGate?
    var finishError: Error?

    static func json(_ object: Any, status: Int = 200, headers: [String: String] = [:]) throws -> Self {
        Self(status: status, headers: ["Content-Type": "application/json"].merging(headers) { _, value in value },
             chunks: [try JSONSerialization.data(withJSONObject: object)])
    }

    static func sse(_ events: [[String: Any]]) throws -> Self {
        Self(headers: ["Content-Type": "text/event-stream"], chunks: [try chatGPTRawSSE(events)])
    }
}

private final class ChatGPTFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var handler: (@Sendable (URLRequest) async throws -> ChatGPTHTTPFixture)?
    private static var captured: [URLRequest] = []
    private var delivery: Task<Void, Never>?

    static func install(_ handler: @escaping @Sendable (URLRequest) async throws -> ChatGPTHTTPFixture) {
        lock.lock()
        self.handler = handler
        captured = []
        lock.unlock()
    }

    static var requests: [URLRequest] { lock.withLock { captured } }

    static func client() -> HTTPClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatGPTFixtureProtocol.self]
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return HTTPClient(session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            var normalized = request
            normalized.httpBody = try chatGPTBody(request)
            let (handler, request) = Self.lock.withLock { () -> ((@Sendable (URLRequest) async throws -> ChatGPTHTTPFixture)?, URLRequest) in
                Self.captured.append(normalized)
                return (Self.handler, normalized)
            }
            delivery = Task {
                do {
                    guard let handler else { throw URLError(.unsupportedURL) }
                    let fixture = try await handler(request)
                    try Task.checkCancellation()
                    guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: fixture.headers) else {
                        throw URLError(.badServerResponse)
                    }
                    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                    for (index, chunk) in fixture.chunks.enumerated() {
                        if fixture.pauseBeforeChunk == index { await fixture.gate?.wait() }
                        try Task.checkCancellation()
                        client?.urlProtocol(self, didLoad: chunk)
                    }
                    if fixture.pauseBeforeFinish { await fixture.gate?.wait() }
                    try Task.checkCancellation()
                    if let error = fixture.finishError { throw error }
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    if !Task.isCancelled { client?.urlProtocol(self, didFailWithError: error) }
                }
            }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }

    override func stopLoading() { delivery?.cancel() }
}

private final class ChatGPTMemoryCredentials: CredentialStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var history: [(key: String, value: String?)] = []
    private var rejectRead = false
    private var rejectWrite = false
    private var rejectDelete = false
    var entries: [String: String] { lock.withLock { values } }
    var writes: [(key: String, value: String?)] { lock.withLock { history } }
    func fail(read: Bool = false, write: Bool = false, delete: Bool = false) {
        lock.withLock { rejectRead = read; rejectWrite = write; rejectDelete = delete }
    }
    func string(for key: String) throws -> String? {
        try lock.withLock {
            if rejectRead { throw ChatError.credentials }
            return values[key]
        }
    }
    func set(_ value: String?, for key: String) throws {
        try lock.withLock {
            if value == nil ? rejectDelete : rejectWrite { throw ChatError.credentials }
            values[key] = value
            history.append((key, value))
        }
    }
}

private actor ChatGPTTestGate {
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        released = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private final class ChatGPTTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value.addTimeInterval(seconds) } }
}

private final class ChatGPTCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    @discardableResult func next() -> Int { lock.withLock { count += 1; return count } }
}

private func chatGPTBody(_ request: URLRequest) throws -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count == 0 { break }
        guard count > 0 else { throw URLError(.cannotDecodeRawData) }
        data.append(contentsOf: buffer.prefix(count))
    }
    return data
}

private func chatGPTJSONBody(_ request: URLRequest) throws -> [String: String] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: chatGPTBody(request)) as? [String: String])
}

private func chatGPTForm(_ request: URLRequest) throws -> [String: String] {
    let body = String(decoding: try chatGPTBody(request), as: UTF8.self)
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let key = try XCTUnwrap(String(parts[0]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding)
        let value = try XCTUnwrap((parts.count > 1 ? String(parts[1]) : "").replacingOccurrences(of: "+", with: " ").removingPercentEncoding)
        fields[key] = value
    }
    return fields
}

private func chatGPTTokens(access: String = "synthetic-access", refresh: String = "synthetic-refresh", subject: String = "user-fixture", account: String = "workspace-fixture") throws -> [String: Any] {
    let claims: [String: Any] = ["sub": subject, "email": "person@example.com", "https://api.openai.com/auth": ["chatgpt_account_id": account]]
    let encoded = try JSONSerialization.data(withJSONObject: claims).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    return ["access_token": access, "refresh_token": refresh, "expires_in": 3600, "id_token": "header.\(encoded).signature"]
}

private func chatGPTCompleted(text: String? = nil) -> [String: Any] {
    let output: [[String: Any]] = text.map { [["type": "message", "content": [["type": "output_text", "text": $0]]]] } ?? []
    return ["type": "response.completed", "response": ["object": "response", "status": "completed", "output": output]]
}

private func chatGPTRawSSE(_ events: [[String: Any]], leading: String = "", terminated: Bool = true) throws -> Data {
    var data = Data(leading.utf8)
    for (index, event) in events.enumerated() {
        data.append(Data("data: ".utf8))
        data.append(try JSONSerialization.data(withJSONObject: event, options: [.withoutEscapingSlashes]))
        if terminated || index != events.count - 1 { data.append(Data("\r\n\r\n".utf8)) }
    }
    return data
}

private func chatGPTDefault(_ request: URLRequest) throws -> ChatGPTHTTPFixture {
    switch request.url?.path {
    case "/api/accounts/deviceauth/usercode":
        XCTAssertEqual(request.url?.host, "auth.openai.com")
        return try .json(["device_auth_id": "private-device-id", "user_code": "ABCD-EFGH", "interval": 1, "expires_in": 900])
    case "/api/accounts/deviceauth/token":
        XCTAssertEqual(request.url?.host, "auth.openai.com")
        return try .json(["authorization_code": "private+code&=/测试", "code_verifier": "private+verifier&=/"])
    case "/oauth/token":
        XCTAssertEqual(request.url?.host, "auth.openai.com")
        return try .json(chatGPTTokens())
    case "/backend-api/codex/models":
        XCTAssertEqual(request.url?.host, "chatgpt.com")
        return try .json(["models": [["slug": "fixture-codex", "display_name": "Fixture Codex", "context_window": 200000,
                                     "supported_reasoning_levels": ["none", "minimal", "low", "medium", "high", "xhigh", "max"]]]])
    case "/backend-api/codex/responses":
        XCTAssertEqual(request.url?.host, "chatgpt.com")
        return try .sse([chatGPTCompleted(text: "fixture reply")])
    default: throw URLError(.unsupportedURL)
    }
}

private extension URLRequest {
    init(url: URL, body: Data) { self.init(url: url); self.httpBody = body }
}
