import XCTest
@testable import CoveyChatCore

final class ChatReplyCompletionTests: XCTestCase {
    func testCompletionBelongsOnlyToItsCurrentAccountConversationAndLatestReply() {
        let reply = ChatMessage(role: .assistant, text: "新回答")
        var conversation = Conversation(owner: "account:42", title: "测试", modelID: "test", messages: [reply])
        let event = ChatReplyCompletion(id: UUID(), conversationID: conversation.id, messageID: reply.id, identityGeneration: 3)
        XCTAssertEqual(event.message(in: conversation, identity: 3), reply)
        XCTAssertNil(event.message(in: conversation, identity: 4))
        XCTAssertNil(event.message(in: nil, identity: 3))
        var another = conversation; another.id = UUID()
        XCTAssertNil(event.message(in: another, identity: 3))
        conversation.messages.append(ChatMessage(role: .user, text: "后续问题"))
        XCTAssertNil(event.message(in: conversation, identity: 3))
    }

    func testIncompleteFilteredAndEmptyRepliesCannotBeReadAutomatically() {
        var reply = ChatMessage(role: .assistant, text: "回答")
        var conversation = Conversation(owner: "account:42", title: "测试", modelID: "test", messages: [reply])
        let event = ChatReplyCompletion(id: UUID(), conversationID: conversation.id, messageID: reply.id, identityGeneration: 1)
        for status in [MessageStatus.streaming, .failed, .stopped] {
            reply.status = status; conversation.messages = [reply]
            XCTAssertNil(event.message(in: conversation, identity: 1))
        }
        reply.status = .complete; reply.finishReason = "content_filter"; conversation.messages = [reply]
        XCTAssertNil(event.message(in: conversation, identity: 1))
        reply.finishReason = "stop"; reply.text = " \n "; conversation.messages = [reply]
        XCTAssertNil(event.message(in: conversation, identity: 1))
        reply.role = .user; reply.text = "用户内容"; conversation.messages = [reply]
        XCTAssertNil(event.message(in: conversation, identity: 1))
    }
}
