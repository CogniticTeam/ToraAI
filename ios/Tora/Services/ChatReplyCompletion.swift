import Foundation

/// An ephemeral generation event, never restored from conversation history.
struct ChatReplyCompletion: Equatable, Sendable {
    let id: UUID
    let conversationID: UUID
    let messageID: UUID
    let identityGeneration: Int
    var latestUserMessageID: UUID? = nil

    func message(in conversation: Conversation?, identity: Int) -> ChatMessage? {
        guard identity == identityGeneration, let conversation, conversation.id == conversationID,
              let message = conversation.messages.first(where: { $0.id == messageID }),
              message.role == .assistant, message.status == .complete,
              message.finishReason != "content_filter",
              !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let latestUserMessageID {
            guard conversation.messages.last(where: { $0.role == .user })?.id == latestUserMessageID else { return nil }
        } else if conversation.messages.last?.id != messageID { return nil }
        return message
    }
}
