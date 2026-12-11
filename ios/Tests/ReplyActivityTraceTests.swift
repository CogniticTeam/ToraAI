import XCTest
@testable import CoveyChatCore

final class ReplyActivityTraceTests: XCTestCase {
    private func source(_ name: String) -> ChatCitation { .init(url: "https://example.com/" + name, title: name, startIndex: 0, endIndex: 0) }
    func testThinkingSearchAndBrowsingKeepTheirRealOrderAndIndividualCounts() {
        var trace = ReplyActivityTrace(startedAt: Date(timeIntervalSince1970: 100))
        trace.appendReasoning("先核对"); trace.appendReasoning("资料。")
        trace.record(.init(phase: .searching, query: "资料", operationID: "s1", operation: "search", completed: false))
        trace.record(.init(phase: .complete, sourceCount: 9, operationID: "s1", operation: "search", completed: true, resultCount: 2, citations: [source("a"), source("b")]))
        trace.appendReasoning("继续浏览页面。")
        trace.record(.init(phase: .reading, operationID: "b1", operation: "browse", completed: false))
        trace.record(.init(phase: .complete, sourceCount: 9, operationID: "b1", operation: "browse", completed: true, resultCount: 1, citations: [source("a")]))
        trace.finish(at: Date(timeIntervalSince1970: 108))
        XCTAssertEqual(trace.items.map(\.kind), [.reasoning, .search, .reasoning, .browse])
        XCTAssertEqual(trace.items[0].text, "先核对资料。")
        XCTAssertEqual(trace.items[1].count, 2); XCTAssertEqual(trace.items[3].count, 1)
        XCTAssertEqual(trace.elapsed(at: Date(timeIntervalSince1970: 1000)), 8)
        XCTAssertTrue(trace.items.allSatisfy { !$0.active })
    }
    func testOverlappingCallCompletionDoesNotRemainActiveOrBorrowOtherSources() {
        var trace = ReplyActivityTrace()
        trace.record(.init(phase: .searching, operationID: "s1", operation: "search", completed: false))
        trace.record(.init(phase: .searching, operationID: "s2", operation: "search", completed: false))
        trace.record(.init(phase: .searching, sourceCount: 12, operationID: "s1", operation: "search", completed: true, resultCount: 1, citations: [source("a")]))
        XCTAssertFalse(trace.items[0].active); XCTAssertTrue(trace.items[1].active)
        XCTAssertEqual(trace.items[0].count, 1)
        trace.addSources([source("unassigned")])
        XCTAssertEqual(trace.items[0].citations.map(\.url), [source("a").url])
        XCTAssertTrue(trace.items[1].citations.isEmpty)
    }
    func testAggregateSearchCompletesInPlaceWhenReasoningResumesBeforeCompletion() {
        var trace = ReplyActivityTrace()
        trace.record(.init(phase: .searching))
        trace.appendReasoning("继续核对。")
        trace.record(.init(phase: .complete, sourceCount: 2))
        trace.addSources([source("a"), source("b")])
        XCTAssertEqual(trace.items.map(\.kind), [.search, .reasoning])
        XCTAssertFalse(trace.items[0].active)
        XCTAssertEqual(trace.items[0].citations.count, 2)
    }
    func testAggregateSearchDoesNotInventABrowsedPageCount() {
        var trace = ReplyActivityTrace()
        trace.record(.init(phase: .searching, query: "资料"))
        trace.record(.init(phase: .reading, sourceCount: 11))
        XCTAssertEqual(trace.items[0].count, 11)
        XCTAssertNil(trace.items[1].count)
        XCTAssertFalse(trace.items[0].active)
    }
    func testTraceAndSelectedAnswerVersionRoundTripWithoutMixingVersions() throws {
        var trace = ReplyActivityTrace(startedAt: Date(timeIntervalSince1970: 100))
        trace.appendReasoning("原回答思考"); trace.finish(at: Date(timeIntervalSince1970: 104))
        var message = ChatMessage(role: .assistant, text: "原回答", reasoning: "原回答思考", activityTrace: trace)
        message.beginReplyVersion(modelID: "next")
        XCTAssertNil(message.activityTrace)
        message.text = "新回答"; message.status = .complete
        message.selectReplyVersion(0)
        let restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(restored.activityTrace, trace)
        XCTAssertEqual(restored.text, "原回答")
        XCTAssertEqual(restored.replyVersions?.count, 2)
    }
}
