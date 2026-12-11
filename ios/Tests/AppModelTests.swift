import Foundation
import Combine
import SQLite3
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import CoveyChatCore

final class AppModelTests: XCTestCase {
    private var directories: [URL] = []

    @MainActor
    func testLegacyPluginConversationContinuesWithoutPluginRequests() async throws {
        let prompt = "帮我搜这次会议"
        TestURLProtocol.installAccountResponses { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/chat/completions") == true)
            let body = try fixtureRequestBody(request)
            let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(rows.last?["content"] as? String, prompt)
            XCTAssertTrue(rows.contains { $0["content"] as? String == "旧会话回复" })
            XCTAssertNil(body["tools"])
            return .stream([try fixtureDelta(text: "新回复", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        let model = fixture.model
        let custom = customModel()
        try model.saveCustomModel(custom, apiKey: "retired-plugin-fixture-key")
        var history = Conversation(owner: model.owner, title: "旧插件会话", modelID: custom.id)
        history.officialPluginIDs = ["gmail"]
        var previousReply = ChatMessage(role: .assistant, text: "旧会话回复")
        previousReply.pluginActivities = [
            LegacyPluginActivity(id: UUID(), plugin: "gmail", tool: "gmail_search", status: .complete, detail: "历史操作")
        ]
        history.messages = [ChatMessage(role: .user, text: "旧会话提问"), previousReply]
        try await fixture.store.save(history)
        await model.openConversation(history.id)
        model.draft = prompt
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }

        XCTAssertEqual(model.conversation?.id, history.id)
        XCTAssertEqual(model.conversation?.messages.last?.text, "新回复")
        let saved = try await fixture.store.load(id: history.id, owner: model.owner)
        XCTAssertEqual(saved?.officialPluginIDs, history.officialPluginIDs)
        XCTAssertEqual(saved?.messages.first { $0.id == previousReply.id }?.pluginActivities, previousReply.pluginActivities)
        XCTAssertFalse(TestURLProtocol.requests.contains {
            $0.url?.path.hasPrefix("/mobile/plugins") == true || $0.url?.path == "/v1/tools/search"
        })
    }

    @MainActor
    func testLegacyWritingConversationContinuesAsRegularChat() async throws {
        TestURLProtocol.installAccountResponses { request in
            let body = try fixtureRequestBody(request), rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(rows.first?["content"] as? String, CoveyPrompt.render())
            XCTAssertEqual(rows.dropFirst().first?["content"] as? String, "原有对话")
            XCTAssertEqual(rows.last?["content"] as? String, "继续聊天")
            return .stream([try fixtureDelta(text: "新回复", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true), custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "writing-fixture-key")
        var history = Conversation(owner: fixture.model.owner, title: "旧写作会话", modelID: custom.id)
        history.workspace = .writing
        history.inputMode = .writing
        history.messages = [ChatMessage(role: .user, text: "原有对话"), ChatMessage(role: .assistant, text: "原有回复")]
        try await fixture.store.save(history)
        await fixture.model.openConversation(history.id)
        fixture.model.draft = "继续聊天"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let current = try XCTUnwrap(fixture.model.conversation)
        XCTAssertEqual(current.id, history.id)
        XCTAssertEqual(current.messages.last?.text, "新回复")
        let persisted = try await fixture.store.load(id: current.id, owner: current.owner)
        XCTAssertEqual(persisted?.messages.first?.text, "原有对话")
    }

    @MainActor
    func testReopeningInterruptedActivityUsesItsLastSavedTimeNotTimeOffline() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let start = Date(timeIntervalSince1970: 100)
        var trace = ReplyActivityTrace(startedAt: start)
        trace.appendReasoning("仍在思考。")
        trace.record(.init(phase: .searching, query: "资料"))
        var conversation = Conversation(owner: fixture.model.owner, title: "中断记录", modelID: try XCTUnwrap(fixture.model.selectedChatModel?.id))
        conversation.messages = [ChatMessage(role: .user, text: "核查资料"), ChatMessage(role: .assistant, reasoning: "仍在思考。", status: .streaming, activityTrace: trace)]
        conversation.updatedAt = start.addingTimeInterval(5)
        try await fixture.store.save(conversation)
        await fixture.model.openConversation(conversation.id)
        let message = try XCTUnwrap(fixture.model.conversation?.messages.last)
        XCTAssertEqual(message.status, .stopped)
        XCTAssertEqual(message.activityTrace?.elapsed(), 5)
        XCTAssertTrue(message.activityTrace?.items.allSatisfy { !$0.active } == true)
    }

    @MainActor
    func testImageWordsNeverExecuteWithoutAnActualModelToolCall() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertTrue(request.url?.path.hasSuffix("/chat/completions") == true)
            let body = try fixtureRequestBody(request)
            let tools = body["tools"] as? [[String: Any]]
            XCTAssertEqual(tools?.compactMap { $0["type"] as? String }, ["deepseek_web_search", "deepseek_read_url"])
            return .stream([try fixtureDelta(text: "请先确认你想要的风格。", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.draft = "帮我生成一张图片"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "请先确认你想要的风格。")
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path.hasPrefix("/tochat/images/") == true })
        XCTAssertFalse(fixture.model.conversation?.messages.last?.imageGeneration == true)
    }

    @MainActor
    func testHistoryCachePreservesCurrentChanges() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "回答", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel(); try fixture.model.saveCustomModel(custom, apiKey: "fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "第一段"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let first = try XCTUnwrap(fixture.model.conversation)
        await fixture.model.newConversation(); fixture.model.draft = "第二段"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        await fixture.model.openConversation(first.id)
        XCTAssertEqual(fixture.model.conversation?.messages, first.messages)
        await fixture.model.renameConversation(first.id, title: "新的标题")
        await fixture.model.newConversation(); await fixture.model.openConversation(first.id)
        XCTAssertEqual(fixture.model.conversation?.title, "新的标题")
        await fixture.model.deleteConversation(first.id)
        XCTAssertFalse(fixture.model.summaries.contains { $0.id == first.id })
    }

    @MainActor
    func testDeepSeekProKeepsStreamingWhenSwitchingChatsAndPreservesLegacyHistory() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let origin = CoveyServiceEdition.defaultOrigin
        fixture.preferences.serviceURL = origin
        fixture.preferences.acceptedGlobalTransfer = true
        try fixture.credentials.set(fixture.credentials.string(for: fixtureSessionKey()), for: fixtureSessionKey(serviceURL: origin))
        let grantKey = "mobile-model-grant." + ChatPreferences.scope(origin + "|" + fixtureSessionToken)
        let grant = try JSONSerialization.data(withJSONObject: ["grant": "fixture-model-grant", "expiresAt": Date().timeIntervalSince1970 * 1000 + 60000])
        try fixture.credentials.set(String(decoding: grant, as: UTF8.self), for: grantKey)
        let modelID = OfficialChatPolicy.deepSeekProID
        let retiredID = "gpt-6.2-sol"
        TestURLProtocol.install { request in
            if request.url?.path.hasSuffix("/geo") == true || request.url?.query == "tora_startup=1" { return try .json(["country": "SG"]) }
            if request.url?.path == "/mobile/official-models" {
                return try fixtureOfficialCatalog(models: [modelID, retiredID].map {
                    ["id": $0, "name": $0, "efforts": ["high", "max"], "enabled": true, "allowed": true, "modes": ["chat"]]
                })
            }
            if let account = try fixtureAccountResponse(request) { return account }
            XCTAssertEqual(request.url?.path, "/mobile/official-models/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-tora-ios-model-grant"), "fixture-model-grant")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertEqual(try fixtureRequestBody(request)["stream"] as? Bool, true)
            var result = HTTPFixture.stream([
                try fixtureDelta(text: "第一段"), try fixtureDelta(text: "第二段"), try fixtureDelta(text: "第三段", finish: "stop"), "[DONE]"
            ], delayNanoseconds: 350_000_000)
            let second = result.chunks.remove(at: 1)
            result.chunks[0].append(second)
            return result
        }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        XCTAssertFalse(model.models.contains { $0.model == retiredID })
        let pro = try XCTUnwrap(model.models.first(where: { $0.model == modelID }))
        await model.chooseModel(pro)
        var other = Conversation(owner: model.owner, title: "另一条记录", modelID: "official-" + retiredID)
        other.messages = [ChatMessage(role: .user, text: "旧问题"), ChatMessage(role: .assistant, text: "旧回答")]
        try await fixture.store.save(other)

        model.draft = "请逐段回答"
        model.sendDraft()
        let original = try XCTUnwrap(model.conversation)
        try await fixtureWaitUntil { model.conversation?.messages.last?.text == "第一段第二段" }
        XCTAssertEqual(model.conversation?.messages.last?.status, .streaming)
        await model.openConversation(other.id)
        XCTAssertEqual(model.conversation?.messages, other.messages)
        XCTAssertEqual(model.selectedModel?.model, modelID)
        XCTAssertTrue(model.isGenerating)
        XCTAssertFalse(model.isGeneratingInOpenConversation)
        XCTAssertTrue(model.summaries.contains { $0.id == original.id })
        await model.openConversation(original.id)
        XCTAssertEqual(model.conversation?.messages.last?.status, .streaming)
        XCTAssertTrue(model.isGeneratingInOpenConversation)
        await model.openConversation(other.id)
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertEqual(model.conversation?.messages, other.messages)
        XCTAssertEqual(model.selectedModel?.model, modelID)
        XCTAssertNil(model.replyCompletion)
        let saved = try await fixture.store.load(id: original.id, owner: original.owner)
        XCTAssertEqual(saved?.messages.last?.text, "第一段第二段第三段")
        XCTAssertEqual(saved?.messages.last?.status, .complete)
    }

    @MainActor
    func testEditingAUserMessageCreatesAPersistedBranchAndPreservesOriginalHistoryAndDraft() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "真实生成的回答", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel(); try fixture.model.saveCustomModel(custom, apiKey: "edit-fixture-key")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "原始问题"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let original = try XCTUnwrap(fixture.model.conversation), question = try XCTUnwrap(original.messages.first)
        fixture.model.draft = "保留未发送草稿"
        try await fixture.model.editUserMessage(question.id, text: "修改后的问题")
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let edited = try XCTUnwrap(fixture.model.conversation)
        XCTAssertNotEqual(edited.id, original.id)
        XCTAssertEqual(edited.title, original.title)
        XCTAssertNotEqual(edited.messages.first?.id, question.id)
        XCTAssertEqual(edited.messages.first?.text, "修改后的问题")
        XCTAssertEqual(edited.messages.last?.text, "真实生成的回答")
        XCTAssertEqual(fixture.model.draft, "保留未发送草稿")
        let savedOriginal = try await fixture.store.load(id: original.id, owner: original.owner)
        XCTAssertEqual(savedOriginal, original)
        XCTAssertEqual(fixture.model.summaries.count, 2)
    }

    override func tearDownWithError() throws {
        for directory in directories { try FileManager.default.removeItem(at: directory) }
        directories = []
    }

    @MainActor
    func testAuthenticatedChatUsesRealTransportAndReopensPersistedHistory() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.url?.absoluteString, "https://custom.fixture.invalid/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer custom-key-fixture")
            return .stream([try fixtureDelta(reasoning: "思考内容"), try fixtureDelta(text: "服务返回的正文", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        XCTAssertTrue(fixture.model.isAuthenticated)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "custom-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "我的问题"
        XCTAssertTrue(fixture.model.canSend)
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let conversation = try XCTUnwrap(fixture.model.conversation)
        XCTAssertEqual(conversation.messages.map(\.role), [.user, .assistant])
        // Copyable answer data must remain the exact body, not include reasoning or credentials.
        XCTAssertEqual(conversation.messages.last?.text, "服务返回的正文")
        XCTAssertEqual(conversation.messages.last?.reasoning, "思考内容")
        XCTAssertEqual(conversation.messages.last?.status, .complete)
        let completion = try XCTUnwrap(fixture.model.replyCompletion)
        XCTAssertEqual(completion.message(in: conversation, identity: fixture.model.identityGeneration)?.id, conversation.messages.last?.id)
        XCTAssertEqual(fixture.model.summaries.count, 1)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/auth/me" }.count, 1)

        let reopened = reopen(fixture)
        await reopened.bootstrap()
        XCTAssertTrue(reopened.isAuthenticated)
        XCTAssertEqual(reopened.summaries.count, 1)
        XCTAssertEqual(reopened.customModels.map(\.id), [custom.id])
        await reopened.openConversation(conversation.id)
        XCTAssertEqual(reopened.conversation, conversation)
        XCTAssertNil(reopened.replyCompletion, "Restored history must never emit an automatic readout event")
        XCTAssertEqual(reopened.selectedModel?.id, custom.id)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1, "Restoring history must not replay inference")
    }

    @MainActor
    func testRetryReplacesOnlyFailedAssistantAndNeverAutoResends() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "未完成")]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "重试问题"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let original = try XCTUnwrap(fixture.model.conversation)
        XCTAssertEqual(original.messages.last?.status, .failed)
        XCTAssertEqual(original.messages.last?.text, "未完成")
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        XCTAssertTrue(fixture.model.canRetry)

        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/chat/completions")
            let messages = try XCTUnwrap(fixtureRequestBody(request)["messages"] as? [[String: String]])
            XCTAssertEqual(messages.first, ["role": "system", "content": CoveyPrompt.render()])
            XCTAssertEqual(messages.dropFirst().map { $0 }, [["role": "user", "content": "重试问题"]])
            return .stream([try fixtureDelta(text: "重新生成成功", finish: "stop"), "[DONE]"])
        }
        fixture.model.retryLastMessage()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.count, 2)
        XCTAssertEqual(fixture.model.conversation?.messages.first, original.messages.first)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.id, original.messages.last?.id)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "重新生成成功")
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .complete)
        XCTAssertNil(fixture.model.conversation?.messages.last?.error)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    func testStoppingKeepsPartialAndDeletingDoesNotResurrect() async throws {
        TestURLProtocol.installAccountResponses { _ in
            .stream([try fixtureDelta(text: "第一段"), try fixtureDelta(text: "不应迟到出现", finish: "stop"), "[DONE]"], delayNanoseconds: 120_000_000)
        }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "请回答"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { fixture.model.conversation?.messages.last?.text == "第一段" }
        let id = try XCTUnwrap(fixture.model.conversation?.id)
        await fixture.model.stopGeneration()
        XCTAssertFalse(fixture.model.isGenerating)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .stopped)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "第一段")
        await fixture.model.deleteConversation(id)
        XCTAssertNil(fixture.model.conversation)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        let saved = try await fixture.store.load(id: id, owner: fixture.model.owner)
        XCTAssertNil(saved)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testAccountAndServiceChangesDoNotExposeAnotherOwnersHistoryOrModels() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "账号回答", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel()
        let guestOwner = fixture.model.owner
        let guest = Conversation(owner: guestOwner, title: "保留的旧访客记录", modelID: "custom-legacy")
        try await fixture.store.save(guest)
        let guestModel = customModel()
        try fixture.preferences.saveModels([guestModel], owner: guestOwner)

        try await authenticate(fixture)
        let firstOwner = fixture.model.owner
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        await fixture.model.openConversation(guest.id)
        XCTAssertNil(fixture.model.conversation)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "account-42-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "账号 42 的记录"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let first = try XCTUnwrap(fixture.model.conversation)

        TestURLProtocol.installAccountResponses(accountID: 43)
        try await authenticate(fixture, token: "account-43-session-fixture")
        XCTAssertEqual(fixture.model.account?.id, 43)
        XCTAssertNotEqual(fixture.model.owner, firstOwner)
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        await fixture.model.openConversation(first.id)
        XCTAssertNil(fixture.model.conversation)

        TestURLProtocol.installAccountResponses()
        try await authenticate(fixture)
        XCTAssertEqual(fixture.model.customModels.map(\.id), [custom.id])
        XCTAssertEqual(fixture.model.summaries.map(\.id), [first.id])
        await fixture.model.signOut()
        XCTAssertNil(fixture.model.account)
        XCTAssertEqual(fixture.model.owner, guestOwner)
        XCTAssertTrue(fixture.model.summaries.isEmpty, "Legacy guest data must not return to the logged-out UI")
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertTrue(fixture.model.models.isEmpty)
        let retainedGuest = try await fixture.store.load(id: guest.id, owner: guestOwner)
        let retainedAccount = try await fixture.store.load(id: first.id, owner: firstOwner)
        XCTAssertEqual(retainedGuest, guest)
        XCTAssertEqual(retainedAccount, first)
        XCTAssertEqual(try fixture.preferences.models(owner: guestOwner).map(\.id), [guestModel.id])

        try await fixture.model.configureService("https://another.fixture.invalid")
        try await authenticate(fixture)
        XCTAssertNotEqual(fixture.model.owner, firstOwner)
        XCTAssertEqual(fixture.model.account?.id, 42)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        await fixture.model.openConversation(first.id)
        XCTAssertNil(fixture.model.conversation)
    }

    @MainActor
    func testLateAccountRefreshCannotRestoreAnOldServiceIdentity() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.host, fixtureServiceURL.host)
            XCTAssertEqual(request.url?.path, "/auth/me")
            var response = try HTTPFixture.json(["id": 42, "email": "person-42@fixture.invalid", "banned": false])
            response.delayNanoseconds = 150_000_000
            return response
        }
        let refresh = Task { await fixture.model.refreshAccount() }
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/auth/me" } }
        try await fixture.model.configureService("https://new.fixture.invalid")
        await refresh.value
        XCTAssertNil(fixture.model.account)
        XCTAssertFalse(fixture.model.sessionVerified)
        XCTAssertFalse(fixture.model.isRefreshingModels)
        XCTAssertEqual(fixture.model.serviceURL, "https://new.fixture.invalid")
        XCTAssertEqual(TestURLProtocol.requests.count, 1, "A late me must not request an old account catalog")
    }

    @MainActor
    func testModelKeysNeverEnterPreferencesOrMessagesAndAreNotReusedAcrossOrigins() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        var custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "original-model-key-fixture")
        let saved = try XCTUnwrap(fixture.model.customModels.first)
        XCTAssertTrue(fixture.model.hasCredential(for: saved))
        custom.baseURL = "https://changed.fixture.invalid/v1"
        XCTAssertThrowsError(try fixture.model.saveCustomModel(custom, apiKey: ""))
        XCTAssertEqual(fixture.model.customModels, [saved], "A cross-origin edit requires a fresh key and must be atomic")

        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://changed.fixture.invalid/v1/models")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return try .json(["data": [["id": "fixture-model"]]])
        }
        let discovered = try await fixture.model.fetchModelIDs(custom, apiKey: "")
        XCTAssertEqual(discovered, ["fixture-model"])
        try fixture.model.saveCustomModel(custom, apiKey: "replacement-model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.host, "changed.fixture.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer replacement-model-key-fixture")
            return .stream([try fixtureDelta(text: "无跨源旧密钥", finish: "stop"), "[DONE]"])
        }
        fixture.model.draft = "安全测试"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let encoded = try JSONEncoder().encode(XCTUnwrap(fixture.model.conversation))
        let values = fixture.defaults.storedValues.compactMap { value in
            (value as? Data).map { String(decoding: $0, as: UTF8.self) } ?? value as? String
        }.joined()
        for secret in ["original-model-key-fixture", "replacement-model-key-fixture", fixtureSessionToken] {
            XCTAssertFalse(values.contains(secret))
            XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(secret))
        }
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    func testRemovingARequiredModelDisablesRetryInsteadOfLeavingAnEmptyAction() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "部分")]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "问题"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertTrue(fixture.model.canRetry)
        try fixture.model.removeCustomModel(XCTUnwrap(fixture.model.customModels.first))
        XCTAssertNil(fixture.model.selectedModel)
        XCTAssertFalse(fixture.model.canRetry)
        XCTAssertEqual(fixture.model.conversation?.modelID, custom.id, "Removing a model must not silently fall back")
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testFeedbackRefreshesRepeatedMessagesAndOldDismissalCannotHideANewerNotice() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.banner = "操作已完成"
        let first = try XCTUnwrap(fixture.model.feedbackNotice)
        fixture.model.banner = "操作已完成"
        let second = try XCTUnwrap(fixture.model.feedbackNotice)
        XCTAssertNotEqual(first.id, second.id)
        fixture.model.dismissFeedback(first.id)
        XCTAssertEqual(fixture.model.feedbackNotice?.id, second.id)
        fixture.model.dismissFeedback(second.id)
        XCTAssertNil(fixture.model.feedbackNotice)
        XCTAssertNil(fixture.model.banner)
        XCTAssertEqual(second.remainingDuration(voiceOver: false, now: second.createdAt.addingTimeInterval(4)), 0)
        XCTAssertEqual(second.remainingDuration(voiceOver: true, now: second.createdAt.addingTimeInterval(4)), 2, accuracy: 0.001)
    }

    @MainActor
    func testDismissingStorageAlertDoesNotClearFailureOrEnableSending() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.draft = "不能丢失的草稿"
        fixture.model.storageError = "保存失败"
        let notice = try XCTUnwrap(fixture.model.errorNotice)
        XCTAssertNotNil(notice.retry)
        fixture.model.dismissError(notice.id)
        XCTAssertNil(fixture.model.errorNotice)
        XCTAssertEqual(fixture.model.storageError, "保存失败")
        XCTAssertFalse(fixture.model.canSend)
        fixture.model.storageError = "保存失败"
        let retryNotice = try XCTUnwrap(fixture.model.errorNotice)
        XCTAssertNotEqual(retryNotice.id, notice.id)
        fixture.model.dismissError(retryNotice.id, retry: true)
        try await fixtureWaitUntil { fixture.model.storageError == nil }
        XCTAssertNil(fixture.model.storageError)
        XCTAssertNil(fixture.model.feedbackNotice)
        XCTAssertTrue(fixture.model.canSend)
    }

    @MainActor
    func testStorageFailureBlocksInferenceUntilRealSaveCanSucceed() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "恢复后的回答", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel(verifiedSession: true)
        try executeSQL("CREATE TRIGGER reject_save BEFORE INSERT ON conversations BEGIN SELECT RAISE(ABORT, 'fixture storage failure'); END", at: fixture.url)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "不可丢失的问题"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let user = fixture.model.conversation?.messages.first
        XCTAssertNotNil(fixture.model.storageError)
        XCTAssertFalse(fixture.model.canSend)
        XCTAssertFalse(fixture.model.canRetry)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .failed)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        try executeSQL("DROP TRIGGER reject_save", at: fixture.url)
        await fixture.model.retryStorage()
        XCTAssertNil(fixture.model.storageError)
        XCTAssertTrue(fixture.model.canRetry)
        fixture.model.retryLastMessage()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        XCTAssertEqual(fixture.model.conversation?.messages.first, user)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "恢复后的回答")
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .complete)
    }

    @MainActor
    func testLoginDoesNotPretendSuccessWhenKeychainWriteFails() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        let session = try await fixture.model.authenticationService().session(token: fixtureSessionToken)
        fixture.credentials.rejectWrites = true
        do {
            try await fixture.model.acceptSession(session, from: fixtureServiceURL)
            XCTFail("Login persistence must fail closed")
        } catch { XCTAssertEqual(error as? ChatError, .credentials) }
        XCTAssertNil(fixture.model.account)
        XCTAssertFalse(fixture.model.sessionVerified)
        XCTAssertFalse(fixture.model.canUseAccount)
        XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, ["/auth/me"])
    }

    @MainActor
    func testReadingModelCatalogDoesNotRunAChatOrChargeARequest() async throws {
        TestURLProtocol.installAccountResponses { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/models")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer discovery-key-fixture")
            XCTAssertNil(request.httpBody)
            return try .json(["data": [["id": "fixture-model"], ["id": "other-model"]]])
        }
        let fixture = try await makeModel(verifiedSession: true)
        let ids = try await fixture.model.fetchModelIDs(customModel(), apiKey: "discovery-key-fixture")
        XCTAssertEqual(ids, ["fixture-model", "other-model"])
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/v1/models" }.count, 1)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        XCTAssertNil(fixture.model.conversation)
        XCTAssertTrue(fixture.model.customModels.isEmpty)
    }

    @MainActor
    func testLateLoginAcceptanceCannotSendOldTokenToANewService() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel()
        let session = try await fixture.model.authenticationService().session(token: "original-service-token-fixture")
        let item = Conversation(owner: fixture.model.owner, title: "排队中的记录", modelID: "fixture")
        try await fixture.store.save(item)
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fixture.url.path, &raw), SQLITE_OK)
        let database = try XCTUnwrap(raw)
        var locked = true
        defer {
            if locked { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
            sqlite3_close(database)
        }
        XCTAssertEqual(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let blocker = Task.detached { try await fixture.store.rename(id: item.id, owner: item.owner, title: "已释放") }
        try await Task.sleep(for: .milliseconds(50))
        let login = Task { try await fixture.model.acceptSession(session, from: fixtureServiceURL) }
        try await fixtureWaitUntil { fixture.model.account?.id == 42 }
        let change = Task { try await fixture.model.configureService("https://changed.fixture.invalid") }
        try await fixtureWaitUntil { fixture.model.serviceURL == "https://changed.fixture.invalid" }
        XCTAssertEqual(sqlite3_exec(database, "COMMIT", nil, nil, nil), SQLITE_OK)
        locked = false
        _ = try await blocker.value
        try await change.value
        do {
            try await login.value
            XCTFail("A superseded login must be cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(fixture.model.account)
        XCTAssertTrue(fixture.model.officialModels.isEmpty)
        XCTAssertFalse(TestURLProtocol.requests.contains {
            $0.url?.host == "changed.fixture.invalid" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer original-service-token-fixture"
        })
    }

    @MainActor
    func testVerificationSheetClosesOnlyAfterAccountRefreshFinishes() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.needsVerification = true
        fixture.model.sheet = .verification
        TestURLProtocol.install { request in
            switch request.url?.path {
            case "/auth/human-verification":
                XCTAssertEqual(try fixtureRequestBody(request)["cf-turnstile-response"] as? String, "trial-proof-fixture")
                return try .json(["ok": true, "verified": true])
            case "/auth/me":
                var response = try XCTUnwrap(fixtureAccountResponse(request))
                response.delayNanoseconds = 150_000_000
                return response
            case "/tochat/quota": return try fixtureOfficialCatalog()
            default: throw URLError(.unsupportedURL)
            }
        }
        var verification: Task<Void, Error>?
        let cancellation = fixture.model.$sheet.dropFirst().sink { sheet in
            if sheet == nil { verification?.cancel() }
        }
        defer { cancellation.cancel() }
        verification = Task { try await fixture.model.completeVerification("trial-proof-fixture") }
        try await fixtureWaitUntil { fixture.model.isRefreshingModels }
        XCTAssertEqual(fixture.model.sheet, .verification)
        try await verification?.value
        XCTAssertTrue(fixture.model.sessionVerified)
        XCTAssertFalse(fixture.model.needsVerification)
        XCTAssertNil(fixture.model.sheet)
        XCTAssertTrue(fixture.model.banner?.contains("验证已完成") == true)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testCancelledRefreshDoesNotInvalidateAPreviouslyVerifiedSession() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.banner = "现有提示"
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/me")
            var response = try XCTUnwrap(fixtureAccountResponse(request))
            response.delayNanoseconds = 500_000_000
            return response
        }
        let refresh = Task { await fixture.model.refreshAccount() }
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/auth/me" } }
        refresh.cancel()
        await refresh.value
        XCTAssertTrue(fixture.model.sessionVerified)
        XCTAssertEqual(fixture.model.account?.id, 42)
        XCTAssertEqual(fixture.model.banner, "现有提示")
        XCTAssertFalse(fixture.model.isRefreshingModels)
    }

    @MainActor
    func testClearingHistoryDoesNotCrossAnExpiredIdentityWhileStopping() async throws {
        TestURLProtocol.installAccountResponses(handleDirectAccess: false) { request in
            XCTAssertEqual(request.url?.path, "/tochat/deepseek/direct")
            var response = try HTTPFixture.json(["detail": "fixture session expired"], status: 401)
            response.delayNanoseconds = 200_000_000
            return response
        }
        let fixture = try await makeModel()
        let guestOwner = fixture.model.owner
        let retained = Conversation(owner: guestOwner, title: "不应清除的访客记录", modelID: "guest-model")
        try await fixture.store.save(retained)
        try await authenticate(fixture)
        fixture.model.draft = "将遇到过期身份的请求"
        XCTAssertTrue(fixture.model.canSend)
        fixture.model.sendDraft()
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/tochat/deepseek/direct" } }

        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(fixture.url.path, &raw), SQLITE_OK)
        let database = try XCTUnwrap(raw)
        var locked = true
        defer {
            if locked { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
            sqlite3_close(database)
        }
        XCTAssertEqual(sqlite3_exec(database, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        try await fixtureWaitUntil { fixture.model.conversation?.messages.last?.status == .failed }
        let clearing = Task { await fixture.model.clearHistory() }
        try await fixtureWaitUntil { fixture.model.isStopping }
        XCTAssertEqual(sqlite3_exec(database, "COMMIT", nil, nil, nil), SQLITE_OK)
        locked = false
        await clearing.value

        XCTAssertNil(fixture.model.account)
        XCTAssertEqual(fixture.model.owner, guestOwner)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        let saved = try await fixture.store.load(id: retained.id, owner: guestOwner)
        XCTAssertEqual(saved, retained)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 0)
    }

    @MainActor
    func testGuestCannotSaveRemoveDiscoverChooseSendOrRetryAnyModel() async throws {
        TestURLProtocol.install { _ in
            XCTFail("Guest operations must fail before all HTTP transport")
            throw URLError(.unsupportedURL)
        }
        let fixture = try await makeModel()
        let custom = customModel()
        let beforeCredentials = fixture.credentials.storedEntries
        XCTAssertTrue(fixture.model.requiresAuthentication)
        XCTAssertFalse(fixture.model.isAuthenticated)
        XCTAssertFalse(fixture.model.canUseAccount)
        XCTAssertEqual(fixture.model.sheet, .login)
        XCTAssertTrue(fixture.model.models.isEmpty)
        XCTAssertThrowsError(try fixture.model.saveCustomModel(custom, apiKey: "unused-key-fixture")) {
            XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true)
        }
        XCTAssertThrowsError(try fixture.model.saveProviderModels(providerID: "custom", baseURL: custom.baseURL, modelIDs: [custom.model], apiKey: "unused-key-fixture")) {
            XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true)
        }
        XCTAssertThrowsError(try fixture.model.removeCustomModel(custom)) {
            XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true)
        }
        do {
            _ = try await fixture.model.fetchModelIDs(custom, apiKey: "unused-key-fixture")
            XCTFail("Guest discovery must require a verified Covey session")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        await fixture.model.chooseModel(custom.option)
        XCTAssertNil(fixture.model.selectedModelID)
        fixture.model.draft = "不应发送"
        XCTAssertFalse(fixture.model.canSend)
        XCTAssertFalse(fixture.model.canRetry)
        fixture.model.sendDraft()
        fixture.model.retryLastMessage()
        XCTAssertNil(fixture.model.conversation)
        XCTAssertFalse(fixture.model.isGenerating)
        XCTAssertFalse(fixture.model.hasCredential(for: custom))
        XCTAssertTrue(fixture.model.customModels.isEmpty)
        XCTAssertEqual(fixture.credentials.storedEntries, beforeCredentials)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    @MainActor
    func testLegacyGuestHistoryRemainsOnDiskButCannotBeReadRenamedDeletedOrCleared() async throws {
        TestURLProtocol.install { _ in XCTFail("Guest history must stay offline"); throw URLError(.unsupportedURL) }
        let fixture = try await makeModel()
        let retained = Conversation(owner: fixture.model.owner, title: "旧访客记录", modelID: "custom-legacy")
        try await fixture.store.save(retained)
        await fixture.model.loadHistory(reset: true)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        await fixture.model.searchHistory("旧访客")
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        await fixture.model.openConversation(retained.id)
        XCTAssertNil(fixture.model.conversation)
        await fixture.model.renameConversation(retained.id, title: "不允许改名")
        var saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        await fixture.model.deleteConversation(retained.id)
        saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        await fixture.model.clearHistory()
        saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        await fixture.model.retryStorage()
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)
    }

    @MainActor
    func testCachedProfileIsNotAuthenticationUntilMeCompletesAndLocalContextThenRestores() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "cached-model-key-fixture")
        let retained = Conversation(owner: fixture.model.owner, title: "已缓存账号历史", modelID: custom.id)
        try await fixture.store.save(retained)
        TestURLProtocol.install { request in
            var response = try XCTUnwrap(fixtureAccountResponse(request))
            if request.url?.path == "/auth/me" { response.delayNanoseconds = 200_000_000 }
            return response
        }
        let reopened = reopen(fixture)
        let bootstrap = Task { await reopened.bootstrap() }
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/auth/me" } }
        XCTAssertEqual(reopened.account?.id, 42)
        XCTAssertFalse(reopened.sessionVerified)
        XCTAssertFalse(reopened.isAuthenticated)
        XCTAssertFalse(reopened.canUseAccount)
        XCTAssertTrue(reopened.models.isEmpty)
        XCTAssertTrue(reopened.summaries.isEmpty)
        reopened.draft = "缓存身份不能发送"
        XCTAssertFalse(reopened.canSend)
        reopened.sendDraft()
        XCTAssertNil(reopened.conversation)
        XCTAssertThrowsError(try reopened.saveCustomModel(custom, apiKey: "unused-key-fixture"))
        do {
            _ = try await reopened.fetchModelIDs(custom, apiKey: "unused-key-fixture")
            XCTFail("Cached identity must not authorize provider discovery before me")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        await bootstrap.value
        XCTAssertTrue(reopened.isAuthenticated)
        XCTAssertEqual(reopened.customModels.map(\.id), [custom.id])
        XCTAssertEqual(reopened.summaries.map(\.id), [retained.id])
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        XCTAssertEqual(TestURLProtocol.requests.map { $0.url?.path }, ["/auth/me", "/tochat/quota"])
    }

    @MainActor
    func testPersistedLoginOpensChatBeforeSlowModelCatalogCompletes() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "restore-model-key-fixture")
        let retained = Conversation(owner: fixture.model.owner, title: "启动直接恢复", modelID: custom.id)
        try await fixture.store.save(retained)
        TestURLProtocol.install { request in
            var response = try XCTUnwrap(fixtureAccountResponse(request))
            if request.url?.path == "/tochat/quota" { response.delayNanoseconds = 400_000_000 }
            return response
        }
        let reopened = reopen(fixture)
        let startup = Task { await reopened.bootstrap() }
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/tochat/quota" } }
        XCTAssertTrue(reopened.isAuthenticated)
        XCTAssertFalse(reopened.isBootstrapping, "A slow model directory must not keep a valid saved login on the launch screen")
        XCTAssertFalse(reopened.requiresAuthentication)
        XCTAssertNil(reopened.sheet)
        XCTAssertTrue(reopened.isRefreshingModels)
        XCTAssertEqual(reopened.customModels.map(\.id), [custom.id])
        XCTAssertEqual(reopened.summaries.map(\.id), [retained.id])
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/auth/me" }.count, 1)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/auth/login" })
        await startup.value
        XCTAssertFalse(reopened.isRefreshingModels)
        XCTAssertTrue(reopened.isAuthenticated)
    }

    @MainActor
    func testRegenerationKeepsEarlierAnswersAndLaterTurnsAndOnlySelectedVersionsEnterContext() async throws {
        TestURLProtocol.installAccountResponses { request in
            let number = TestURLProtocol.inferenceRequests.count
            if number == 3 {
                let body = try fixtureRequestBody(request)
                let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
                XCTAssertFalse(rows.contains { ($0["content"] as? String) == "后续问题" })
            }
            if number == 4 {
                let body = try fixtureRequestBody(request)
                let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
                let answers = rows.filter { $0["role"] as? String == "assistant" }.compactMap { $0["content"] as? String }
                XCTAssertTrue(answers.contains("第一版正文")); XCTAssertFalse(answers.contains("重生成正文"))
                XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self).contains("replyVersions"))
            }
            let text = ["第一版正文", "后续正文", "重生成正文", "最终正文"][min(3, number - 1)]
            return .stream([try fixtureDelta(text: text, finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel(); try fixture.model.saveCustomModel(custom, apiKey: "variant-key")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "最初问题"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let firstReply = try XCTUnwrap(fixture.model.conversation?.messages.last?.id)
        fixture.model.draft = "后续问题"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        fixture.model.regenerateReply(firstReply)
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.count, 4)
        XCTAssertEqual(fixture.model.conversation?.messages[1].text, "重生成正文")
        XCTAssertEqual(fixture.model.conversation?.messages[1].replyVersionCount, 2)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "后续正文")
        await fixture.model.selectReplyVersion(messageID: firstReply, index: 0)
        let selected = try XCTUnwrap(fixture.model.conversation)
        XCTAssertEqual(selected.messages[1].text, "第一版正文")
        let stored = try await fixture.store.load(id: selected.id, owner: selected.owner)
        XCTAssertEqual(stored, selected)
        fixture.model.draft = "再问一个问题"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
    }

    @MainActor
    func testFeedbackIsActuallySubmittedAndRemainsBoundToItsAnswerVersion() async throws {
        TestURLProtocol.installAccountResponses { request in
            if request.url?.path == "/tochat/feedback" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixtureSessionToken)
                let body = try fixtureRequestBody(request)
                XCTAssertNil(body["user_id"])
                return try .json(["ok": true, "id": UUID().uuidString, "rating": body["rating"]!])
            }
            return .stream([try fixtureDelta(text: "回答正文", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel(); try fixture.model.saveCustomModel(custom, apiKey: "feedback-model-key")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "需要反馈的问题"; fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let id = try XCTUnwrap(fixture.model.conversation?.messages.last?.id)
        try await fixture.model.submitReplyFeedback(messageID: id, rating: 1)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.feedback?.rating, 1)
        fixture.model.regenerateReply(id)
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        try await fixture.model.submitReplyFeedback(messageID: id, rating: -1, reasons: [.inaccurate], comment: "需要更准确的依据")
        XCTAssertEqual(fixture.model.conversation?.messages.last?.feedback?.rating, -1)
        await fixture.model.selectReplyVersion(messageID: id, index: 0)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.feedback?.rating, 1)
        let posts = TestURLProtocol.requests.filter { $0.url?.path == "/tochat/feedback" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertNotEqual(try fixtureRequestBody(posts[0])["version_id"] as? String, try fixtureRequestBody(posts[1])["version_id"] as? String)
    }

    @MainActor
    func testCustomModelReceivesIndependentDeepSeekSearchWithoutChangingStoredUserText() async throws {
        TestURLProtocol.installAccountResponses { request in
            if request.url?.path == "/v1/tools/search" {
                XCTAssertEqual(request.url?.host, "api.deepseek.com")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + fixtureDeepSeekKey)
                return try .json(["results": [["title": "资料", "url": "https://example.com/fact", "summary": "检索事实"]]])
            }
            let body = try fixtureRequestBody(request)
            XCTAssertEqual(request.url?.host, "custom.fixture.invalid")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer custom-search-key")
            let rows = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(rows.first?["content"] as? String, CoveyPrompt.render(providedSearchResults: true))
            XCTAssertTrue((rows.last?["content"] as? String)?.contains("https://example.com/fact") == true)
            XCTAssertNil(body["tools"])
            return .stream([try fixtureDelta(text: "结合资料的回答", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "custom-search-key")
        await fixture.model.chooseModel(custom.option)
        await fixture.model.setWebSearchEnabled(true)
        fixture.model.draft = "查证一个事实"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.first?.text, "查证一个事实")
        XCTAssertEqual(fixture.model.conversation?.messages.last?.citations?.first?.url, "https://example.com/fact")
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .complete)
    }

    @MainActor
    func testMainlandConsentGatesAccountRequestsAndKeepsTheLocalAccountScope() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let saved = try fixture.credentials.string(for: fixtureSessionKey())
        fixture.preferences.serviceURL = CoveyServiceEdition.defaultOrigin
        try fixture.credentials.set(saved, for: fixtureSessionKey(serviceURL: CoveyServiceEdition.defaultOrigin))
        TestURLProtocol.install { request in
            if request.url?.path.hasSuffix("/geo") == true {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["country": "CN", "regionalRouting": false])
            }
            if request.url?.query == "tora_startup=1" { throw URLError(.timedOut) }
            if request.url?.path == "/app-api/health" { throw URLError(.cannotConnectToHost) }
            XCTAssertEqual(request.url?.host, "api.cogniticteam.com.cn")
            if request.url?.path == "/health" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["status": "ok", "service": "tora-auth"])
            }
            if request.url?.path == "/mobile/official-models" {
                let rows = ["deepseek-v4-pro", "gpt-6.2-sol"].map { id in
                    ["id": id, "name": id, "efforts": ["high"], "enabled": true, "allowed": true, "modes": ["chat"]] as [String: Any]
                }
                return try .json(["models": rows])
            }
            return try XCTUnwrap(fixtureAccountResponse(request))
        }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        XCTAssertEqual(model.regionConsentPage, .cloudflareNotice)
        XCTAssertThrowsError(try model.authenticationService())

        await model.continueRegionConsent(.cloudflareNotice)
        XCTAssertEqual(model.regionConsentPage, .mainlandTransfer)
        XCTAssertFalse(model.canUseAccount)
        await model.continueRegionConsent(.mainlandTransfer)
        XCTAssertEqual(model.regionConsentPage, .globalTransfer)
        XCTAssertFalse(model.requiresAuthentication)
        XCTAssertThrowsError(try model.authenticationService())
        let requested = Set(TestURLProtocol.requests.compactMap { $0.url?.path })
        XCTAssertTrue(requested.isSubset(of: ["/geo", "/cn/geo", "/app-api/auth/check", "/auth/check", "/app-api/health", "/health"]))
        XCTAssertTrue(requested.contains("/health"))

        await model.continueRegionConsent(.globalTransfer)
        XCTAssertTrue(model.canUseAccount)
        XCTAssertNil(model.regionConsentPage)
        XCTAssertEqual(model.activeServiceURL, CoveyServiceEdition.china.origin)
        XCTAssertEqual(model.serviceEdition, .china)
        XCTAssertTrue(model.isSpecialEdition)
        XCTAssertTrue(OfficialChatPolicy.allowedIDs(for: .global).contains(OfficialChatPolicy.deepSeekProID))
        XCTAssertEqual(model.models.map(\.model), [OfficialChatPolicy.modelID])
        XCTAssertEqual(model.composerThinkingSteps.map(\.effort), [nil, "low", "high", "max"])
        await model.chooseComposerThinking(try XCTUnwrap(model.composerThinkingSteps.first))
        XCTAssertFalse(model.thinkingEnabled)
        XCTAssertNil(model.reasoningEffort)
        XCTAssertFalse(model.models.contains { $0.model == "gpt-6.2-sol" })
        XCTAssertTrue(model.owner.hasPrefix(CoveyServiceEdition.defaultOrigin + "|"))
        XCTAssertFalse(fixture.preferences.hidesCloudflareNotice)

        await model.refreshAccount()
        XCTAssertNil(model.regionConsentPage)
        let reopened = reopen(fixture, regionalRouting: true)
        await reopened.bootstrap()
        XCTAssertEqual(reopened.regionConsentPage, .cloudflareNotice)
        await reopened.continueRegionConsent(.cloudflareNotice, hideCloudflareNotice: true)
        XCTAssertNil(reopened.regionConsentPage, "Previously accepted agreements do not reappear")
        XCTAssertTrue(reopened.canUseAccount)

        let silent = reopen(fixture, regionalRouting: true)
        await silent.bootstrap()
        XCTAssertNil(silent.regionConsentPage)
        XCTAssertTrue(silent.canUseAccount)
    }

    @MainActor
    func testRejectingGlobalTransferKeepsTheAppLockedUntilRelaunch() async throws {
        let fixture = try await makeModel()
        TestURLProtocol.install { _ in try .json(["country": "US"]) }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        XCTAssertEqual(model.regionConsentPage, .globalTransfer)
        let startupRequests = TestURLProtocol.requests.count
        XCTAssertGreaterThan(startupRequests, 0)
        model.declineRegionConsent()
        XCTAssertEqual(model.regionConsentPage, .declined)
        await model.bootstrap()
        await model.continueRegionConsent(.globalTransfer)
        XCTAssertEqual(model.regionConsentPage, .declined)
        XCTAssertFalse(fixture.preferences.acceptedGlobalTransfer)
        XCTAssertEqual(TestURLProtocol.requests.count, startupRequests)
        XCTAssertTrue(TestURLProtocol.requests.allSatisfy { $0.url?.path.hasSuffix("/geo") == true || $0.url?.query == "tora_startup=1" })
        let reopened = reopen(fixture, regionalRouting: true)
        await reopened.bootstrap()
        XCTAssertEqual(reopened.regionConsentPage, .globalTransfer)
    }

    @MainActor
    func testUnverifiedStartupKeepsSavedSessionLockedUntilRelaunch() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let model = reopen(fixture, regionalRouting: true)
        TestURLProtocol.install { _ in try .json(["country": NSNull()], status: 503) }
        await model.bootstrap()

        XCTAssertTrue(model.networkRegionUnverified)
        XCTAssertFalse(model.canUseAccount)
        XCTAssertThrowsError(try model.authenticationService())
        XCTAssertNotNil(try fixture.credentials.string(for: fixtureSessionKey()))
        let hosts = TestURLProtocol.requests.map { $0.url?.host }
        XCTAssertEqual(Set(hosts), ["api.cogniticteam.com", "cogniticteam.com.cn", "api.cogniticteam.com.cn", "api-global.cogniticteam.com", "geo.ohfun.online"])

        TestURLProtocol.install { request in
            if request.url?.query == "tora_startup=1" { return try .json(["country": "ZZ"]) }
            if request.url?.path.hasSuffix("/geo") == true {
                let country = request.url?.host == "geo.ohfun.online" ? "SG" : "ZZ"
                return try .json(["country": country])
            }
            return try XCTUnwrap(fixtureAccountResponse(request))
        }
        await model.bootstrap()
        await model.refreshAccount()
        XCTAssertTrue(model.networkRegionUnverified)
        XCTAssertTrue(TestURLProtocol.requests.isEmpty)

        let reopened = reopen(fixture, regionalRouting: true)
        await reopened.bootstrap()
        XCTAssertFalse(reopened.networkRegionUnverified)
        XCTAssertTrue(reopened.canUseAccount)
    }

    func testRegionUsesTheFastestValidLocationAcrossAllOrigins() async throws {
        TestURLProtocol.install { request in
            let host = request.url?.host
            if host == "api.cogniticteam.com" { return try .json(["country": "ZZ"]) }
            let fastest = host == "api-global.cogniticteam.com" && request.url?.path == "/geo"
            var response = try HTTPFixture.json(["country": fastest ? "SG" : "CN"])
            response.delayNanoseconds = fastest ? 60_000_000 : 500_000_000
            return response
        }
        let location = await CoveyServiceEdition.location(client: TestURLProtocol.client())
        XCTAssertEqual(location?.country, "SG")
    }

    @MainActor
    func testChinaStartupReusesTheVerifiedPostRouteEvenIfGeoGetTimesOut() async throws {
        let fixture = try await makeModel()
        fixture.preferences.serviceURL = CoveyServiceEdition.defaultOrigin
        fixture.preferences.hidesCloudflareNotice = true
        fixture.preferences.acceptedMainlandTransfer = true
        fixture.preferences.acceptedGlobalTransfer = true
        TestURLProtocol.install { request in
            if request.url?.path.hasSuffix("/geo") == true {
                var overseas = try HTTPFixture.json(["country": "ZZ"])
                overseas.delayNanoseconds = 2_000_000_000
                return overseas
            }
            if request.url?.query == "tora_startup=1" {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                if request.url?.host == "api.cogniticteam.com.cn" { return try .json(["country": "CN"]) }
                throw URLError(.timedOut)
            }
            throw URLError(.unsupportedURL)
        }
        let model = reopen(fixture, regionalRouting: true)
        let start = ContinuousClock.now
        await model.bootstrap()
        XCTAssertLessThan(start.duration(to: .now), .seconds(1), "The Cloudflare route must not wait for the overseas lookup")
        XCTAssertEqual(model.serviceEdition, .china)
        XCTAssertEqual(try model.authenticationService().baseURL.absoluteString, CoveyServiceEdition.china.origin)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path.hasSuffix("/health") == true })
    }

    @MainActor
    func testChinaStartupRestoresSavedSessionOnTheAlternateRoute() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let origin = CoveyServiceEdition.defaultOrigin
        fixture.preferences.serviceURL = origin
        try fixture.credentials.set(fixture.credentials.string(for: fixtureSessionKey()), for: fixtureSessionKey(serviceURL: origin))
        fixture.preferences.hidesCloudflareNotice = true
        fixture.preferences.acceptedMainlandTransfer = true
        fixture.preferences.acceptedGlobalTransfer = true
        TestURLProtocol.install { request in
            if request.url?.query == "tora_startup=1" {
                return try .json(["country": request.url?.host == "cogniticteam.com.cn" ? "CN" : "ZZ"])
            }
            switch request.url?.path {
            case "/geo", "/cn/geo": throw URLError(.timedOut)
            case "/app-api/auth/me": throw URLError(.networkConnectionLost)
            case "/health": return try .json(["status": "ok", "service": "tora-auth"])
            case "/cn/health": throw URLError(.timedOut)
            case "/mobile/official-models": return try .json(["models": []])
            default: return try XCTUnwrap(fixtureAccountResponse(request))
            }
        }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        XCTAssertTrue(model.canUseAccount)
        XCTAssertEqual(model.activeServiceURL, CoveyServiceEdition.china.origin)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path.hasSuffix("/auth/me") == true }.map { $0.url?.host },
                       ["cogniticteam.com.cn", "api.cogniticteam.com.cn"])
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path.hasSuffix("/auth/login") == true })
    }

    @MainActor
    func testChinaStartupUsesBackupWhenTheCloudflareLoginRouteIsUnavailable() async throws {
        let fixture = try await makeModel()
        fixture.preferences.serviceURL = CoveyServiceEdition.defaultOrigin
        fixture.preferences.hidesCloudflareNotice = true
        fixture.preferences.acceptedMainlandTransfer = true
        fixture.preferences.acceptedGlobalTransfer = true
        TestURLProtocol.install { request in
            switch request.url?.path {
            case "/geo", "/cn/geo": return try .json(["country": "CN"])
            case "/app-api/health", "/health": throw URLError(.cannotConnectToHost)
            case "/cn/health":
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try .json(["status": "ok", "service": "tora-auth"])
            case "/cn/auth/login": return try .json(["token": fixtureSessionToken])
            case "/cn/auth/me": return try .json(["id": 42, "email": "test@fixture.invalid"])
            case "/cn/tochat/quota", "/cn/mobile/official-models": return try .json(["models": []])
            default: throw URLError(.unsupportedURL)
            }
        }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        XCTAssertEqual(model.activeServiceURL, CoveyServiceEdition.chinaBackupBase)
        XCTAssertEqual(model.serviceEdition, .china)
        let service = try model.authenticationService()
        let session = try await service.signIn(account: "test", password: "fixture")
        try await model.acceptSession(session, from: service.baseURL)
        XCTAssertTrue(model.canUseAccount)
        XCTAssertTrue(model.owner.hasPrefix(CoveyServiceEdition.defaultOrigin + "|"))
    }

    @MainActor
    func testChinaLoginConnectionFailureSwitchesWithoutReplayingTheLogin() async throws {
        let fixture = try await makeModel()
        fixture.preferences.serviceURL = CoveyServiceEdition.defaultOrigin
        fixture.preferences.hidesCloudflareNotice = true
        fixture.preferences.acceptedMainlandTransfer = true
        fixture.preferences.acceptedGlobalTransfer = true
        TestURLProtocol.install { request in
            if request.url?.path.hasSuffix("/geo") == true { throw URLError(.timedOut) }
            if request.url?.query == "tora_startup=1" {
                return try .json(["country": request.url?.host == "cogniticteam.com.cn" ? "CN" : "ZZ"])
            }
            if request.url?.path == "/app-api/auth/login" { throw URLError(.timedOut) }
            if request.url?.path == "/health" || request.url?.path == "/app-api/health" {
                return try .json(["status": "ok", "service": "tora-auth"])
            }
            throw URLError(.unsupportedURL)
        }
        let model = reopen(fixture, regionalRouting: true)
        await model.bootstrap()
        let geoProbes = TestURLProtocol.requests.filter { $0.url?.path.hasSuffix("/geo") == true || $0.url?.query == "tora_startup=1" }.count
        let failedCredential = await model.recoverChinaLoginRoute(after: ChatError.http(401, nil, "invalid credentials"))
        XCTAssertFalse(failedCredential)
        let service = try model.authenticationService()
        do {
            _ = try await service.signIn(account: "test", password: "fixture")
            XCTFail("Expected network failure")
        } catch {
            let recovered = await model.recoverChinaLoginRoute(after: error)
            XCTAssertTrue(recovered)
        }
        XCTAssertEqual(model.activeServiceURL, CoveyServiceEdition.china.origin)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path.hasSuffix("/auth/login") == true }.count, 1)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path.hasSuffix("/geo") == true || $0.url?.query == "tora_startup=1" }.count, geoProbes)
    }

    @MainActor
    func testRegionIsCheckedOnceAtStartupAndStaysFixedThroughAccountRefresh() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        TestURLProtocol.install { request in
            if request.url?.query == "tora_startup=1" || request.url?.path.hasSuffix("/geo") == true {
                var response = try HTTPFixture.json(["country": "SG"])
                response.delayNanoseconds = 150_000_000
                return response
            }
            return try XCTUnwrap(fixtureAccountResponse(request))
        }
        let model = reopen(fixture, regionalRouting: true)
        async let first: Void = model.bootstrap()
        async let second: Void = model.bootstrap()
        _ = await (first, second)
        let locationURLs = TestURLProtocol.requests.compactMap(\.url)
            .filter { $0.path.hasSuffix("/geo") || $0.query == "tora_startup=1" }
        XCTAssertEqual(locationURLs.count, 6)
        XCTAssertEqual(Set(locationURLs).count, locationURLs.count)
        XCTAssertTrue(model.canUseAccount)

        TestURLProtocol.install { request in
            if request.url?.query == "tora_startup=1" { return try .json(["country": "ZZ"]) }
            if request.url?.path.hasSuffix("/geo") == true { return try .json(["country": "CN"]) }
            return try XCTUnwrap(fixtureAccountResponse(request))
        }
        await model.refreshAccount()
        await model.bootstrap()
        XCTAssertTrue(model.canUseAccount)
        XCTAssertNil(model.regionConsentPage)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path.hasSuffix("/geo") == true })

        let reopened = reopen(fixture, regionalRouting: true)
        await reopened.bootstrap()
        XCTAssertEqual(reopened.regionConsentPage, .cloudflareNotice)
        XCTAssertFalse(reopened.canUseAccount)
    }

    @MainActor
    func testAIConsentPromptsAgainAfterDeclineAndAfterRevocationInSettings() async throws {
        TestURLProtocol.installAccountResponses { _ in
            .stream([try fixtureDelta(text: "测试应答", finish: "stop"), "[DONE]"])
        }
        let fixture = try await makeModel(verifiedSession: true, actualAIConsent: true)
        let model = fixture.model
        XCTAssertNil(model.aiDataDisclosure)
        model.draft = "个人测试草稿"
        model.sendDraft()
        let first = try XCTUnwrap(model.aiDataDisclosure)
        XCTAssertEqual(first.presentation, .action)
        XCTAssertEqual(Set(first.recipients.map(\.id)), ["deepseek.moderation", "deepseek.chat"])
        XCTAssertNil(model.conversation)
        XCTAssertEqual(model.draft, "个人测试草稿")
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/mobile/moderation" })

        model.resolveAIDataDisclosure(first.id, allowed: false)
        model.sendDraft()
        let second = try XCTUnwrap(model.aiDataDisclosure)
        XCTAssertNotEqual(second.id, first.id)
        model.resolveAIDataDisclosure(second.id, allowed: false)
        XCTAssertEqual(model.draft, "个人测试草稿")
        let reopened = reopen(fixture, actualAIConsent: true)
        await reopened.bootstrap()
        XCTAssertTrue(reopened.canUseAccount)
        XCTAssertNil(reopened.aiDataDisclosure)
        XCTAssertNil(reopened.beginVoiceInput())
        XCTAssertEqual(reopened.aiDataDisclosure?.recipients.map(\.id), ["deepseek.speech-input"])
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/mobile/moderation" })

        model.reviewAIDataSharingInSettings()
        let review = try XCTUnwrap(model.aiDataDisclosure)
        XCTAssertEqual(review.presentation, .settings)
        model.resolveAIDataDisclosure(review.id, allowed: true)
        XCTAssertEqual(fixture.preferences.aiDataConsents(owner: model.owner), Set(review.recipients.map(\.id)))
        XCTAssertNotNil(model.beginVoiceInput())
        model.cancelVoiceInput()
        model.sendDraft()
        try await fixtureWaitUntil { model.conversation?.messages.last?.status == .complete }
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertNil(model.aiDataDisclosure)

        let custom = customModel()
        try model.saveCustomModel(custom, apiKey: "custom-consent-fixture")
        await model.chooseModel(custom.option)
        model.draft = "新增服务的草稿"
        model.sendDraft()
        let newService = try XCTUnwrap(model.aiDataDisclosure)
        XCTAssertEqual(newService.presentation, .action)
        XCTAssertEqual(newService.recipients.map(\.id), [AIDataDisclosure.Recipient.custom(custom.baseURL).id])
        XCTAssertTrue(newService.message.contains("custom.fixture.invalid"))
        XCTAssertEqual(model.draft, "新增服务的草稿")
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)

        model.resolveAIDataDisclosure(newService.id, allowed: false)
        model.reviewAIDataSharingInSettings()
        let management = try XCTUnwrap(model.aiDataDisclosure)
        let revision = model.aiDataAuthorizationRevision
        model.resolveAIDataDisclosure(management.id, allowed: false)
        XCTAssertNotEqual(model.aiDataAuthorizationRevision, revision)
        model.draft = "再次测试"
        model.sendDraft()
        XCTAssertEqual(model.aiDataDisclosure?.presentation, .action)
        XCTAssertEqual(model.draft, "再次测试")
        XCTAssertTrue(fixture.preferences.aiDataConsents(owner: model.owner).isEmpty)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testConsentSettingsListServicesAvailableInTheCurrentEdition() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let base = CoveyServiceEdition.defaultOrigin
        let storedSession = try XCTUnwrap(fixture.credentials.string(for: fixtureSessionKey()))
        try fixture.credentials.set(storedSession, for: fixtureSessionKey(serviceURL: base))
        fixture.preferences.serviceURL = base
        fixture.preferences.hidesCloudflareNotice = true
        fixture.preferences.acceptedMainlandTransfer = true
        fixture.preferences.acceptedGlobalTransfer = true
        let owner = base + "|account:42"
        let firstCustom = customModel()
        var sameService = customModel()
        sameService.name = "第二个模型"
        try fixture.preferences.saveModels([firstCustom, sameService], owner: owner)
        let customRecipient = AIDataDisclosure.Recipient.custom(firstCustom.baseURL)

        for country in ["CN", "SG"] {
            TestURLProtocol.install { request in
                if request.url?.query == "tora_startup=1" { return try .json(["country": country]) }
                if request.url?.path.hasSuffix("/geo") == true { return try .json(["country": country]) }
                if request.url?.path.hasSuffix("/health") == true { return try .json(["status": "ok", "service": "tora-auth"]) }
                if request.url?.path.hasSuffix("/mobile/official-models") == true { return try .json(["models": []]) }
                var canonical = request
                if let url = request.url, url.path.hasPrefix("/app-api/") {
                    var components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
                    components.path = String(url.path.dropFirst("/app-api".count))
                    canonical.url = components.url
                }
                return try XCTUnwrap(fixtureAccountResponse(canonical))
            }
            let model = reopen(fixture, regionalRouting: true, actualAIConsent: true)
            await model.bootstrap()
            XCTAssertNil(model.aiDataDisclosure)
            model.reviewAIDataSharingInSettings()
            let disclosure = try XCTUnwrap(model.aiDataDisclosure)
            XCTAssertEqual(disclosure.presentation, .settings)
            let recipients = disclosure.recipients.map(\.id)
            XCTAssertEqual(recipients.contains("openai.official-api"), country == "SG")
            XCTAssertEqual(recipients.contains("apple.private-cloud"), country == "SG")
            XCTAssertEqual(recipients.filter { $0 == customRecipient.id }.count, country == "SG" ? 1 : 0)
            XCTAssertTrue(recipients.contains("deepseek.speech-input"))
            XCTAssertTrue(recipients.contains("deepseek.speech-output"))
            XCTAssertFalse(recipients.contains { $0.hasSuffix(".live-voice") })
            model.resolveAIDataDisclosure(disclosure.id, allowed: true)

            let restored = reopen(fixture, regionalRouting: true, actualAIConsent: true)
            await restored.bootstrap()
            XCTAssertNil(restored.aiDataDisclosure)
        }
    }

    @MainActor
    func testTransientAccountRefreshKeepsAnAlreadyVerifiedSession() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let models = fixture.model.officialModels
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/me")
            return try .json(["detail": "temporarily unavailable"], status: 503)
        }
        await fixture.model.refreshAccount()
        XCTAssertTrue(fixture.model.sessionVerified)
        XCTAssertTrue(fixture.model.canUseAccount)
        XCTAssertEqual(fixture.model.officialModels, models)
        XCTAssertNotNil(try fixture.credentials.string(for: fixtureSessionKey()))
    }

    @MainActor
    func testUnavailableMeBlocksFreshRestoredSessionWithoutDeletingDataAndCanRecover() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "部分内容")]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "retained-model-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "失败后不应自动重发"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        let retained = try XCTUnwrap(fixture.model.conversation)
        let savedModels = fixture.model.customModels
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/me")
            return try .json(["detail": "fixture identity service unavailable"], status: 503)
        }
        let restoredSession = reopen(fixture)
        await restoredSession.bootstrap()
        XCTAssertEqual(restoredSession.account?.id, 42)
        XCTAssertFalse(restoredSession.sessionVerified)
        XCTAssertFalse(restoredSession.canUseAccount)
        XCTAssertFalse(restoredSession.canRetry)
        XCTAssertTrue(restoredSession.models.isEmpty)
        restoredSession.draft = "不应发送"
        restoredSession.sendDraft()
        restoredSession.retryLastMessage()
        XCTAssertThrowsError(try restoredSession.removeCustomModel(XCTUnwrap(savedModels.first)))
        XCTAssertThrowsError(try restoredSession.saveCustomModel(custom, apiKey: "unused-key-fixture"))
        do {
            _ = try await restoredSession.fetchModelIDs(custom, apiKey: "")
            XCTFail("An unverified account must not probe upstream models")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        await restoredSession.renameConversation(retained.id, title: "不允许改名")
        await restoredSession.deleteConversation(retained.id)
        await restoredSession.clearHistory()
        let saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        XCTAssertEqual(try fixture.preferences.models(owner: retained.owner), savedModels)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)

        TestURLProtocol.installAccountResponses()
        await restoredSession.refreshAccount()
        XCTAssertTrue(restoredSession.isAuthenticated)
        XCTAssertEqual(restoredSession.customModels, savedModels)
        await restoredSession.openConversation(retained.id)
        XCTAssertEqual(restoredSession.conversation, retained)
        XCTAssertTrue(restoredSession.canRetry)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testCatalog503DoesNotDiscardAnIdentityVerifiedByMeOrDisableCustomChat() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "catalog-outage-key-fixture")
        await fixture.model.chooseModel(custom.option)
        let retained = Conversation(owner: fixture.model.owner, title: "目录故障仍保留历史", modelID: custom.id)
        try await fixture.store.save(retained)
        TestURLProtocol.install { request in
            if request.url?.path == "/auth/me" { return try XCTUnwrap(fixtureAccountResponse(request)) }
            if request.url?.path == "/tochat/quota" { return try .json(["detail": "fixture catalog unavailable"], status: 503) }
            XCTAssertEqual(request.url?.host, "custom.fixture.invalid")
            return .stream([try fixtureDelta(text: "目录失败不影响自定义聊天", finish: "stop"), "[DONE]"])
        }
        let reopened = reopen(fixture)
        await reopened.bootstrap()
        XCTAssertTrue(reopened.sessionVerified)
        XCTAssertTrue(reopened.isAuthenticated)
        XCTAssertTrue(reopened.canUseAccount)
        XCTAssertEqual(reopened.account?.id, 42)
        XCTAssertTrue(reopened.officialModels.isEmpty)
        XCTAssertEqual(reopened.customModels.map(\.id), [custom.id])
        XCTAssertEqual(reopened.summaries.map(\.id), [retained.id])
        await reopened.chooseModel(custom.option)
        reopened.draft = "目录故障时的消息"
        XCTAssertTrue(reopened.canSend)
        reopened.sendDraft()
        try await fixtureWaitUntil { !reopened.isGenerating }
        XCTAssertEqual(reopened.conversation?.messages.last?.text, "目录失败不影响自定义聊天")
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testUnauthorizedMeOrCatalogExpiresSessionAndRestoresLoginWithoutDeletingHistory() async throws {
        for unauthorizedPath in ["/auth/me", "/tochat/quota"] {
            TestURLProtocol.installAccountResponses()
            let fixture = try await makeModel(verifiedSession: true)
            let previousOwner = fixture.model.owner
            let retained = Conversation(owner: previousOwner, title: "401 后仍保留", modelID: "official-deepseek-flash")
            try await fixture.store.save(retained)
            TestURLProtocol.install { request in
                if request.url?.path == unauthorizedPath {
                    return try .json(["detail": "fixture unauthorized"], status: 401)
                }
                return try XCTUnwrap(fixtureAccountResponse(request))
            }
            await fixture.model.refreshAccount()
            XCTAssertFalse(fixture.model.isAuthenticated)
            XCTAssertFalse(fixture.model.sessionVerified)
            XCTAssertFalse(fixture.model.canUseAccount)
            XCTAssertNil(fixture.model.account)
            XCTAssertEqual(fixture.model.sheet, .login)
            XCTAssertTrue(fixture.model.models.isEmpty)
            XCTAssertTrue(fixture.model.summaries.isEmpty)
            XCTAssertNil(try fixture.credentials.string(for: fixtureSessionKey()))
            let saved = try await fixture.store.load(id: retained.id, owner: previousOwner)
            XCTAssertEqual(saved, retained)
            XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
            TestURLProtocol.installAccountResponses()
            try await authenticate(fixture)
            XCTAssertTrue(fixture.model.isAuthenticated)
            XCTAssertEqual(fixture.model.summaries.map(\.id), [retained.id])
        }
    }

    @MainActor
    func testOfficial401DoesNotReplayAndCanOnlyRetryAfterRealLoginReturns() async throws {
        TestURLProtocol.installAccountResponses(handleDirectAccess: false) { _ in try .json(["detail": "fixture expired session"], status: 401) }
        let fixture = try await makeModel(verifiedSession: true)
        let previousOwner = fixture.model.owner
        fixture.model.draft = "官方过期消息"
        fixture.model.sendDraft()
        let id = try XCTUnwrap(fixture.model.conversation?.id)
        try await fixtureWaitUntil { !fixture.model.isGenerating && fixture.model.account == nil }
        XCTAssertFalse(fixture.model.canSend)
        XCTAssertFalse(fixture.model.canRetry)
        XCTAssertEqual(fixture.model.sheet, .login)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 0)
        let saved = try await fixture.store.load(id: id, owner: previousOwner)
        XCTAssertEqual(saved?.messages.last?.status, .failed)
        XCTAssertEqual(saved?.messages.first?.text, "官方过期消息")
        TestURLProtocol.installAccountResponses()
        try await authenticate(fixture)
        await fixture.model.openConversation(id)
        XCTAssertTrue(fixture.model.canRetry)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty, "Login and reopening may not automatically replay inference")
    }

    @MainActor
    func testChangedMeIdentityCannotExposeAnotherAccountPartition() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let retained = Conversation(owner: fixture.model.owner, title: "原账号数据", modelID: "official-deepseek-flash")
        try await fixture.store.save(retained)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/me")
            return try .json(["id": 43, "email": "other-person@fixture.invalid", "banned": false])
        }
        await fixture.model.refreshAccount()
        XCTAssertNil(fixture.model.account)
        XCTAssertFalse(fixture.model.isAuthenticated)
        XCTAssertEqual(fixture.model.sheet, .login)
        XCTAssertTrue(fixture.model.models.isEmpty)
        let saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    func testBannedAccountShowsSuspensionAndCancelReturnsToSignIn() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        fixture.model.showError()
        TestURLProtocol.install { request in
            switch request.url?.path {
            case "/auth/me": return try .json(["id": 42, "email": "person-42@fixture.invalid", "banned": true])
            case "/auth/logout": return try .json(["ok": true])
            default: return try .json([:], status: 404)
            }
        }
        await fixture.model.refreshAccount()
        let notice = try XCTUnwrap(fixture.model.errorNotice)
        XCTAssertTrue(notice.isAccountSuspension, "暂停提示替换普通错误")
        XCTAssertEqual(notice.title, "您的账户已被暂停")
        XCTAssertEqual(notice.dismissTitle, "取消")
        XCTAssertNil(notice.retry)
        XCTAssertTrue(notice.message?.contains("《AI 模型使用准则》") == true)
        XCTAssertTrue(notice.message?.contains(AppErrorNotice.appealEmail) == true)
        fixture.model.presentAccountSuspension()
        XCTAssertEqual(fixture.model.errorNotice?.id, notice.id, "不会重复弹出")
        fixture.model.dismissError(notice.id)
        try await fixtureWaitUntil { fixture.model.account == nil && fixture.model.sheet == .login }
        XCTAssertFalse(fixture.model.canUseAccount)
        XCTAssertNil(try fixture.credentials.string(for: fixtureSessionKey()))
        XCTAssertTrue(TestURLProtocol.requests.contains { $0.url?.path == "/auth/logout" })
    }

    @MainActor
    func testRequestsRejectedForABannedAccountShowSuspension() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        XCTAssertTrue(AppModel.isAccountBanned(ChatError.http(403, "ACCOUNT_BANNED", "账户已被封禁")))
        XCTAssertTrue(AppModel.isAccountBanned(ChatError.http(403, "account_banned", "")))
        XCTAssertFalse(AppModel.isAccountBanned(ChatError.http(403, "gateway_challenge", "")))
        XCTAssertFalse(AppModel.isAccountBanned(ChatError.http(401, "account_banned", "")))
        fixture.model.show(ChatError.http(403, "ACCOUNT_BANNED", "账户已被封禁"))
        XCTAssertEqual(fixture.model.errorNotice?.isAccountSuspension, true)
    }

    @MainActor
    func testAccountEventsTicketBuildsSecureSocketAddress() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/account/events-ticket")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "app")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fixtureSessionToken)")
            return try .json(["ticket": "app.fixture-ticket"])
        }
        let url = try await fixture.model.accountDataService().accountEventsURL()
        XCTAssertEqual(url.scheme, "wss")
        XCTAssertEqual(url.path, "/account/events")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, "app.fixture-ticket")
    }

    @MainActor
    func testBannedProfileCannotUseOfficialOrCustomModels() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "banned-owner-key-fixture")
        await fixture.model.chooseModel(custom.option)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/me")
            return try .json(["id": 42, "email": "person-42@fixture.invalid", "banned": true, "banReason": "fixture restriction"])
        }
        await fixture.model.refreshAccount()
        XCTAssertEqual(fixture.model.account?.banned, true)
        XCTAssertFalse(fixture.model.isAuthenticated)
        XCTAssertFalse(fixture.model.canUseAccount)
        XCTAssertTrue(fixture.model.models.isEmpty)
        fixture.model.draft = "被限制的账号不能发出"
        XCTAssertFalse(fixture.model.canSend)
        XCTAssertThrowsError(try fixture.model.saveCustomModel(custom, apiKey: "unused-key-fixture"))
        do {
            _ = try await fixture.model.fetchModelIDs(custom, apiKey: "")
            XCTFail("Banned accounts must not discover provider models")
        } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    func testSignOutKeychainFailureDoesNotPretendThatLocalCredentialsWereDeleted() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let saved = fixture.credentials.storedEntries
        fixture.credentials.rejectWrites = true
        await fixture.model.signOut()
        XCTAssertTrue(fixture.model.isAuthenticated)
        XCTAssertEqual(fixture.model.account?.id, 42)
        XCTAssertFalse(fixture.model.isSigningOut)
        XCTAssertEqual(fixture.credentials.storedEntries, saved)
        XCTAssertNotNil(fixture.model.errorNotice)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/auth/logout" })
    }

    @MainActor
    func testRemoteLogoutFailureStillLeavesLocalAccountSignedOutAndHistoryRetained() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        let retained = Conversation(owner: fixture.model.owner, title: "退出保留数据", modelID: "official-deepseek-flash")
        try await fixture.store.save(retained)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/auth/logout")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(fixtureSessionToken)")
            return try .json(["detail": "fixture logout unavailable"], status: 503)
        }
        await fixture.model.signOut()
        XCTAssertNil(fixture.model.account)
        XCTAssertFalse(fixture.model.canUseAccount)
        XCTAssertTrue(fixture.model.requiresAuthentication)
        XCTAssertTrue(fixture.model.models.isEmpty)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        XCTAssertNil(try fixture.credentials.string(for: fixtureSessionKey()))
        XCTAssertNotNil(fixture.model.errorNotice)
        let saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    func testLateCatalogCannotRestoreModelsAfterSignOut() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        TestURLProtocol.install { request in
            var response = try XCTUnwrap(fixtureAccountResponse(request))
            if request.url?.path == "/tochat/quota" { response.delayNanoseconds = 180_000_000 }
            return response
        }
        let refresh = Task { await fixture.model.refreshAccount() }
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/tochat/quota" } }
        await fixture.model.signOut()
        await refresh.value
        XCTAssertNil(fixture.model.account)
        XCTAssertFalse(fixture.model.sessionVerified)
        XCTAssertFalse(fixture.model.isRefreshingModels)
        XCTAssertTrue(fixture.model.officialModels.isEmpty)
        XCTAssertTrue(fixture.model.models.isEmpty)
        XCTAssertNil(fixture.model.selectedModelID)
        XCTAssertNil(try fixture.credentials.string(for: fixtureSessionKey()))
    }

    @MainActor
    func testLegacyImageWorkspaceOpensAsChatWithOriginalAttachments() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "回答", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel(verifiedSession: true)
        let imageID = UUID()
        var history = Conversation(owner: fixture.model.owner, title: "原图片会话", modelID: "doubao-seedream-5-5-261028")
        history.workspace = .images
        history.inputMode = .images
        history.messages = [ChatMessage(role: .assistant, text: "图片已保存", imageID: imageID)]
        try await fixture.store.save(history)
        await fixture.model.openConversation(history.id)
        XCTAssertEqual(fixture.model.conversation?.messages.first?.imageID, imageID)
        XCTAssertEqual(fixture.model.selectedModel?.model, OfficialChatPolicy.modelID)
    }

    @MainActor
    func testOfficialCatalogFiltersRetiredDoubaoAndPreservesOtherLegacyHistory() async throws {
        TestURLProtocol.install { request in
            if request.url?.path == "/tochat/quota" {
                return try fixtureOfficialCatalog(models: [
                    ["id": "legacy-official-model", "name": "旧模型", "efforts": ["high"], "enabled": true, "allowed": true, "modes": ["chat"]],
                    ["id": "deepseek-flash", "name": "DeepSeek Flash", "efforts": ["low", "high"], "enabled": true, "allowed": true, "modes": ["chat"]],
                    ["id": "doubao-seed-2-1-lite-260915", "name": "Doubao Seed 2.1 Lite", "efforts": ["low", "medium", "high", "max"], "enabled": true, "allowed": true, "modes": ["chat"]],
                    ["id": "desktop-only-model", "name": "仅桌面", "efforts": [], "enabled": true, "allowed": true, "modes": ["chat"]]
                ])
            }
            return try XCTUnwrap(fixtureAccountResponse(request))
        }
        let fixture = try await makeModel(verifiedSession: true)
        XCTAssertEqual(fixture.model.officialModels.map(\.id), ["official-deepseek-flash"])
        XCTAssertEqual(fixture.model.officialModels.map(\.model), ["deepseek-flash"])
        XCTAssertEqual(fixture.model.selectedModelID, "official-deepseek-flash")
        let retained = Conversation(owner: fixture.model.owner, title: "旧官方模型历史", modelID: "official-legacy-official-model", reasoningEffort: "high",
                                    messages: [ChatMessage(role: .user, text: "旧问题"), ChatMessage(role: .assistant, text: "旧部分回复", status: .failed)])
        try await fixture.store.save(retained)
        await fixture.model.openConversation(retained.id)
        XCTAssertEqual(fixture.model.conversation, retained)
        XCTAssertNil(fixture.model.selectedModel)
        fixture.model.draft = "旧会话不能偷偷换官方模型"
        XCTAssertFalse(fixture.model.canSend)
        XCTAssertFalse(fixture.model.canRetry)
        fixture.model.sendDraft()
        fixture.model.retryLastMessage()
        XCTAssertEqual(fixture.model.conversation, retained)
        let saved = try await fixture.store.load(id: retained.id, owner: retained.owner)
        XCTAssertEqual(saved, retained)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testAuthenticatedHistoryPaginationSearchRenameDeleteAndClearRemainOwnerScoped() async throws {
        TestURLProtocol.installAccountResponses()
        let fixture = try await makeModel(verifiedSession: true)
        var items: [Conversation] = []
        for index in 0..<51 {
            let item = Conversation(owner: fixture.model.owner, title: "账号记录 \(index)", modelID: "official-deepseek-flash")
            try await fixture.store.save(item)
            items.append(item)
        }
        let other = Conversation(owner: fixtureServiceURL.absoluteString + "|account:43", title: "其他账号记录", modelID: "official-deepseek-flash")
        try await fixture.store.save(other)
        await fixture.model.loadHistory(reset: true)
        XCTAssertEqual(fixture.model.summaries.count, 50)
        XCTAssertTrue(fixture.model.hasMoreHistory)
        await fixture.model.loadHistory()
        XCTAssertEqual(fixture.model.summaries.count, 51)
        XCTAssertEqual(Set(fixture.model.summaries.map(\.id)), Set(items.map(\.id)))
        XCTAssertFalse(fixture.model.hasMoreHistory)
        let first = items[0]
        await fixture.model.openConversation(first.id)
        await fixture.model.renameConversation(first.id, title: "  已重命名的记录  ")
        XCTAssertEqual(fixture.model.conversation?.title, "已重命名的记录")
        let renamed = try await fixture.store.load(id: first.id, owner: first.owner)
        XCTAssertEqual(renamed?.title, "已重命名的记录")
        await fixture.model.searchHistory("已重命名")
        XCTAssertEqual(fixture.model.summaries.map(\.id), [first.id])
        await fixture.model.newConversation()
        XCTAssertNil(fixture.model.conversation)
        await fixture.model.deleteConversation(first.id)
        let deleted = try await fixture.store.load(id: first.id, owner: first.owner)
        XCTAssertNil(deleted)
        await fixture.model.clearHistory()
        let remaining = try await fixture.store.list(owner: first.owner)
        let preserved = try await fixture.store.load(id: other.id, owner: other.owner)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(preserved, other)
        XCTAssertTrue(fixture.model.summaries.isEmpty)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    @MainActor
    func testCredentialReadFailureBlocksInferenceAndExplicitRetryCanRecover() async throws {
        TestURLProtocol.installAccountResponses { _ in .stream([try fixtureDelta(text: "钥匙串恢复后的回复", finish: "stop"), "[DONE]"]) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "read-failure-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.credentials.rejectReads = true
        fixture.model.draft = "必须先安全读取密钥"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .failed)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.error, ChatError.credentials.localizedDescription)
        XCTAssertTrue(fixture.model.isAuthenticated)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        fixture.credentials.rejectReads = false
        XCTAssertTrue(fixture.model.canRetry)
        fixture.model.retryLastMessage()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "钥匙串恢复后的回复")
        XCTAssertEqual(fixture.model.conversation?.messages.count, 2)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
    }

    @MainActor
    func testUnauthorizedSessionStillBlocksAllSourcesWhenKeychainDeletionFails() async throws {
        for duringGeneration in [false, true] {
            TestURLProtocol.installAccountResponses()
            let fixture = try await makeModel(verifiedSession: true)
            let custom = customModel()
            try fixture.model.saveCustomModel(custom, apiKey: "expired-keychain-model-key-fixture")
            let before = fixture.credentials.storedEntries
            fixture.credentials.rejectWrites = true
            TestURLProtocol.install(handleDirectAccess: false) { request in
                XCTAssertEqual(request.url?.path, duringGeneration ? "/tochat/deepseek/direct" : "/auth/me")
                return try .json(["detail": "fixture expired session"], status: 401)
            }
            if duringGeneration {
                fixture.model.draft = "401 时钥匙串删除失败"
                fixture.model.sendDraft()
                try await fixtureWaitUntil { !fixture.model.isGenerating }
            } else {
                await fixture.model.refreshAccount()
            }
            XCTAssertFalse(fixture.model.sessionVerified, "A server-rejected identity must be blocked even when the cached credential cannot be deleted")
            XCTAssertFalse(fixture.model.isAuthenticated)
            XCTAssertFalse(fixture.model.canUseAccount)
            XCTAssertTrue(fixture.model.requiresAuthentication)
            XCTAssertEqual(fixture.model.sheet, .login)
            XCTAssertTrue(fixture.model.models.isEmpty)
            guard !fixture.model.canUseAccount else { continue }
            fixture.model.draft = "不能继续使用残留身份"
            XCTAssertFalse(fixture.model.canSend)
            XCTAssertFalse(fixture.model.canRetry)
            fixture.model.sendDraft()
            fixture.model.retryLastMessage()
            XCTAssertThrowsError(try fixture.model.saveCustomModel(custom, apiKey: "must-not-be-written-fixture")) {
                XCTAssertTrue(($0 as? ChatError)?.requiresLogin == true)
            }
            do {
                _ = try await fixture.model.fetchModelIDs(custom, apiKey: "")
                XCTFail("A failed Keychain delete must not permit upstream discovery after Covey 401")
            } catch { XCTAssertTrue((error as? ChatError)?.requiresLogin == true) }
            XCTAssertEqual(fixture.credentials.storedEntries, before)
            XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
        }
    }

    @MainActor
    func testCustomUpstream401CannotExpireCoveyAndExplicitRetryUsesOnlyCustomCredential() async throws {
        TestURLProtocol.installAccountResponses { _ in try .json(["detail": "fixture custom key rejected"], status: 401) }
        let fixture = try await makeModel(verifiedSession: true)
        let custom = customModel()
        try fixture.model.saveCustomModel(custom, apiKey: "custom-rejected-key-fixture")
        await fixture.model.chooseModel(custom.option)
        fixture.model.draft = "自定义服务的 401 不是 Covey 退出"
        fixture.model.sendDraft()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertTrue(fixture.model.isAuthenticated)
        XCTAssertTrue(fixture.model.canUseAccount)
        XCTAssertEqual(fixture.model.account?.id, 42)
        XCTAssertNotEqual(fixture.model.sheet, .login)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.status, .failed)
        XCTAssertTrue(fixture.model.canRetry)
        XCTAssertEqual(TestURLProtocol.inferenceRequests.count, 1)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://custom.fixture.invalid/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer custom-rejected-key-fixture")
            return .stream([try fixtureDelta(text: "仅重试自定义服务", finish: "stop"), "[DONE]"])
        }
        fixture.model.retryLastMessage()
        try await fixtureWaitUntil { !fixture.model.isGenerating }
        XCTAssertEqual(fixture.model.conversation?.messages.count, 2)
        XCTAssertEqual(fixture.model.conversation?.messages.last?.text, "仅重试自定义服务")
        XCTAssertTrue(fixture.model.isAuthenticated)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 1)
    }

    @MainActor
    private func makeModel(verifiedSession: Bool = false, actualAIConsent: Bool = false) async throws -> Fixture {
        let directory = try fixtureTemporaryDirectory()
        directories.append(directory)
        let url = directory.appending(path: "chat.sqlite3")
        let store = try await Task.detached { try ConversationStore(url: url) }.value
        let defaults = MemoryDefaults(suiteName: nil)!
        let preferences = ChatPreferences(defaults: defaults)
        preferences.serviceURL = fixtureServiceURL.absoluteString
        let credentials = MemoryCredentials()
        let model = AppModel(preferences: preferences, credentials: credentials, client: TestURLProtocol.client(), databaseURL: url, store: store, images: GeneratedImageStore(root: directory.appending(path: "images")), aiConsent: actualAIConsent ? nil : ApprovedAIConsentFixture())
        await model.bootstrap()
        let fixture = Fixture(model: model, store: store, preferences: preferences, defaults: defaults, credentials: credentials, url: url)
        if verifiedSession { try await authenticate(fixture) }
        return fixture
    }

    @MainActor
    private func authenticate(_ fixture: Fixture, token: String = fixtureSessionToken) async throws {
        let base = try HTTPClient.httpsURL(fixture.model.serviceURL, originOnly: true)
        let session = try await fixture.model.authenticationService().session(token: token)
        try await fixture.model.acceptSession(session, from: base)
        XCTAssertTrue(fixture.model.isAuthenticated)
    }

    @MainActor
    private func reopen(_ fixture: Fixture, regionalRouting: Bool = false, actualAIConsent: Bool = false) -> AppModel {
        AppModel(preferences: fixture.preferences, credentials: fixture.credentials, client: TestURLProtocol.client(), databaseURL: fixture.url, images: GeneratedImageStore(root: fixture.url.deletingLastPathComponent().appending(path: "images")), regionalRouting: regionalRouting, aiConsent: actualAIConsent ? nil : ApprovedAIConsentFixture())
    }

    private func customModel() -> CustomModel {
        CustomModel(name: "测试模型", model: "fixture-model", baseURL: "https://custom.fixture.invalid/v1")
    }

    private func executeSQL(_ sql: String, at url: URL) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &handle), SQLITE_OK)
        let database = try XCTUnwrap(handle)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
    }

    private struct Fixture {
        let model: AppModel
        let store: ConversationStore
        let preferences: ChatPreferences
        let defaults: MemoryDefaults
        let credentials: MemoryCredentials
        let url: URL
    }
}
