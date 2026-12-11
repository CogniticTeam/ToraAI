import Foundation

/// Decides when Covey may ask for an App Store rating: only after the person has had real value
/// from the app, never twice in a short time. iOS itself still limits the prompt to three times a year.
struct ReviewPromptPolicy {
    static let minimumCompletedReplies = 8
    static let minimumDaysSinceFirstUse: TimeInterval = 3 * 86_400
    static let cooldown: TimeInterval = 120 * 86_400

    private enum Key {
        static let firstUse = "review.firstUse"
        static let completedReplies = "review.completedReplies"
        static let lastPrompt = "review.lastPrompt"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var completedReplies: Int { defaults.integer(forKey: Key.completedReplies) }

    func recordUse(now: Date = Date()) {
        if defaults.object(forKey: Key.firstUse) == nil { defaults.set(now, forKey: Key.firstUse) }
    }

    func recordCompletedReply(now: Date = Date()) {
        recordUse(now: now)
        defaults.set(completedReplies + 1, forKey: Key.completedReplies)
    }

    /// After a successful reply: enough replies, used across several days, and not asked recently.
    func shouldPromptAfterReply(now: Date = Date()) -> Bool {
        guard completedReplies >= Self.minimumCompletedReplies,
              let firstUse = defaults.object(forKey: Key.firstUse) as? Date,
              now.timeIntervalSince(firstUse) >= Self.minimumDaysSinceFirstUse else { return false }
        return cooledDown(now: now)
    }

    /// After a subscription is activated and the person has closed the subscription page.
    func shouldPromptAfterPurchase(now: Date = Date()) -> Bool { cooledDown(now: now) }

    func markPrompted(now: Date = Date()) {
        defaults.set(now, forKey: Key.lastPrompt)
        defaults.set(0, forKey: Key.completedReplies)
    }

    private func cooledDown(now: Date) -> Bool {
        guard let last = defaults.object(forKey: Key.lastPrompt) as? Date else { return true }
        return now.timeIntervalSince(last) >= Self.cooldown
    }
}
