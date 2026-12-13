import Foundation

/// What the system surfaces (Live Activity, background task) show about a reply in progress.
struct GenerationContext: Equatable, Sendable {
    let conversationID: UUID
    let title: String
    let modelName: String
}

enum GenerationOutcome: Equatable, Sendable {
    case complete, stopped, failed

    init(status: MessageStatus?) {
        switch status {
        case .complete: self = .complete
        case .stopped: self = .stopped
        default: self = .failed
        }
    }
}

@MainActor
protocol GenerationLifecycle: AnyObject {
    func begin(id: UUID, context: GenerationContext, cancel: @escaping @MainActor () -> Void)
    func received(id: UUID, characters: Int, text: String)
    func finish(id: UUID, outcome: GenerationOutcome, conversationID: UUID?, text: String)
    func updateHistory(_ rows: [ConversationSummary], owner: String?)
}
@MainActor
final class EmptyGenerationLifecycle: GenerationLifecycle {
    func begin(id: UUID, context: GenerationContext, cancel: @escaping @MainActor () -> Void) {}
    func received(id: UUID, characters: Int, text: String) {}
    func finish(id: UUID, outcome: GenerationOutcome, conversationID: UUID?, text: String) {}
    func updateHistory(_ rows: [ConversationSummary], owner: String?) {}
}
