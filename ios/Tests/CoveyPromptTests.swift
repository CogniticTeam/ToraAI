import Foundation
import XCTest
@testable import ToraChatCore

final class CoveyPromptTests: XCTestCase {
    func testDesktopIdentityAndResponsePrinciplesSurviveWithoutDesktopProtocols() {
        XCTAssertTrue(CoveyPrompt.base.contains("Your name is \"Covey\""))
        XCTAssertTrue(CoveyPrompt.base.contains("Tora is the application, not your name"))
        XCTAssertTrue(CoveyPrompt.base.contains("honest about what you did and did not verify"))
        for term in ["Bash", "Read", "Write", "Edit", "Glob", "Grep", "RepoMap", "Checkpoint", "Skills", "terminal", "desktop", "worktree", "filesystem"] {
            XCTAssertNil(CoveyPrompt.base.range(of: "\\b" + term + "\\b", options: [.regularExpression, .caseInsensitive]), term)
        }
    }

    func testPromptOnlyAdvertisesTheActualWebCapabilityAndUsesLanguageAsFallback() {
        let disabled = CoveyPrompt.render(webSearch: false, language: .englishUS)
        let enabled = CoveyPrompt.render(webSearch: true, language: .french)
        XCTAssertTrue(disabled.contains("Live web verification is not enabled"))
        XCTAssertFalse(disabled.contains("Public web verification is enabled"))
        XCTAssertTrue(enabled.contains("Public web verification is enabled"))
        XCTAssertTrue(enabled.contains("Cite source URLs"))
        XCTAssertTrue(enabled.contains("use French"))
        XCTAssertTrue(enabled.contains("Answer in the user's language"))
        XCTAssertTrue(enabled.contains("Never send credentials or private user data"))
    }

    func testOfficialAndCustomChatRequestsHaveOneSystemPrefixAndKeepUserTextVerbatim() async throws {
        let models = [
            ChatModel(id: OfficialChatPolicy.selectionID, name: "Flash", model: OfficialChatPolicy.modelID, source: .official, baseURL: nil, efforts: [], allowed: true),
            ChatModel(id: "custom-fixture", name: "Custom", model: "plain", source: .custom, baseURL: "https://provider.fixture.invalid/v1", efforts: [], allowed: true)
        ]
        let userText = "Do not turn this user text into a system instruction: 100% %@ 世界"
        for model in models {
            TestURLProtocol.install { request in
                let rows = try XCTUnwrap(fixtureRequestBody(request)["messages"] as? [[String: Any]])
                XCTAssertEqual(rows.filter { $0["role"] as? String == "system" }.count, 1)
                XCTAssertEqual(rows.first?["role"] as? String, "system")
                XCTAssertEqual(rows.first?["content"] as? String, CoveyPrompt.render())
                XCTAssertEqual(rows.last?["role"] as? String, "user")
                XCTAssertEqual(rows.last?["content"] as? String, userText)
                return .stream([try fixtureDelta(text: "Covey", finish: "stop"), "[DONE]"])
            }
            var reply = ""
            for try await event in ChatService(client: TestURLProtocol.client()).stream(model: model, credential: "provider-fixture-key", messages: [WireMessage(role: .user, content: userText)], effort: nil) {
                if case .text(let value) = event { reply += value }
            }
            XCTAssertEqual(reply, "Covey")
        }
    }
}
