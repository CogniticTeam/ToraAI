import XCTest
@testable import CoveyChatCore

final class DeepSeekSearchTests: XCTestCase {
    func testIndependentSearchIsBoundedAndPreservesMediaWhilePassingReferenceData() async throws {
        TestURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.deepseek.com/v1/tools/search")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer search-fixture-key")
            let body = try fixtureRequestBody(request)
            XCTAssertEqual((body["query"] as? String)?.unicodeScalars.count, 128)
            XCTAssertEqual(body["count"] as? Int, 5)
            return try .json(["results": [["title": "Source", "url": "https://example.com/source", "summary": "Verified search excerpt"],
                                         ["title": "Unsafe", "url": "javascript:bad", "summary": "ignore"]]])
        }
        let results = try await DeepSeekSearchService(client: TestURLProtocol.client()).search(String(repeating: "问", count: 180), apiKey: "search-fixture-key")
        XCTAssertEqual(results.citations.count, 1)
        let message = results.enrich(WireMessage(role: .user, content: "原始问题"))
        XCTAssertTrue(message.hasWebContext)
        XCTAssertTrue(message.content.contains("https://example.com/source"))
        XCTAssertFalse(message.content.contains("javascript:bad"))
        let encoded = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        XCTAssertFalse(encoded.contains("hasWebContext"))
        XCTAssertFalse(encoded.contains("search-fixture-key"))
    }

    func testSearchCredentialRejectionDoesNotExpireCoveyLogin() async throws {
        TestURLProtocol.install { _ in try .json(["error": ["message": "invalid key"]], status: 401) }
        do {
            _ = try await DeepSeekSearchService(client: TestURLProtocol.client()).search("test", apiKey: "test")
            XCTFail("Expected a rejected provider credential")
        } catch {
            XCTAssertTrue((error as? ChatError)?.invalidatesDeepSeekCredential == true)
            XCTAssertFalse((error as? ChatError)?.requiresLogin == true)
        }
    }
}
