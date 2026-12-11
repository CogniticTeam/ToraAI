import XCTest
@testable import CoveyChatCore

final class AppleDocumentIntegrationTests: XCTestCase {
    func testDuplicatingAnAttachmentKeepsTheCopiedFileAndParseCacheAfterOriginalDeletion() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.txt")
        try Data("独立附件内容".utf8).write(to: source)
        let store = AttachmentStore(root: root.appendingPathComponent("uploads"))
        let original = try await store.importFile(source, owner: "owner", capabilities: MediaCapabilities(files: true))
        try await store.saveDocumentReference(DeepSeekFileReference(id: "file-api-copy", expiresAt: Date().addingTimeInterval(3600)), for: original.id, owner: "owner", credentialScope: "key")
        let copy = try await store.duplicate(original, owner: "owner")
        XCTAssertNotEqual(copy.id, original.id)
        await store.remove([original.id], owner: "owner")
        let bytes = try await store.bytes(copy, owner: "owner")
        let reference = await store.documentReference(for: copy.id, owner: "owner", credentialScope: "key")
        XCTAssertEqual(String(data: bytes, encoding: .utf8), "独立附件内容")
        XCTAssertEqual(reference?.id, "file-api-copy")
    }
    func testDocumentPurposePrecedesFileAndTheReplyContainsOnlyTheReturnedFileID() async throws {
        let bytes = Data("%PDF-fixture".utf8)
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/files")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer document-fixture-key")
            let data = try fixtureRawRequestBody(request)
            let text = String(decoding: data, as: UTF8.self)
            let purpose = try XCTUnwrap(text.range(of: "name=\"purpose\""))
            let file = try XCTUnwrap(text.range(of: "name=\"file\""))
            XCTAssertLessThan(purpose.lowerBound, file.lowerBound)
            XCTAssertTrue(text.contains("rich_layout_recognition"))
            XCTAssertTrue(text.contains("expires_after[seconds]"))
            return HTTPFixture(chunks: [Data(#"{"id":"file-api-fixture","purpose":"rich_layout_recognition","expires_at":4102444800}"#.utf8)])
        }
        var attachment = WireAttachment(kind: .file, mimeType: "application/pdf", name: "报告.pdf", data: bytes)
        let file = try await DeepSeekDocumentService(client: TestURLProtocol.client()).upload(attachment, apiKey: "document-fixture-key")
        attachment.deepSeekFileID = file.id
        let message = WireMessage(role: .user, content: "总结文件", attachments: [attachment])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(message)) as? [String: Any])
        let parts = try XCTUnwrap(object["content"] as? [[String: Any]])
        let document = try XCTUnwrap(parts.first(where: { $0["type"] as? String == "file" }))
        XCTAssertEqual(document["file_id"] as? String, file.id)
        XCTAssertNil(document["file"])
        XCTAssertNil(document["file_data"])
    }

    func testDocumentReferencesPersistAndAreScopedToBothCoveyOwnerAndProviderCredential() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AttachmentStore(root: root), id = UUID()
        let file = DeepSeekFileReference(id: "file-api-saved", expiresAt: Date().addingTimeInterval(3600))
        try await store.saveDocumentReference(file, for: id, owner: "one", credentialScope: "key-one")
        let reloaded = AttachmentStore(root: root)
        let saved = await reloaded.documentReference(for: id, owner: "one", credentialScope: "key-one")
        XCTAssertEqual(saved?.id, file.id)
        let otherOwner = await reloaded.documentReference(for: id, owner: "two", credentialScope: "key-one")
        let otherKey = await reloaded.documentReference(for: id, owner: "one", credentialScope: "key-two")
        XCTAssertNil(otherOwner); XCTAssertNil(otherKey)
        XCTAssertEqual(DeepSeekDocumentPolicy.purpose(for: "application/vnd.ms-excel"), "user_data")
    }

    func testASRPreservesMultilingualTextAndDoesNotSendAnInterfaceLanguageHint() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: root) }
        var wav = Data(repeating: 0, count: 46)
        wav.replaceSubrange(0..<4, with: Data("RIFF".utf8)); wav.replaceSubrange(8..<12, with: Data("WAVE".utf8))
        try wav.write(to: root)
        XCTAssertEqual(VoiceTranscriptionService.supportedLanguageCodes.count, 21)
        for text in ["Hello world", "日本語を話します", "مرحبًا بالعالم", "नमस्ते", "你好，廣東話"] {
            TestURLProtocol.install { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "*")
                let multipart = String(decoding: try fixtureRawRequestBody(request), as: UTF8.self)
                XCTAssertFalse(multipart.contains("name=\"language\""))
                return HTTPFixture(chunks: [try JSONSerialization.data(withJSONObject: ["text": text])])
            }
            let actual = try await VoiceTranscriptionService(client: TestURLProtocol.client()).transcribe(wav: root, apiKey: "asr-fixture-key")
            XCTAssertEqual(actual, text)
        }
    }
}

private func fixtureRawRequestBody(_ request: URLRequest) throws -> Data {
    if let data = request.httpBody { return data }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open(); defer { stream.close() }
    var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count < 0 { throw stream.streamError ?? URLError(.cannotDecodeRawData) }
        if count == 0 { break }
        result.append(contentsOf: buffer.prefix(count))
    }
    return result
}
