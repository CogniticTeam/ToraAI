import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import PDFKit
import CoreText
@testable import CoveyChatCore

@MainActor
final class MobileMediaTests: XCTestCase {
    private var directories: [URL] = []
    override func tearDownWithError() throws { for d in directories { try FileManager.default.removeItem(at: d) }; directories = [] }

    func testExplicitTextMetadataWinsOverKnownVisionNames() {
        XCTAssertFalse(MediaCapabilities.resolve(model: "gpt-6.1", types: ["text"]).canUpload)
        XCTAssertFalse(MediaCapabilities.resolve(model: "gpt-6.1", types: nil, vision: false).canUpload)
        XCTAssertFalse(MediaCapabilities.resolve(model: "unknown", types: nil).canUpload)
        XCTAssertFalse(MediaCapabilities.resolve(model: "unknown", types: ["text/plain"]).canUpload)
        XCTAssertTrue(MediaCapabilities.resolve(model: "deepseek-flash", types: nil).images)
        XCTAssertFalse(MediaCapabilities.resolve(model: "o3-mini", types: nil).images)
        XCTAssertTrue(MediaCapabilities.resolve(model: "unused", types: ["text", "image", "video", "file"]).files)
    }

    func testModelBrandUsesModelIdentityBeforeHostingProviderAndDisplayAlias() {
        var model = ChatModel(id: "custom-id", name: "我的 GPT", model: "deepseek-ai/deepseek-flash", source: .custom,
                              baseURL: nil, efforts: [], allowed: true, providerID: "siliconflow")
        XCTAssertEqual(ModelBrand.resolve(model), .deepSeek)
        model = ChatModel(id: "custom-id", name: "自定义名称", model: "qwen/qwen3-vl", source: .custom,
                          baseURL: nil, efforts: [], allowed: true, providerID: "openrouter")
        XCTAssertEqual(ModelBrand.resolve(model), .qwen)
        model = ChatModel(id: "custom-id", name: "DeepSeek", model: "unrecognized", source: .custom,
                          baseURL: nil, efforts: [], allowed: true)
        XCTAssertEqual(ModelBrand.resolve(model), .unknown)
    }

    func testCatalogPreservesCapabilitiesAndToleratesUnknownArchitecture() throws {
        let json = #"{"id":"gpt-6.1","input_modalities":["text"],"architecture":"unrelated"}"#
        let item = try JSONDecoder().decode(ModelCatalogDescriptor.self, from: Data(json.utf8))
        XCTAssertEqual(item.declaredTypes, ["text"])
        let off = try JSONDecoder().decode(ModelCatalogDescriptor.self, from: Data(#"{"id":"vision-model","vision":false}"#.utf8))
        XCTAssertEqual(off.declaredTypes, ["text"])
    }

    func testMultimodalWireCarriesBytesInsteadOfLocalPathsOrNamesOnly() throws {
        let image = WireAttachment(kind: .image, mimeType: "image/jpeg", name: "photo.jpg", data: Data([1, 2, 3]))
        let video = WireAttachment(kind: .video, mimeType: "video/quicktime", name: "clip.mov", data: Data([4, 5, 6]))
        let pdf = WireAttachment(kind: .file, mimeType: "application/pdf", name: "input.pdf", data: Data("%PDF-data".utf8))
        let value = WireMessage(role: .user, content: "查看附件", attachments: [image, video, pdf])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        let parts = try XCTUnwrap(body["content"] as? [[String: Any]])
        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual((parts[1]["image_url"] as? [String: Any])?["url"] as? String, "data:image/jpeg;base64,AQID")
        XCTAssertEqual(parts[2]["video_url"] as? String, "data:video/mov;base64,BAUG")
        XCTAssertEqual((parts[3]["file"] as? [String: String])?["file_data"], pdf.dataURL)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(value), as: UTF8.self).contains("file://"))
    }

    func testPlainWireRemainsStringAndTextFileContentsAreNotDiscarded() throws {
        let plain = WireMessage(role: .user, content: "原始文本")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        XCTAssertEqual(json["content"] as? String, "原始文本")
        let file = WireAttachment(kind: .file, mimeType: "text/plain", name: "notes.txt", data: Data("真实文件正文".utf8))
        let data = try JSONEncoder().encode(WireMessage(role: .user, content: "", attachments: [file]))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("真实文件正文"))
    }

    func testPureTextHidesUploadAndBlocksAttachmentOnlySend() async throws {
        let (model, _, directory) = try await fixture(types: ["text"])
        let file = try image(in: directory)
        await model.importAttachment(from: file, context: model.draftInputContext())
        XCTAssertTrue(model.draftAttachments.isEmpty)
        XCTAssertFalse(model.selectedModel?.media.canUpload ?? true)
        XCTAssertFalse(model.canSend)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
    }

    func testImageOnlyMessageSendsRealImageAndReopensWithReference() async throws {
        let (model, store, directory) = try await fixture(types: ["text", "image"])
        let file = try image(in: directory)
        await model.importAttachment(from: file, context: model.draftInputContext())
        XCTAssertEqual(model.draftAttachments.count, 1)
        XCTAssertTrue(model.canSend)
        TestURLProtocol.install { request in
            let body = try fixtureRequestBody(request)
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            let user = try XCTUnwrap(messages.first { $0["role"] as? String == "user" })
            let parts = try XCTUnwrap(user["content"] as? [[String: Any]])
            XCTAssertTrue(((parts.first?["image_url"] as? [String: Any])?["url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
            return .stream([try fixtureDelta(text: "读取图片的结果", finish: "stop"), "[DONE]"])
        }
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
        let current = try XCTUnwrap(model.conversation)
        XCTAssertEqual(current.messages.first?.attachments?.count, 1)
        XCTAssertTrue(model.draftAttachments.isEmpty)
        let reopened = try await store.load(id: current.id, owner: model.owner)
        XCTAssertEqual(reopened?.messages.first?.attachments, current.messages.first?.attachments)
        XCTAssertEqual(current.messages.last?.status, .complete)
    }

    func testChangingToTextModelKeepsDraftButBlocksIncompatibleBytes() async throws {
        let (model, _, directory) = try await fixture(types: ["text", "image"])
        let file = try image(in: directory)
        await model.importAttachment(from: file, context: model.draftInputContext())
        let text = CustomModel(name: "纯文本", model: "text-only", baseURL: "https://media.fixture.invalid/v1", inputTypes: ["text"])
        try model.saveCustomModel(text, apiKey: "fixture-key")
        await model.chooseModel(text.option)
        XCTAssertEqual(model.draftAttachments.count, 1)
        XCTAssertFalse(model.canSend)
        XCTAssertNotNil(model.mediaValidationError)
    }

    func testLatePickerContextCannotAppendToNewDraft() async throws {
        let (model, _, directory) = try await fixture(types: ["text", "image"])
        let old = model.draftInputContext()
        await model.newConversation()
        let file = try image(in: directory)
        await model.importAttachment(from: file, context: old)
        XCTAssertTrue(model.draftAttachments.isEmpty)
    }

    func testFileOnlyCapabilitySendsActualPDFBytes() async throws {
        let (model, _, directory) = try await fixture(types: ["text", "file"])
        let file = directory.appending(path: "source.pdf")
        try Data("%PDF-1.7\nfixture".utf8).write(to: file)
        await model.importAttachment(from: file, context: model.draftInputContext())
        XCTAssertEqual(model.draftAttachments.first?.kind, .file)
        XCTAssertTrue(model.canSend)
    }

    func testVoiceUsesDeepSeekDirectlyAndMultipartContract() async throws {
        let directory = try folder()
        let file = try wav(in: directory)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/tools/asr")
            XCTAssertEqual(request.url?.host, "api.deepseek.com")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer voice-fixture-token")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=Covey-") == true)
            let data = try Self.requestData(request)
            let body = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(body.contains("glm-asr-2512"))
            XCTAssertTrue(body.contains("filename=\"voice-"))
            XCTAssertTrue(body.contains("RIFF"))
            return try .json(["text": "转写结果"])
        }
        let service = VoiceTranscriptionService(client: TestURLProtocol.client())
        let result = try await service.transcribe(wav: file, apiKey: "voice-fixture-token")
        XCTAssertEqual(result, "转写结果")
    }

    func testVoiceFillsDraftWithoutSendingAndDiscardsLateContext() async throws {
        let (model, _, directory) = try await fixture(types: ["text"])
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/tools/asr")
            return try .json(["text": "识别文字"])
        }
        model.draft = "已有内容"
        let context = try XCTUnwrap(model.beginVoiceInput())
        model.submitVoiceInput(wav: try wav(in: directory), context: context)
        try await fixtureWaitUntil { !model.isVoiceBusy }
        XCTAssertEqual(model.draft, "已有内容 识别文字")
        XCTAssertNil(model.conversation)
        XCTAssertTrue(TestURLProtocol.inferenceRequests.isEmpty)
        let stale = try XCTUnwrap(model.beginVoiceInput())
        await model.newConversation()
        TestURLProtocol.install { _ in XCTFail("Canceled voice must not upload"); throw CancellationError() }
        model.submitVoiceInput(wav: try wav(in: directory), context: stale)
        XCTAssertEqual(model.draft, "")
        XCTAssertFalse(model.isVoiceBusy)
    }

    func testVoiceServiceFailureDoesNotEraseDraftOrLogOut() async throws {
        let (model, _, directory) = try await fixture(types: ["text"])
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/tools/asr")
            return try .json(["detail": ["message": "unavailable"]], status: 503)
        }
        model.draft = "原有草稿"
        let context = try XCTUnwrap(model.beginVoiceInput())
        model.submitVoiceInput(wav: try wav(in: directory), context: context)
        try await fixtureWaitUntil { !model.isVoiceBusy }
        XCTAssertTrue(model.canUseAccount)
        XCTAssertEqual(model.draft, "原有草稿")
        XCTAssertNotNil(model.errorNotice)
        XCTAssertNil(model.conversation)
        XCTAssertEqual(TestURLProtocol.requests.count, 2, "Credential provisioning and direct ASR are separate requests")
    }

    func testOldMessagesAndModelConfigurationsDecodeWithoutMediaFields() throws {
        let data = Data(#"{"id":"legacy","name":"旧模型","model":"plain","baseURL":"https://legacy.fixture.invalid"}"#.utf8)
        let model = try JSONDecoder().decode(CustomModel.self, from: data)
        XCTAssertNil(model.inputTypes)
        XCTAssertFalse(model.option.media.canUpload)
    }

    func testHoldGestureCancelsUpwardDragAndCanReturnToSendBeforeRelease() {
        var state = VoiceHoldState.idle
        state.begin()
        state.drag(vertical: -65)
        XCTAssertEqual(state.release(), .cancel)
        XCTAssertEqual(state, .idle)
        state.begin()
        state.drag(vertical: -90)
        state.drag(vertical: -20)
        XCTAssertEqual(state.release(), .submit)
        XCTAssertEqual(state, .finishing)
        XCTAssertEqual(state.release(), .ignore)
    }

    func testCredentialsArePreparedDuringHoldButAudioWaitsForRelease() async throws {
        let (model, _, directory) = try await fixture(types: ["text"])
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.path, "/v1/tools/asr")
            return try .json(["text": "提前准备的识别"])
        }
        let context = try XCTUnwrap(model.beginVoiceInput())
        try await fixtureWaitUntil { TestURLProtocol.requests.contains { $0.url?.path == "/tochat/deepseek/direct" } }
        XCTAssertFalse(TestURLProtocol.requests.contains { $0.url?.path == "/v1/tools/asr" })
        model.submitVoiceInput(wav: try wav(in: directory), context: context)
        try await fixtureWaitUntil { !model.isVoiceBusy }
        XCTAssertEqual(model.draft, "提前准备的识别")
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path == "/tochat/deepseek/direct" }.count, 1)
    }

    func testReleasedVoiceTranscribesAndSendsOnce() async throws {
        let (model, _, directory) = try await fixture(types: ["text"])
        TestURLProtocol.install { request in
            if request.url?.path == "/v1/tools/asr" { return try .json(["text": "语音自动发送内容"]) }
            XCTAssertEqual(request.url?.path, "/v1/chat/completions")
            let body = try fixtureRequestBody(request)
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.first { $0["role"] as? String == "user" }?["content"] as? String, "语音自动发送内容")
            return .stream([try fixtureDelta(text: "语音测试回答", finish: "stop"), "[DONE]"])
        }
        let context = try XCTUnwrap(model.beginVoiceInput())
        model.submitVoiceInput(wav: try wav(in: directory), context: context, sendWhenReady: true)
        try await fixtureWaitUntil { model.conversation?.messages.last?.text == "语音测试回答" && !model.isGenerating }
        XCTAssertFalse(model.isVoiceBusy)
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(model.conversation?.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(TestURLProtocol.requests.filter { $0.url?.path != "/mobile/moderation" }.count, 3, "One provisioning request, one direct ASR and one custom-model request")
    }

    func testImageModelReceivesDocumentTextWithoutUnsupportedFilePart() async throws {
        let (model, _, directory) = try await fixture(types: ["text", "image"])
        let file = directory.appending(path: "notes.md")
        try Data("文件中的实际文字".utf8).write(to: file)
        await model.importAttachment(from: file, context: model.draftInputContext())
        XCTAssertEqual(model.draftAttachments.first?.kind, .file)
        XCTAssertTrue(model.canSend)
        TestURLProtocol.install { request in
            let body = try fixtureRequestBody(request)
            let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
            XCTAssertEqual(messages.first { $0["role"] as? String == "user" }?["content"] as? String, "[文件：notes.md]\n文件中的实际文字")
            return .stream([try fixtureDelta(text: "已读文档", finish: "stop"), "[DONE]"])
        }
        model.sendDraft()
        try await fixtureWaitUntil { !model.isGenerating }
        XCTAssertEqual(model.conversation?.messages.last?.text, "已读文档")
    }

    func testPDFTextExtractionForModelsWithoutBinaryFileAPI() async throws {
        let directory = try folder()
        let file = directory.appending(path: "document.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let context = try XCTUnwrap(CGContext(file as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Actual PDF document text") as CFAttributedString)
        context.textPosition = CGPoint(x: 20, y: 200)
        CTLineDraw(line, context)
        context.endPDFPage(); context.closePDF()
        let store = AttachmentStore(root: directory.appending(path: "uploads"))
        let item = try await store.importFile(file, owner: "pdf-owner", capabilities: .init(images: true))
        XCTAssertEqual(item.mimeType, "text/plain")
        let text = try await store.bytes(item, owner: "pdf-owner")
        XCTAssertTrue(String(decoding: text, as: UTF8.self).contains("Actual PDF document text"))
        XCTAssertFalse(String(decoding: text, as: UTF8.self).contains("%PDF"))
    }

    private func fixture(types: [String]) async throws -> (AppModel, ConversationStore, URL) {
        TestURLProtocol.installAccountResponses()
        let directory = try folder()
        let store = try ConversationStore(url: directory.appending(path: "chat.sqlite3"))
        let preferences = ChatPreferences(defaults: MemoryDefaults(suiteName: nil)!)
        preferences.serviceURL = fixtureServiceURL.absoluteString
        let model = AppModel(preferences: preferences, credentials: MemoryCredentials(), client: TestURLProtocol.client(), store: store,
                             apple: FixtureAppleIntelligence(), uploads: AttachmentStore(root: directory.appending(path: "uploads")), aiConsent: ApprovedAIConsentFixture())
        await model.bootstrap()
        try await model.acceptSession(AuthSession(token: fixtureSessionToken, profile: fixtureProfile()), from: fixtureServiceURL)
        let custom = CustomModel(name: "附件测试", model: "media-fixture", baseURL: "https://media.fixture.invalid/v1", inputTypes: types)
        try model.saveCustomModel(custom, apiKey: "fixture-key")
        await model.chooseModel(custom.option)
        return (model, store, directory)
    }

    private func folder() throws -> URL { let d = try fixtureTemporaryDirectory(); directories.append(d); return d }
    private func image(in d: URL) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let url = d.appending(path: UUID().uuidString + ".png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest)); return url
    }
    private func wav(in d: URL) throws -> URL {
        var data = Data("RIFF".utf8)
        func u32(_ n: UInt32) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        func u16(_ n: UInt16) { var v = n.littleEndian; withUnsafeBytes(of: &v) { data.append(contentsOf: $0) } }
        u32(9_636); data.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        data.append(Data("data".utf8)); u32(9_600); data.append(Data(repeating: 0, count: 9_600))
        let file = d.appending(path: UUID().uuidString + ".wav"); try data.write(to: file); return file
    }
    private static func requestData(_ request: URLRequest) throws -> Data {
        if let body = request.httpBody { return body }
        let stream = try XCTUnwrap(request.httpBodyStream); stream.open(); defer { stream.close() }
        var data = Data(); var bytes = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable { let n = stream.read(&bytes, maxLength: bytes.count); if n <= 0 { break }; data.append(contentsOf: bytes.prefix(n)) }
        return data
    }
}
