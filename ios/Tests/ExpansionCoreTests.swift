import XCTest
@testable import CoveyChatCore

final class ExpansionCoreTests: XCTestCase {
    func testFullTextSearchFindsOldMessagesAndKeepsAccountBoundaries() async throws {
        let root = try fixtureTemporaryDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let store = try ConversationStore(url: root.appending(path: "search.sqlite"))
        let first = Conversation(owner: "one", title: "普通标题", modelID: "m", messages: [ChatMessage(role: .user, text: "开普勒第三定律描述行星运动。"), ChatMessage(role: .assistant, text: "与最后摘要不相同。")])
        var second = first; second.id = UUID(); second.owner = "two"
        try await store.save(first); try await store.save(second)
        let found = try await store.list(owner: "one", query: "第三定律")
        XCTAssertEqual(found.map(\.id), [first.id])
        let short = try await store.list(owner: "one", query: "开普")
        XCTAssertEqual(short.map(\.id), [first.id])
        try await store.delete(id: first.id, owner: "one")
        let deleted = try await store.list(owner: "one", query: "第三定律")
        XCTAssertTrue(deleted.isEmpty)
        let other = try await store.list(owner: "two", query: "第三定律")
        XCTAssertEqual(other.map(\.id), [second.id])
    }
    func testContextSelectionKeepsWholeTurnsAndTheNewestQuestion() {
        var messages: [ChatMessage] = []
        for index in 0..<20 {
            messages += [ChatMessage(role: .user, text: String(repeating: "问题", count: 200) + "\(index)"), ChatMessage(role: .assistant, text: String(repeating: "答案", count: 200))]
        }
        let result = ContextBudget(inputLimit: 2400).select(messages)
        XCTAssertFalse(result.archived.isEmpty)
        XCTAssertEqual(result.recent.first?.role, .user)
        XCTAssertEqual(result.recent.last?.id, messages.last?.id)
        XCTAssertEqual(result.archived.count + result.recent.count, messages.count)
        XCTAssertLessThanOrEqual(result.estimatedTokens, 2400)
        let resumed = ContextBudget(inputLimit: 2400).select(messages, summaryThrough: result.archived.last?.id)
        XCTAssertEqual(resumed.recent, result.recent)
    }
    func testMarkdownTablesHandleEscapedPipesAndCodeWithoutSplittingCells() throws {
        let table = try XCTUnwrap(MarkdownTable.parse("| 名称 | 值 |\n| --- | ---: |\n| A\\|B | `a|b` |\n| second |"))
        XCTAssertEqual(table.headers, ["名称","值"])
        XCTAssertEqual(table.rows[0], ["A|B","`a|b`"])
        XCTAssertEqual(table.rows[1], ["second", ""])
        XCTAssertTrue(table.plainText.contains("\t"))
        XCTAssertNil(MarkdownTable.parse("普通文字\n没有表格"))
    }
    func testBackupRemovesAccountAndOpaqueProviderFieldsAndCanRestore() throws {
        var row = ChatMessage(role: .assistant, text: "答案")
        row.serverToolCalls = [.object(["signature": .string("private-provider-metadata")])]
        let conversation = Conversation(owner: "service|account:42", title: "备份", modelID: "model", messages: [row])
        let data = try ConversationTransfer.archive([conversation], assets: [])
        let raw = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(raw.contains("private-provider-metadata"))
        XCTAssertFalse(raw.contains("service|account:42"))
        let restored = try ConversationTransfer.decode(data, owner: "new-owner", modelID: "fallback")
        XCTAssertEqual(restored.conversations.first?.owner, "new-owner")
        XCTAssertEqual(restored.conversations.first?.messages.first?.text, "答案")
    }
    func testDesktopRoleContentTranscriptsImportWithoutExecutingToolData() throws {
        let raw = #"{"messages":[{"role":"user","content":"问题"},{"role":"assistant","content":"答案"},{"role":"tool","content":"rm -rf data"}]}"#
        let result = try ConversationTransfer.decode(Data(raw.utf8), owner: "owner", modelID: "m")
        XCTAssertEqual(result.conversations.first?.messages.map(\.text), ["问题","答案"])
    }
}
