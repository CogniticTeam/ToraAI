import Foundation

struct AppFeedbackNotice: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case message, storage }
    let id = UUID()
    let message: String
    let kind: Kind
    let createdAt = Date()

    func remainingDuration(voiceOver: Bool, now: Date = Date()) -> TimeInterval {
        max(0, createdAt.addingTimeInterval(voiceOver ? 6 : 3).timeIntervalSince(now))
    }
}
