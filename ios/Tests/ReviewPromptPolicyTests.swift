import Foundation
import XCTest
@testable import CoveyChatCore

final class ReviewPromptPolicyTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = "review-policy-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func testWaitsForEnoughRepliesAcrossSeveralDays() {
        let policy = ReviewPromptPolicy(defaults: freshDefaults())
        let start = Date(timeIntervalSince1970: 1_000_000)
        policy.recordUse(now: start)
        for _ in 0..<ReviewPromptPolicy.minimumCompletedReplies { policy.recordCompletedReply(now: start) }
        XCTAssertFalse(policy.shouldPromptAfterReply(now: start.addingTimeInterval(86_400)), "used for only one day")
        XCTAssertTrue(policy.shouldPromptAfterReply(now: start.addingTimeInterval(4 * 86_400)))
    }

    func testTooFewRepliesNeverPrompts() {
        let policy = ReviewPromptPolicy(defaults: freshDefaults())
        let start = Date(timeIntervalSince1970: 1_000_000)
        policy.recordCompletedReply(now: start)
        XCTAssertFalse(policy.shouldPromptAfterReply(now: start.addingTimeInterval(30 * 86_400)))
    }

    func testPromptingStartsACooldownAndResetsTheReplyCount() {
        let policy = ReviewPromptPolicy(defaults: freshDefaults())
        let start = Date(timeIntervalSince1970: 1_000_000)
        policy.recordUse(now: start)
        for _ in 0..<20 { policy.recordCompletedReply(now: start) }
        let asked = start.addingTimeInterval(5 * 86_400)
        policy.markPrompted(now: asked)
        XCTAssertEqual(policy.completedReplies, 0)
        XCTAssertFalse(policy.shouldPromptAfterPurchase(now: asked.addingTimeInterval(30 * 86_400)))
        for _ in 0..<20 { policy.recordCompletedReply(now: asked) }
        XCTAssertFalse(policy.shouldPromptAfterReply(now: asked.addingTimeInterval(60 * 86_400)))
        XCTAssertTrue(policy.shouldPromptAfterReply(now: asked.addingTimeInterval(121 * 86_400)))
    }

    func testPurchaseCanPromptOnFirstUse() {
        let policy = ReviewPromptPolicy(defaults: freshDefaults())
        XCTAssertTrue(policy.shouldPromptAfterPurchase())
    }
}
