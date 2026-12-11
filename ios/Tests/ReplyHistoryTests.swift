import XCTest
@testable import CoveyChatCore

final class ReplyHistoryTests: XCTestCase {
    func testVersionsKeepReasoningSourcesAndFeedbackAcrossSelectionAndCodableRoundTrip() throws {
        let source = ChatCitation(url: "https://example.com/old", title: "Old source", startIndex: 0, endIndex: 1)
        var reply = ChatMessage(role: .assistant, text: "旧答案", reasoning: "旧思考", citations: [source])
        let original = reply.id
        reply.feedback = ReplyFeedback(rating: 1, reasons: [], comment: "", receiptID: UUID().uuidString, submittedAt: Date())
        reply.beginReplyVersion(modelID: "new-model")
        XCTAssertEqual(reply.replyVersionCount, 2)
        XCTAssertNotEqual(reply.replyVersionID, original)
        reply.text = "新答案"; reply.reasoning = "新思考"; reply.status = .complete
        reply.synchronizeReplyVersion()
        reply.selectReplyVersion(0)
        XCTAssertEqual(reply.text, "旧答案"); XCTAssertEqual(reply.reasoning, "旧思考")
        XCTAssertEqual(reply.citations, [source]); XCTAssertEqual(reply.feedback?.rating, 1)
        var restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(reply))
        XCTAssertEqual(restored, reply)
        restored.selectReplyVersion(1)
        XCTAssertEqual(restored.text, "新答案"); XCTAssertEqual(restored.reasoning, "新思考")
        XCTAssertNil(restored.feedback)
        restored.beginReplyVersion(modelID: "third")
        XCTAssertEqual(restored.replyVersionCount, 3)
    }

    func testLegacyMessagesNeedNoMigrationAndAllVersionImagesRemainReferenced() throws {
        let message = ChatMessage(role: .assistant, text: "Legacy answer")
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.replyVersionCount, 1); XCTAssertEqual(decoded.replyVersionID, decoded.id)
        var reply = decoded
        let first = UUID(), second = UUID()
        reply.imageID = first
        reply.beginReplyVersion(modelID: "image")
        reply.imageID = second; reply.status = .complete; reply.synchronizeReplyVersion()
        XCTAssertEqual(Set(reply.referencedReplyImageIDs), Set([first, second]))
    }
}
