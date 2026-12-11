import Foundation

/// The in-app reminder shown near the end of free promotional access (such as the 2026 holiday Pro).
struct PromotionNotice: Equatable, Sendable {
    /// How long before the end the reminder appears.
    static let lead: TimeInterval = 48 * 3600

    let id: String
    let planName: String
    let endsAt: Date

    /// Nil unless the account's current access is a promotion that ends within `lead` and the
    /// person has not closed this promotion's reminder.
    static func evaluate(_ subscription: AccountQuotaOverview.Subscription?, now: Date = Date(), dismissed: Set<String>) -> PromotionNotice? {
        guard let subscription, subscription.isPromotion,
              let end = parse(subscription.expiresAt), end > now, end.timeIntervalSince(now) <= lead else { return nil }
        let id = subscription.promotionId ?? subscription.planId + "@" + subscription.expiresAt
        guard !dismissed.contains(id) else { return nil }
        return PromotionNotice(id: id, planName: subscription.name ?? subscription.planId.capitalized, endsAt: end)
    }

    static func parse(_ value: String) -> Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }

    /// "免费 Pro 将在 X 后结束", with hours under a day and days otherwise.
    func message(now: Date = Date()) -> String {
        let hours = max(1, Int(ceil(endsAt.timeIntervalSince(now) / 3600)))
        return hours < 24
            ? L10n.text("免费 \(planName) 将在 \(hours) 小时后结束")
            : L10n.text("免费 \(planName) 将在 \(Int(ceil(Double(hours) / 24))) 天后结束")
    }
}
