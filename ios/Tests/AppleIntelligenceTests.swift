import Foundation
import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import CoveyChatCore

actor FixtureAppleIntelligence: AppleIntelligenceServing {
    var state = AppleIntelligenceCapabilities()
    var delay: UInt64 = 0
    var generationCalls = 0
    var streamingCalls = 0
    func configure(_ capabilities: AppleIntelligenceCapabilities, delay: UInt64 = 0) { state = capabilities; self.delay = delay }
    func capabilities() -> AppleIntelligenceCapabilities { state }
    func generate(task: AppleAssistanceTask, text: String) async throws -> String {
        generationCalls += 1
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        return task == .title ? "本机智能标题" : "本机整理结果"
    }
    func stream(messages: [WireMessage], cloud: Bool) -> AsyncThrowingStream<ChatEvent, Error> {
        streamingCalls += 1
        return AsyncThrowingStream { c in c.yield(.text("来自 Apple 模型")); c.yield(.finished("stop")); c.finish() }
    }
    func semanticSearch(query: String, candidates: [ConversationSummary]) -> [ConversationSummary] { candidates.filter { $0.title == "响应式布局" } }
}

@MainActor
final class AppleIntelligenceTests: XCTestCase {
    private var directories: [URL] = []
    override func tearDownWithError() throws { for url in directories { try FileManager.default.removeItem(at: url) }; directories = [] }

    func testConcurrentBootstrapWaitsForOneVerifiedSession() async throws {
        TestURLProtocol.install { request in
            var response = try XCTUnwrap(fixtureAccountResponse(request))
            if request.url?.path == "/auth/me" { response.delayNanoseconds = 50_000_000 }
            return response
        }
        let directory = try fixtureTemporaryDirectory()
        directories.append(directory)
        let preferences = ChatPreferences(defaults: MemoryDefaults(suiteName: nil)!)
        preferences.serviceURL = fixtureServiceURL.absoluteString
        let credentials = MemoryCredentials()
        let saved = AuthSession(token: fixtureSessionToken, profile: fixtureProfile())
        try credentials.set(String(decoding: JSONEncoder().encode(saved), as: UTF8.self), for: fixtureSessionKey())
        let model = AppModel(preferences: preferences, credentials: credentials, client: TestURLProtocol.client(),
                             databaseURL: directory.appending(path: "cold.sqlite3"), apple: FixtureAppleIntelligence(), aiConsent: ApprovedAIConsentFixture())
        async let first: Void = model.bootstrap()
        async let second: Void = model.bootstrap()
        _ = await (first, second)
        XCTAssertFalse(model.isBootstrapping)
        XCTAssertTrue(model.canUseAccount)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/auth/me" }.count, 1)
    }

    func testUnavailableModelsStayHiddenAndCannotRun() async throws {
        let (model, apple, _, _) = try await fixture()
        await model.refreshAppleIntelligence()
        XCTAssertFalse(model.models.contains { $0.source == .appleLocal || $0.source == .appleCloud })
        model.performAppleAssistance(.rewrite, text: "测试材料")
        let count = await apple.generationCalls
        XCTAssertEqual(count, 0)
        XCTAssertFalse(model.isAppleBusy)
    }

    func testCapabilitiesAreIndependentAndNeverBypassLogin() async throws {
        let (model, apple, _, _) = try await fixture()
        await apple.configure(.init(localModel: true, cloudModel: false, semanticSearch: true))
        await model.refreshAppleIntelligence()
        XCTAssertNotNil(model.models.first { $0.source == .appleLocal })
        XCTAssertNil(model.models.first { $0.source == .appleCloud })
        await model.signOut()
        XCTAssertTrue(model.models.isEmpty)
        model.performAppleAssistance(.summary, text: "不允许处理")
        XCTAssertNil(model.appleResult)
    }

    func testAppleChatUsesAppleServiceAndPersistsWithoutInferenceHTTP() async throws {
        let (model, apple, store, _) = try await fixture()
        await apple.configure(.init(localModel: true))
        await model.refreshAppleIntelligence()
        let option = try XCTUnwrap(model.models.first { $0.source == .appleLocal })
        await model.chooseModel(option)
        model.draft = "你好"
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertEqual(model.conversation?.messages.last?.text, "来自 Apple 模型")
        let stored = try await store.load(id: XCTUnwrap(model.conversation?.id), owner: model.owner)
        XCTAssertEqual(stored?.modelID, "apple-local")
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        let calls = await apple.streamingCalls
        XCTAssertEqual(calls, 1)
    }

    func testDraftIsNotOverwrittenWhenEditedDuringRewrite() async throws {
        let (model, apple, _, _) = try await fixture()
        await apple.configure(.init(localModel: true), delay: 50_000_000)
        await model.refreshAppleIntelligence()
        model.draft = "原始草稿"
        model.performAppleAssistance(.rewrite)
        model.draft = "新的输入"
        try await fixtureWaitUntil { !model.isAppleBusy }
        XCTAssertEqual(model.appleResult?.originalDraft, "原始草稿")
        model.applyAppleRewrite()
        XCTAssertEqual(model.draft, "新的输入")
    }

    func testUnchangedDraftCanAcceptRewriteExplicitly() async throws {
        let (model, apple, _, _) = try await fixture()
        await apple.configure(.init(localModel: true))
        await model.refreshAppleIntelligence()
        model.draft = "原始草稿"
        model.performAppleAssistance(.rewrite)
        try await fixtureWaitUntil { !model.isAppleBusy }
        XCTAssertEqual(model.draft, "原始草稿")
        model.applyAppleRewrite()
        XCTAssertEqual(model.draft, "本机整理结果")
        XCTAssertNil(model.sheet)
    }

    func testLogoutCancelsAssistanceAndDiscardsLateResults() async throws {
        let (model, apple, _, _) = try await fixture()
        await apple.configure(.init(localModel: true), delay: 100_000_000)
        await model.refreshAppleIntelligence()
        model.performAppleAssistance(.summary, text: "私密材料")
        await model.signOut()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(model.appleResult)
        XCTAssertFalse(model.isAppleBusy)
        XCTAssertTrue(model.requiresAuthentication)
    }

    func testLosingAvailabilityRemovesAppleChoicesAndStopsUsingThem() async throws {
        let (model, apple, _, _) = try await fixture()
        await apple.configure(.init(localModel: true))
        await model.refreshAppleIntelligence()
        await model.chooseModel(try XCTUnwrap(model.models.first { $0.source == .appleLocal }))
        await apple.configure(.unavailable)
        await model.refreshAppleIntelligence()
        model.draft = "不可发送"
        XCTAssertNil(model.selectedModel)
        XCTAssertFalse(model.canSend)
        XCTAssertFalse(model.models.contains { $0.source == .appleLocal })
    }

    func testSemanticSearchUsesOtherTitlesButDoesNotMixOwners() async throws {
        let (model, apple, store, _) = try await fixture()
        await apple.configure(.init(localModel: true, semanticSearch: true))
        await model.refreshAppleIntelligence()
        try await store.save(Conversation(owner: model.owner, title: "响应式布局", modelID: "apple-local"))
        try await store.save(Conversation(owner: "another-owner", title: "响应式布局", modelID: "apple-local"))
        model.semanticHistory = true
        await model.searchHistory("手机展开怎么排版")
        XCTAssertEqual(model.summaries.count, 1)
        XCTAssertEqual(model.summaries.first?.title, "响应式布局")
    }

    func testAutomaticTitleCannotUndoRenameOrResurrectDeletedConversation() async throws {
        let (_, _, store, _) = try await fixture()
        let owner = "guarded-owner"
        let initial = Conversation(owner: owner, title: "原始标题", modelID: "apple-local")
        try await store.save(initial)
        _ = try await store.rename(id: initial.id, owner: owner, title: "用户的标题")
        let stale = try await store.renameIfUnchanged(id: initial.id, owner: owner, title: initial.title, revision: initial.revision, replacement: "过期标题")
        XCTAssertNil(stale)
        try await store.delete(id: initial.id, owner: owner)
        let deleted = try await store.renameIfUnchanged(id: initial.id, owner: owner, title: "用户的标题", revision: 1, replacement: "不应恢复")
        XCTAssertNil(deleted)
    }

    func testOldMessagesDecodeWithoutImageFieldAndRoundTripImageReferences() throws {
        let old = ChatMessage(role: .user, text: "旧消息")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json.removeValue(forKey: "imageID")
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.imageID)
        let image = ChatMessage(role: .assistant, text: "配图", imageID: UUID())
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(image)), image)
    }

    func testLocalPromptBoundAndNoSilentTruncationOfLatestInput() throws {
        XCTAssertThrowsError(try ApplePromptPolicy.chat([WireMessage(role: .user, content: String(repeating: "长", count: 1_801))], cloud: false))
        let result = try ApplePromptPolicy.chat([WireMessage(role: .assistant, content: String(repeating: "旧", count: 2_300)), WireMessage(role: .user, content: "当前问题")], cloud: false)
        XCTAssertTrue(result.contains("当前问题"))
        XCTAssertFalse(result.contains(String(repeating: "旧", count: 500)))
    }

    func testStreamingKeepsEmojiAndCombiningMarksWhenSnapshotsGrow() throws {
        let emoji = try ApplePromptPolicy.streamDelta(previous: "👩", updated: "👩‍💻")
        XCTAssertEqual("👩" + emoji, "👩‍💻")
        let accent = try ApplePromptPolicy.streamDelta(previous: "e", updated: "e\u{301}")
        XCTAssertEqual("e" + accent, "é")
        XCTAssertEqual(try ApplePromptPolicy.streamDelta(previous: "正文", updated: "正文"), "")
        XCTAssertThrowsError(try ApplePromptPolicy.streamDelta(previous: "旧答案", updated: "替换的答案"))
    }

    func testGeneratedImageImportPersistsAndConversationDeletionRemovesIt() async throws {
        let (model, _, store, directory) = try await fixture()
        let source = try makeImage(in: directory)
        model.supportsImageGeneration = true
        await model.addGeneratedImage(from: source)
        let conversation = try XCTUnwrap(model.conversation)
        let imageID = try XCTUnwrap(conversation.messages.last?.imageID)
        let data = try await model.generatedImageData(imageID)
        XCTAssertFalse(data.isEmpty)
        let stored = try await store.load(id: conversation.id, owner: model.owner)
        XCTAssertEqual(stored?.messages.last?.imageID, imageID)
        await model.deleteConversation(conversation.id)
        do { _ = try await model.generatedImageData(imageID); XCTFail("Deleted image must not remain readable") }
        catch { }
    }

    func testUnsupportedImageGenerationCannotImportAnAttachment() async throws {
        let (model, _, _, directory) = try await fixture()
        let source = try makeImage(in: directory)
        await model.addGeneratedImage(from: source)
        XCTAssertNil(model.conversation)
    }

    func testImageStoreSeparatesOwners() async throws {
        let (_, _, _, directory) = try await fixture()
        let images = GeneratedImageStore(root: directory.appending(path: "isolated-images"))
        let id = try await images.importImage(from: makeImage(in: directory), owner: "alice")
        do { _ = try await images.data(id: id, owner: "bob"); XCTFail("Image must be scoped to its owner") }
        catch { }
    }

    func testEditingAnOlderImageStagesThatReferenceAndPreservesBothOriginalsAndDraft() async throws {
        let (model, _, _, directory) = try await fixture()
        model.supportsImageGeneration = true
        await model.addGeneratedImage(from: try makeImage(in: directory, gray: 0.2))
        let first = try XCTUnwrap(model.conversation?.messages.last?.imageID)
        await model.addGeneratedImage(from: try makeImage(in: directory, gray: 0.8))
        let original = try XCTUnwrap(model.conversation)
        XCTAssertEqual(model.conversationImages.count, 2)
        model.draft = "把背景改为夜晚"
        try await model.prepareImageEdit(.generated(first))
        XCTAssertEqual(model.conversation, original)
        XCTAssertEqual(model.draft, L10n.text("编辑这张图片：") + "把背景改为夜晚")
        let attachment = try XCTUnwrap(model.draftAttachments.first)
        XCTAssertEqual(attachment.kind, .image)
        let bytes = try await model.attachmentData(attachment)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertLessThan(try XCTUnwrap(context.data).load(as: UInt8.self), 100, "Editing the first dark image must not use the later light image")
        XCTAssertTrue(model.canSend)
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/tochat/images/generations" })
    }

    private func makeImage(in directory: URL, gray: CGFloat = 1) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = try XCTUnwrap(context.makeImage())
        let url = directory.appending(path: UUID().uuidString + ".png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func fixture() async throws -> (AppModel, FixtureAppleIntelligence, ConversationStore, URL) {
        TestURLProtocol.installAccountResponses()
        let directory = try fixtureTemporaryDirectory()
        directories.append(directory)
        let url = directory.appending(path: "chat.sqlite3")
        let store = try ConversationStore(url: url)
        let preferences = ChatPreferences(defaults: MemoryDefaults(suiteName: nil)!)
        preferences.serviceURL = fixtureServiceURL.absoluteString
        let apple = FixtureAppleIntelligence()
        let model = AppModel(preferences: preferences, credentials: MemoryCredentials(), client: TestURLProtocol.client(), databaseURL: url, store: store,
                             apple: apple, images: GeneratedImageStore(root: directory.appending(path: "images")), aiConsent: ApprovedAIConsentFixture())
        await model.bootstrap()
        try await model.acceptSession(AuthSession(token: fixtureSessionToken, profile: fixtureProfile()), from: fixtureServiceURL)
        return (model, apple, store, directory)
    }
}
