import Foundation
import XCTest
import Combine
@testable import CoveyChatCore

@MainActor
final class DeepSeekFeatureTests: XCTestCase {
    private var directories: [URL] = []
    override func tearDownWithError() throws { for url in directories { try FileManager.default.removeItem(at: url) }; directories = [] }

    func testComposerThinkingSelectsFlashAndProEfforts() async throws {
        let (model, _) = try await fixture()
        model.officialModels.append(ChatModel(id: OfficialChatPolicy.deepSeekProID, name: "DeepSeek V4 Pro",
            model: OfficialChatPolicy.deepSeekProID, source: .official, baseURL: nil, efforts: ["high", "max"], allowed: true))
        let models = Array(repeating: OfficialChatPolicy.modelID, count: 4) + [OfficialChatPolicy.deepSeekProID]
        let efforts: [String?] = [nil, "low", "high", "max", "max"]
        for index in efforts.indices {
            await model.chooseComposerThinking(model.composerThinkingSteps[index])
            XCTAssertEqual(model.selectedModel?.model, models[index])
            XCTAssertEqual(model.reasoningEffort, efforts[index])
            XCTAssertEqual(model.thinkingEnabled, index > 0)
            XCTAssertEqual(model.composerThinkingIndex, index)
        }
        XCTAssertEqual(model.composerModelSelectionID, model.officialModels.first { $0.model == OfficialChatPolicy.modelID }?.id)
    }

    func testExplicitSearchRunsOnceAndPreservesThinkingOffReminderAndTitle() async throws {
        let (model, store) = try await fixture()
        await model.chooseComposerThinking(ComposerThinkingStep.deepSeek[0])
        TestURLProtocol.install { request in
            if request.url?.path == "/v1/tools/search" {
                return try .json(["results": [["title": "来源", "url": "https://example.com/source", "snippet": "可核对资料"]]])
            }
            XCTAssertEqual(request.url?.path, "/chat/completions")
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixtureDeepSeekKey)
            let body = try fixtureRequestBody(request)
            XCTAssertEqual((body["thinking"] as? [String: String])?["type"], "disabled")
            XCTAssertNil(body["reasoning_effort"])
            let tools = (body["tools"] as? [[String: Any]])?.compactMap { $0["type"] as? String }
            XCTAssertEqual((body["safety_check"] as? [String: String])?["level"], "high")
            XCTAssertEqual((body["title"] as? [String: Bool])?["enabled"], true)
            XCTAssertNil(tools)
            let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(rows.first?["role"] as? String, "system")
            XCTAssertEqual(rows.first?["content"] as? String, CoveyPrompt.render(webSearch: true, providedSearchResults: true))
            XCTAssertEqual(rows.dropFirst().first?["role"] as? String, "latest_reminder")
            XCTAssertTrue((rows.dropFirst().first?["content"] as? String)?.contains(",,App,") == true)
            XCTAssertEqual(rows.last?["role"] as? String, "user")
            return .stream([try fixtureDelta(text: "已核对来源", finish: nil), Self.finalChunk, "[DONE]"])
        }
        model.draft = "查一下今天的新闻"
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
        let current = try XCTUnwrap(model.conversation)
        XCTAssertEqual(current.title, "云端会话标题")
        XCTAssertEqual(current.messages.last?.citations?.first?.url, "https://example.com/source")
        XCTAssertEqual(current.messages.last?.serverToolCalls?.count, 1)
        XCTAssertEqual(current.thinkingEnabled, false)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/v1/tools/search" }.count, 1)
        let restored = try await store.load(id: current.id, owner: current.owner)
        XCTAssertEqual(restored, current)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        XCTAssertFalse(current.messages.last?.text.contains("隐藏的决策草稿") == true)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/tochat/title" })

        TestURLProtocol.install { request in
            if request.url?.path == "/v1/tools/search" { return try .json(["results": []] as [String: Any]) }
            let rows = try XCTUnwrap(fixtureRequestBody(request)["messages"] as? [[String: Any]])
            let previous = try XCTUnwrap(rows.first { $0["role"] as? String == "assistant" })
            XCTAssertNotNil(previous["server_tool_calls"], "Read-link signatures must survive the native follow-up round")
            XCTAssertEqual(rows.filter { $0["role"] as? String == "latest_reminder" }.count, 2)
            return .stream([try fixtureDelta(text: "后续回答", finish: "stop"), "[DONE]"])
        }
        model.draft = "继续"
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
    }

    func testContentFilterRetractsAlreadyStreamedTextAndReasoningFromStorage() async throws {
        let (model, store) = try await fixture()
        TestURLProtocol.install { _ in
            let first = try fixtureDelta(text: "应撤回的正文")
            let reasoning = try fixtureDelta(reasoning: "应撤回的思考")
            // Exceed URLSession's MIME-sniff prefix so the first text really arrives before EOF.
            let prefix = ": " + String(repeating: " ", count: 2048) + "\n\ndata: " + first + "\n\n"
            return HTTPFixture(headers: ["Content-Type": "text/event-stream", "X-Content-Type-Options": "nosniff"], chunks: [
                Data(prefix.utf8), Data("data: {\"choices\":[],\"search_progress\":{\"phase\":\"searching\",\"query\":\"测试资料\"}}\n\n".utf8), Data(("data: " + reasoning + "\n\n").utf8), Data(#"data: {"choices":[{"index":0,"delta":{"content":""},"finish_reason":"content_filter"}]}"#.appending("\n\n").utf8),
                Data("data: [DONE]\n\n".utf8)
            ], delayNanoseconds: 200_000_000)
        }
        model.draft = "审核测试"
        var observedPartial = false
        let observer = model.$conversation.sink { value in
            if value?.messages.last?.text == "应撤回的正文" { observedPartial = true }
        }
        defer { observer.cancel() }
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertTrue(observedPartial, "The published partial answer must be retracted, not merely hidden at decode time")
        let current = try XCTUnwrap(model.conversation)
        XCTAssertEqual(current.messages.last?.text, DeepSeekMetadata.refusal)
        XCTAssertEqual(current.messages.last?.reasoning, "")
        XCTAssertEqual(current.messages.last?.finishReason, "content_filter")
        XCTAssertNil(current.messages.last?.citations)
        XCTAssertNil(current.messages.last?.activityTrace)
        XCTAssertNil(current.messages.last?.searchProgress)
        let saved = try await store.load(id: current.id, owner: current.owner)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(saved), as: UTF8.self).contains("应撤回"))
    }

    func testLateServerTitleDoesNotOverwriteManualRename() async throws {
        let (model, _) = try await fixture()
        TestURLProtocol.install { _ in .stream([try fixtureDelta(text: "回答"), Self.finalChunk, "[DONE]"], delayNanoseconds: 150_000_000) }
        model.draft = "标题测试"; model.sendDraft()
        let id = try XCTUnwrap(model.conversation?.id)
        await model.renameConversation(id, title: "我的手动标题")
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertEqual(model.conversation?.title, "我的手动标题")
    }

    func testReminderAndTTSUseDocumentedWireFormats() async throws {
        XCTAssertEqual(DeepSeekMetadata.reminder(date: Date(timeIntervalSince1970: 0), timeZone: TimeZone(secondsFromGMT: 0)!, language: "zh-Hans"), "1970-01-01,星期四,,App,中文")
        var wav = Data(repeating: 0, count: 44)
        wav.replaceSubrange(0..<4, with: Data("RIFF".utf8)); wav.replaceSubrange(8..<12, with: Data("WAVE".utf8))
        let expected = wav
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/tools/tts")
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixtureDeepSeekKey)
            let body = try fixtureRequestBody(request)
            XCTAssertEqual(body["voice_id"] as? String, "stella")
            XCTAssertEqual(body["text"] as? String, "需要朗读的正文")
            XCTAssertEqual(body["format"] as? String, "wav")
            XCTAssertEqual(body["filter_markdown"] as? Bool, true)
            return HTTPFixture(headers: ["Content-Type": "audio/wav"], chunks: [expected])
        }
        let actual = try await SpeechSynthesisService(client: TestURLProtocol.client()).synthesize("需要朗读的正文", apiKey: fixtureDeepSeekKey)
        XCTAssertEqual(actual, expected)
    }

    func testDirectProvisioningOnlySendsLoginTokenToCoveyAndCannotExpireLoginOnProvider401() async throws {
        TestURLProtocol.install(handleDirectAccess: false) { request in
            XCTAssertEqual(request.url?.host, fixtureServiceURL.host)
            XCTAssertEqual(request.url?.path, "/tochat/deepseek/direct")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixtureSessionToken)
            XCTAssertNil(request.httpBody)
            return try .json(["api_key": fixtureDeepSeekKey])
        }
        let key = try await DeepSeekDirectAccess.load(client: TestURLProtocol.client(), baseURL: fixtureServiceURL, sessionToken: fixtureSessionToken)
        XCTAssertEqual(key, fixtureDeepSeekKey)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            return try .json(["error": ["message": fixtureDeepSeekKey]], status: 401)
        }
        let official = ChatModel(id: OfficialChatPolicy.selectionID, name: "Flash", model: OfficialChatPolicy.modelID, source: .official, baseURL: nil, efforts: [], allowed: true)
        do {
            for try await _ in ChatService(client: TestURLProtocol.client()).stream(model: official, credential: key, messages: [WireMessage(role: .user, content: "测试")], effort: nil) {}
            XCTFail("Rejected provider key must fail")
        } catch {
            XCTAssertFalse((error as? ChatError)?.requiresLogin == true)
            XCTAssertFalse(error.localizedDescription.contains(key))
        }
    }

    func testDirectCredential401IsARealCoveySessionFailureAndInvalidCredentialNeverEscapes() async throws {
        for status in [200, 401, 503] {
            TestURLProtocol.install(handleDirectAccess: false) { _ in try .json(["api_key": "bad key\n"], status: status) }
            do {
                _ = try await DeepSeekDirectAccess.load(client: TestURLProtocol.client(), baseURL: fixtureServiceURL, sessionToken: fixtureSessionToken)
                XCTFail("Invalid credential response must fail")
            } catch {
                XCTAssertEqual((error as? ChatError)?.requiresLogin == true, status == 401)
                XCTAssertFalse(error.localizedDescription.contains("bad key"))
            }
        }
    }

    func testMicrophoneAmplitudeIsSilentAtNoiseFloorAndRespondsToSpeechLoudness() {
        XCTAssertEqual(VoiceAmplitude.normalized(decibels: -.infinity), 0)
        XCTAssertGreaterThan(VoiceAmplitude.normalized(decibels: -70), 0)
        XCTAssertEqual(VoiceAmplitude.normalized(decibels: -78), 0)
        XCTAssertGreaterThan(VoiceAmplitude.normalized(decibels: -25), VoiceAmplitude.normalized(decibels: -40))
        XCTAssertEqual(VoiceAmplitude.normalized(decibels: 0), 1)
    }

    private static let finalChunk = #"{"choices":[{"index":0,"delta":{"title":"云端会话标题","annotations":[{"type":"url_citation","url_citation":{"url":"https://example.com/source","title":"可核对来源","start_index":0,"end_index":6}}],"server_tool_calls":[{"index":0,"reasoning_content":"","calls":[{"index":0,"id":"server-test","type":"deepseek_read_url","signature":"fixture-signature","status":"completed"}]}]},"finish_reason":"stop"}]}"#

    private func fixture() async throws -> (AppModel, ConversationStore) {
        TestURLProtocol.installAccountResponses()
        let dir = try fixtureTemporaryDirectory(); directories.append(dir)
        let store = try ConversationStore(url: dir.appending(path: "chat.sqlite3"))
        let prefs = ChatPreferences(defaults: MemoryDefaults(suiteName: nil)!)
        prefs.serviceURL = fixtureServiceURL.absoluteString
        let model = AppModel(preferences: prefs, credentials: MemoryCredentials(), client: TestURLProtocol.client(), store: store, apple: FixtureAppleIntelligence(), aiConsent: ApprovedAIConsentFixture())
        await model.bootstrap()
        try await model.acceptSession(AuthSession(token: fixtureSessionToken, profile: fixtureProfile()), from: fixtureServiceURL)
        try await model.chooseModel(XCTUnwrap(model.models.first { $0.source == .official }))
        return (model, store)
    }
}
