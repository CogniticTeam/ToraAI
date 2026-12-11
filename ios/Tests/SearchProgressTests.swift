import XCTest
@testable import CoveyChatCore
final class SearchProgressTests: XCTestCase {
    func testActualSearchEventsTrackQueryAndCompletedSources() {
        var tracker = DeepSeekSearchTracker()
        let call: JSONValue = .object(["id": .string("s1"), "action": .object(["type": .string("search"), "queries": .array([.string("weather")])])])
        XCTAssertEqual(tracker.consume(type: "call_started", step: 0, call: call)?.query, "weather")
        let completed: JSONValue = .object(["id": .string("s1"), "status": .string("completed"), "sources": .array([.object(["url": .string("https://example.com")])])])
        let result = tracker.consume(type: "call_completed", step: 0, call: completed)
        XCTAssertEqual(result?.phase, .complete); XCTAssertEqual(result?.sourceCount, 1)
    }
    func testBrowsingRetainsItsOwnKindAndActualPageReferences() {
        var tracker = DeepSeekSearchTracker()
        let started: JSONValue = .object(["id": .string("b1"), "action": .object(["type": .string("open")])])
        XCTAssertEqual(tracker.consume(type: "call_started", step: 1, call: started)?.operation, "browse")
        let page: JSONValue = .object(["url": .string("https://example.com/a"), "title": .string("页面甲")])
        let second: JSONValue = .object(["url": .string("https://example.org/b")])
        let finished: JSONValue = .object(["id": .string("b1"), "status": .string("completed"), "sources": .array([page, second]), "page": page])
        let result = tracker.consume(type: "call_completed", step: 1, call: finished)
        XCTAssertEqual(result?.operation, "browse")
        XCTAssertEqual(result?.resultCount, 2)
        XCTAssertEqual(result?.citations?.count, 2)
        XCTAssertEqual(result?.completed, true)
    }

}
