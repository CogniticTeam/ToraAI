import XCTest
@testable import CoveyChatCore

final class MessageScrollMotionTests: XCTestCase {
    func testTravelSettlesWithoutOvershootingInEitherDirection() {
        for (start, target) in [(0.0, 6000.0), (4000.0, 100.0)] {
            var motion = MessageScrollMotion(position: start, distance: target - start)
            var previous = start
            for _ in 0..<240 {
                let y = motion.advance(target: target, elapsed: 1.0 / 120)
                XCTAssertTrue(y >= min(start, target) - 0.001 && y <= max(start, target) + 0.001)
                XCTAssertTrue(target > start ? y >= previous : y <= previous)
                previous = y
            }
            XCTAssertTrue(motion.settled(at: target))
        }
    }
    func testMotionHasTheSameTimingAt60And120Hz() {
        var low = MessageScrollMotion(position: 0, distance: 3000)
        var high = low
        for _ in 0..<60 {
            _ = low.advance(target: 3000, elapsed: 1.0 / 60)
            _ = high.advance(target: 3000, elapsed: 1.0 / 120)
            _ = high.advance(target: 3000, elapsed: 1.0 / 120)
            XCTAssertEqual(low.position, high.position, accuracy: 0.0001)
        }
    }
    func testNewStreamingContentDoesNotSnapTheViewportToTheNewTarget() {
        var motion = MessageScrollMotion(position: 0, distance: 1000)
        for _ in 0..<100 { _ = motion.advance(target: 1000, elapsed: 1.0 / 120) }
        let before = motion.position
        let after = motion.advance(target: 1400, elapsed: 1.0 / 120)
        XCTAssertGreaterThan(after, before)
        XCTAssertLessThan(after - before, 15)
        for _ in 0..<240 { _ = motion.advance(target: 1400, elapsed: 1.0 / 120) }
        XCTAssertTrue(motion.settled(at: 1400))
    }
}
