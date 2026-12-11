import Foundation
import XCTest
@testable import CoveyChatCore

final class PromotionNoticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_700_000)
    /// The auth worker sends `Date.toISOString()`, e.g. 2027-01-01T05:00:00.000Z.
    private static let serverFormat: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func subscription(endsIn interval: TimeInterval, source: String? = "promotion") -> AccountQuotaOverview.Subscription {
        .init(planId: "pro", name: "Pro", expiresAt: Self.serverFormat.string(from: now.addingTimeInterval(interval)),
              source: source, promotionId: "holiday-2026-pro")
    }

    func testShowsOnlyInTheLastTwoDaysOfAPromotion() throws {
        XCTAssertNil(PromotionNotice.evaluate(nil, now: now, dismissed: []))
        XCTAssertNil(PromotionNotice.evaluate(subscription(endsIn: 3 * 86400), now: now, dismissed: []))
        XCTAssertNil(PromotionNotice.evaluate(subscription(endsIn: 3600, source: "legacy"), now: now, dismissed: []), "付费订阅不提示")
        XCTAssertNil(PromotionNotice.evaluate(subscription(endsIn: -1), now: now, dismissed: []))
        let notice = try XCTUnwrap(PromotionNotice.evaluate(subscription(endsIn: 47 * 3600), now: now, dismissed: []))
        XCTAssertEqual(notice.id, "holiday-2026-pro")
        XCTAssertEqual(notice.planName, "Pro")
        XCTAssertNil(PromotionNotice.evaluate(subscription(endsIn: 3600), now: now, dismissed: ["holiday-2026-pro"]), "关闭后不再提示")
    }

    func testDismissedPromotionsAreRemembered() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "promotion-notice-" + UUID().uuidString))
        let preferences = ChatPreferences(defaults: defaults)
        XCTAssertEqual(preferences.dismissedPromotionNotices, [])
        preferences.dismissedPromotionNotices.insert("holiday-2026-pro")
        XCTAssertEqual(ChatPreferences(defaults: defaults).dismissedPromotionNotices, ["holiday-2026-pro"])
    }
}
