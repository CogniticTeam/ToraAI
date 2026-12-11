import Foundation
import SQLite3
import XCTest
@testable import CoveyChatCore

final class ConversationStoreTests: XCTestCase {
    func testCRUDOrderingAndPagination() async throws {
        let url = try databaseURL()
        let store = try ConversationStore(url: url)
        let initial = try await store.list(owner: "alice")
        XCTAssertTrue(initial.isEmpty)
        let missing = try await store.load(id: UUID(), owner: "alice")
        XCTAssertNil(missing)

        var first = conversation(title: "First", timestamp: 1_000)
        first.messages = [
            ChatMessage(role: .user, text: "Question"),
            ChatMessage(role: .assistant, text: "Hello\nworld", reasoning: "Thinking", status: .stopped, finishReason: "stop")
        ]
        let second = conversation(title: "Second", timestamp: 2_000)
        try await store.save(first)
        try await store.save(second)
        let loaded = try await store.load(id: first.id, owner: "alice")
        XCTAssertEqual(loaded, first)
        let all = try await store.list(owner: "alice")
        XCTAssertEqual(all, [second.summary, first.summary])
        XCTAssertEqual(all.last?.preview, "Hello world")
        let page = try await store.list(owner: "alice", limit: 1, offset: 1)
        XCTAssertEqual(page, [first.summary])
        let empty = try await store.list(owner: "alice", limit: 0)
        XCTAssertTrue(empty.isEmpty)
        let pastEnd = try await store.list(owner: "alice", offset: 20)
        XCTAssertTrue(pastEnd.isEmpty)
        let clamped = try await store.list(owner: "alice", limit: 1, offset: -1)
        XCTAssertEqual(clamped, [second.summary])

        first.title = "Updated"
        first.modelID = "different-model"
        first.reasoningEffort = "high"
        first.messages.append(ChatMessage(role: .assistant, text: "New answer", status: .failed, error: "Interrupted"))
        first.updatedAt = Date(timeIntervalSince1970: 3_000)
        first.revision += 1
        try await store.save(first)
        let updated = try await store.load(id: first.id, owner: "alice")
        XCTAssertEqual(updated, first)
        let reordered = try await store.list(owner: "alice")
        XCTAssertEqual(reordered, [first.summary, second.summary])

        try await store.delete(id: first.id, owner: "alice")
        try await store.delete(id: first.id, owner: "alice")
        let deleted = try await store.load(id: first.id, owner: "alice")
        XCTAssertNil(deleted)
        let remaining = try await store.list(owner: "alice")
        XCTAssertEqual(remaining, [second.summary])
    }

    func testReopenPersistsFullConversationAndPrivateWALDatabase() async throws {
        let url = try databaseURL()
        let item = conversation(title: "持久化 🧠", timestamp: 12_345, revision: 9)
        var first: ConversationStore? = try ConversationStore(url: url)
        try await first?.save(item)
        let journalMode = try sqliteText("PRAGMA journal_mode", at: url)
        XCTAssertEqual(journalMode.lowercased(), "wal")
        let index = try sqliteText("SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'conversations_owner_updated'", at: url)
        XCTAssertEqual(index, "conversations_owner_updated")
        let manager = FileManager.default
        let directoryMode = try manager.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryMode?.intValue, 0o700)
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            XCTAssertTrue(manager.fileExists(atPath: path))
            let mode = try manager.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, 0o600)
        }
        first = nil

        let reopened = try ConversationStore(url: url)
        let loaded = try await reopened.load(id: item.id, owner: item.owner)
        let summaries = try await reopened.list(owner: item.owner)
        XCTAssertEqual(loaded, item)
        XCTAssertEqual(summaries, [item.summary])
    }

    func testMetadataDatesExactlyMatchJSONWithoutEpochConversionRounding() async throws {
        let url = try databaseURL()
        let store = try ConversationStore(url: url)
        var item = conversation(title: "Subsecond precision")
        item.createdAt = Date(timeIntervalSinceReferenceDate: 800_000_000.0000001)
        item.updatedAt = Date(timeIntervalSinceReferenceDate: 800_000_001.0000001)
        try await store.save(item)
        let loaded = try await store.load(id: item.id, owner: item.owner)
        let summaries = try await store.list(owner: item.owner)
        XCTAssertEqual(loaded, item)
        XCTAssertEqual(summaries, [item.summary])
        let reopened = try ConversationStore(url: url)
        let reopenedSummaries = try await reopened.list(owner: item.owner)
        XCTAssertEqual(reopenedSummaries, [item.summary])
    }

    func testOwnerAndIDAreACompositeIdentity() async throws {
        let store = try ConversationStore(url: databaseURL())
        let id = UUID()
        let alice = conversation(id: id, title: "Alice")
        let bob = conversation(id: id, owner: "bob' OR 1=1 --", title: "Bob", revision: 10)
        try await store.save(alice)
        try await store.save(bob)
        let aliceLoaded = try await store.load(id: id, owner: alice.owner)
        let bobLoaded = try await store.load(id: id, owner: bob.owner)
        XCTAssertEqual(aliceLoaded, alice)
        XCTAssertEqual(bobLoaded, bob)
        let stranger = try await store.load(id: id, owner: "stranger")
        let strangerList = try await store.list(owner: "stranger")
        let strangerRename = try await store.rename(id: id, owner: "stranger", title: "Not yours")
        XCTAssertNil(stranger)
        XCTAssertTrue(strangerList.isEmpty)
        XCTAssertNil(strangerRename)
        try await store.clear(owner: "stranger")
        try await store.delete(id: id, owner: "stranger")

        let renamed = try await store.rename(id: id, owner: alice.owner, title: "Alice renamed")
        XCTAssertEqual(renamed?.title, "Alice renamed")
        let bobAfterRename = try await store.load(id: id, owner: bob.owner)
        XCTAssertEqual(bobAfterRename, bob)
        try await store.delete(id: id, owner: alice.owner)
        let bobAfterDelete = try await store.load(id: id, owner: bob.owner)
        XCTAssertEqual(bobAfterDelete, bob)
        try await store.clear(owner: alice.owner)
        let bobAfterClear = try await store.list(owner: bob.owner)
        XCTAssertEqual(bobAfterClear, [bob.summary])
    }

    func testSearchTreatsWildcardsBackslashAndSQLAsLiteralText() async throws {
        let store = try ConversationStore(url: databaseURL())
        let titles = ["100% ready", "100x ready", "snake_case", "snakeXcase", "O'Reilly", "' OR 1=1 --", "back\\slash", "plain"]
        for (index, title) in titles.enumerated() {
            try await store.save(conversation(title: title, timestamp: Double(index)))
        }
        var previewMatch = conversation(title: "Unrelated title")
        previewMatch.messages = [ChatMessage(role: .assistant, text: "A Needle in the preview")]
        try await store.save(previewMatch)
        try await store.save(conversation(owner: "bob", title: "100% ready"))

        let cases: [(String, Set<String>)] = [
            ("%", ["100% ready"]),
            ("_", ["snake_case"]),
            ("\\", ["back\\slash"]),
            ("'", ["O'Reilly", "' OR 1=1 --"]),
            ("' OR 1=1 --", ["' OR 1=1 --"]),
            ("%'; DROP TABLE conversations; --", []),
            ("READY", ["100% ready", "100x ready"]),
            ("needle", ["Unrelated title"])
        ]
        for (query, expected) in cases {
            let results = try await store.list(owner: "alice", query: query)
            XCTAssertEqual(Set(results.map(\.title)), expected, "Query: \(query)")
        }
        let all = try await store.list(owner: "alice")
        XCTAssertEqual(all.count, titles.count + 1)
    }

    func testLargeBodySummariesDoNotReadOrDecodeTheBody() async throws {
        let url = try databaseURL()
        let store = try ConversationStore(url: url)
        var item = conversation(title: "Large body")
        item.messages = [ChatMessage(role: .assistant, text: "First\n" + String(repeating: "你好🧠", count: 200_000))]
        try await store.save(item)
        let loaded = try await store.load(id: item.id, owner: item.owner)
        XCTAssertEqual(loaded, item)
        let summaries = try await store.list(owner: item.owner)
        XCTAssertEqual(summaries, [item.summary])
        XCTAssertEqual(summaries.first?.preview.count, 120)

        // Corrupt only the opaque JSON. Metadata listing must remain independent of JSON decoding.
        try executeSQLite("UPDATE conversations SET body = X'6e6f742d6a736f6e' WHERE owner = ? AND id = ?", at: url, bindings: [item.owner, item.id.uuidString])
        let afterCorruption = try await store.list(owner: item.owner, query: "Large")
        XCTAssertEqual(afterCorruption, [item.summary])
        await assertStorageError { _ = try await store.load(id: item.id, owner: item.owner) }
        await assertStorageError { _ = try await store.rename(id: item.id, owner: item.owner, title: "Cannot decode") }
    }

    func testRenameUpdatesJSONMetadataAndRevisionTogetherAndRejectsLateSaves() async throws {
        let store = try ConversationStore(url: databaseURL())
        let original = conversation(title: "Original", revision: 7)
        try await store.save(original)
        let title = "手动 'Title_%\\\n"
        let renamed = try await store.rename(id: original.id, owner: original.owner, title: title)
        let summary = try XCTUnwrap(renamed)
        let loaded = try await store.load(id: original.id, owner: original.owner)
        var expected = try XCTUnwrap(loaded)
        XCTAssertEqual(expected.title, title)
        XCTAssertEqual(expected.revision, 8)
        XCTAssertEqual(summary, expected.summary)
        XCTAssertEqual(expected.createdAt, original.createdAt)
        XCTAssertGreaterThanOrEqual(expected.updatedAt, original.updatedAt)
        XCTAssertEqual(expected.messages, original.messages)

        try await store.save(original)
        var sameRevision = expected
        sameRevision.title = "Late equal revision"
        try await store.save(sameRevision)
        let afterLateSaves = try await store.load(id: original.id, owner: original.owner)
        XCTAssertEqual(afterLateSaves, expected)
        let metadata = try await store.list(owner: original.owner)
        XCTAssertEqual(metadata, [expected.summary])

        expected.title = "Newer revision"
        expected.revision += 1
        try await store.save(expected)
        let newest = try await store.load(id: original.id, owner: original.owner)
        XCTAssertEqual(newest, expected)
    }

    func testMultipleConnectionsSerializeRenameAndRejectOlderRevisions() async throws {
        let url = try databaseURL()
        let first = try ConversationStore(url: url)
        let second = try ConversationStore(url: url)
        var item = conversation(title: "Initial")
        try await first.save(item)
        item.title = "Revision two"
        item.revision = 2
        try await second.save(item)
        var stale = item
        stale.revision = 1
        stale.title = "Stale"
        try await first.save(stale)

        let id = item.id
        let owner = item.owner
        async let renameA = first.rename(id: id, owner: owner, title: "Rename A")
        async let renameB = second.rename(id: id, owner: owner, title: "Rename B")
        let (resultA, resultB) = try await (renameA, renameB)
        let a = try XCTUnwrap(resultA)
        let b = try XCTUnwrap(resultB)
        XCTAssertEqual(Set([a.revision, b.revision]), [3, 4])
        let loaded = try await first.load(id: item.id, owner: item.owner)
        let newest = try XCTUnwrap(loaded)
        XCTAssertEqual(newest.summary, a.revision > b.revision ? a : b)
        XCTAssertEqual(newest.revision, 4)
    }

    func testDeleteTombstoneSurvivesReopenAndRejectsEvenHigherRevision() async throws {
        let url = try databaseURL()
        var store: ConversationStore? = try ConversationStore(url: url)
        var item = conversation(title: "Delete me", revision: 10)
        try await store?.save(item)
        try await store?.delete(id: item.id, owner: item.owner)
        let renamedDeleted = try await store?.rename(id: item.id, owner: item.owner, title: "Missing")
        XCTAssertNil(renamedDeleted)
        item.revision = Int.max
        item.title = "Late streaming save"
        try await store?.save(item)
        store = nil

        let reopened = try ConversationStore(url: url)
        try await reopened.save(item)
        let loaded = try await reopened.load(id: item.id, owner: item.owner)
        let summaries = try await reopened.list(owner: item.owner)
        XCTAssertNil(loaded)
        XCTAssertTrue(summaries.isEmpty)
        var otherOwner = item
        otherOwner.owner = "bob"
        try await reopened.save(otherOwner)
        let otherLoaded = try await reopened.load(id: item.id, owner: otherOwner.owner)
        XCTAssertEqual(otherLoaded, otherOwner)

        let unknown = conversation(title: "Not yet saved")
        try await reopened.delete(id: unknown.id, owner: unknown.owner)
        try await reopened.save(unknown)
        let deletedBeforeSave = try await reopened.load(id: unknown.id, owner: unknown.owner)
        XCTAssertNil(deletedBeforeSave)
    }

    func testClearRetainsOwnerScopedTombstonesAndAllowsNewIDs() async throws {
        let url = try databaseURL()
        var store: ConversationStore? = try ConversationStore(url: url)
        var one = conversation(title: "One")
        var two = conversation(title: "Two", revision: 3)
        let bob = conversation(id: one.id, owner: "bob", title: "Keep Bob")
        try await store?.save(one)
        try await store?.save(two)
        try await store?.save(bob)
        try await store?.clear(owner: "alice")
        try await store?.clear(owner: "alice")
        one.revision = 10
        two.revision = Int.max
        try await store?.save(one)
        store = nil

        let reopened = try ConversationStore(url: url)
        try await reopened.save(one)
        try await reopened.save(two)
        let cleared = try await reopened.list(owner: "alice")
        let oneLoaded = try await reopened.load(id: one.id, owner: "alice")
        let twoLoaded = try await reopened.load(id: two.id, owner: "alice")
        let bobLoaded = try await reopened.load(id: bob.id, owner: "bob")
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertNil(oneLoaded)
        XCTAssertNil(twoLoaded)
        XCTAssertEqual(bobLoaded, bob)
        let fresh = conversation(title: "New conversation")
        try await reopened.save(fresh)
        let remaining = try await reopened.list(owner: "alice")
        XCTAssertEqual(remaining, [fresh.summary])
    }

    func testFailedWritesAreReportedAndNeverPartiallyUpdateMetadataOrJSON() async throws {
        let url = try databaseURL()
        let store = try ConversationStore(url: url)
        let original = conversation(title: "Original")
        try await store.save(original)
        try executeSQLite("CREATE TRIGGER reject_updates BEFORE UPDATE ON conversations BEGIN SELECT RAISE(ABORT, 'private database diagnostic'); END", at: url)
        var newer = original
        newer.title = "Must not be saved"
        newer.messages = [ChatMessage(role: .assistant, text: "Must not be saved")]
        newer.revision += 1
        await assertStorageError { try await store.save(newer) }
        await assertStorageError { _ = try await store.rename(id: original.id, owner: original.owner, title: "Rename fails") }
        await assertStorageError { try await store.delete(id: original.id, owner: original.owner) }
        await assertStorageError { try await store.clear(owner: original.owner) }
        let loaded = try await store.load(id: original.id, owner: original.owner)
        let summaries = try await store.list(owner: original.owner)
        XCTAssertEqual(loaded, original)
        XCTAssertEqual(summaries, [original.summary])
        try executeSQLite("DROP TRIGGER reject_updates", at: url)
        try await store.save(newer)
        let recovered = try await store.load(id: original.id, owner: original.owner)
        XCTAssertEqual(recovered, newer)
    }

    func testReadErrorsAreNotReturnedAsMissingConversations() async throws {
        let url = try databaseURL()
        let store = try ConversationStore(url: url)
        let item = conversation(title: "Before failure")
        try await store.save(item)
        try executeSQLite("DROP TABLE conversations", at: url)
        await assertStorageError { _ = try await store.list(owner: item.owner) }
        await assertStorageError { _ = try await store.load(id: item.id, owner: item.owner) }
        await assertStorageError { _ = try await store.rename(id: item.id, owner: item.owner, title: "Fail") }
        await assertStorageError { try await store.save(item) }
        await assertStorageError { try await store.delete(id: item.id, owner: item.owner) }
        await assertStorageError { try await store.clear(owner: item.owner) }
    }

    func testRevisionOverflowAndEncodingErrorsAreStorageErrors() async throws {
        let store = try ConversationStore(url: databaseURL())
        let item = conversation(title: "Maximum revision", revision: Int.max)
        try await store.save(item)
        await assertStorageError { _ = try await store.rename(id: item.id, owner: item.owner, title: "Overflow") }
        let loaded = try await store.load(id: item.id, owner: item.owner)
        XCTAssertEqual(loaded, item)
        var invalid = conversation(title: "Invalid date")
        invalid.updatedAt = Date(timeIntervalSince1970: .infinity)
        await assertStorageError { try await store.save(invalid) }
        invalid = conversation(title: "Negative revision", revision: -1)
        await assertStorageError { try await store.save(invalid) }
        let summaries = try await store.list(owner: item.owner)
        XCTAssertEqual(summaries, [item.summary])
    }

    func testInitializationErrorsAreSanitizedStorageErrors() throws {
        let url = try databaseURL()
        let root = url.deletingLastPathComponent().deletingLastPathComponent()
        let blocked = root.appendingPathComponent("blocked")
        try Data("file, not a directory".utf8).write(to: blocked)
        let corrupt = root.appendingPathComponent("corrupt.sqlite")
        try Data("not a sqlite database".utf8).write(to: corrupt)
        for invalidURL in [URL(string: "https://example.com/chat.sqlite")!, blocked.appendingPathComponent("chat.sqlite"), corrupt] {
            XCTAssertThrowsError(try ConversationStore(url: invalidURL)) { error in
                XCTAssertEqual(error as? ChatError, .storage)
                XCTAssertFalse(error.localizedDescription.contains(invalidURL.path))
                XCTAssertFalse(error.localizedDescription.contains("SQL"))
            }
        }
    }

    func testSidebarSearchFindsTheMatchingMessageAndRealMaterialNames() async throws {
        let store = try ConversationStore(url: databaseURL())
        var chat = conversation(title: "问候对话")
        let earlier = ChatMessage(role: .assistant, text: String(repeating: "先聊一会儿。", count: 45) + "你好，今天去哪里？")
        var resources = ChatMessage(role: .user, text: "附件都在这里")
        let document = ChatAttachment(id: UUID(), kind: .file, mimeType: "application/pdf", name: "Sketch%_plan.pdf", byteCount: 250)
        resources.attachments = [document]
        resources.citations = [ChatCitation(url: "https://example.com/guide", title: "参考网页", startIndex: 0, endIndex: 2)]
        chat.messages = [earlier, resources, ChatMessage(role: .tool, text: "私有工具串"), ChatMessage(role: .assistant, text: "无关的最后一条")]
        try await store.save(chat)
        try await store.save(conversation(owner: "another", title: "你好"))
        let short = try await store.sidebarSearch(owner: chat.owner, query: .init(text: "你好"))
        XCTAssertEqual(short.hits.count, 1)
        XCTAssertEqual(short.hits.first?.messageID, earlier.id)
        XCTAssertTrue(short.hits.first?.excerpt.contains("你好") == true)
        let files = try await store.sidebarSearch(owner: chat.owner, query: .init(text: "%_", category: .documents))
        XCTAssertEqual(files.hits.map(\.target), [.file(document)])
        let page = try await store.sidebarSearch(owner: chat.owner, query: .init(text: "参考网", category: .pages))
        XCTAssertEqual(page.hits.first?.messageID, resources.id)
        let privateText = try await store.sidebarSearch(owner: chat.owner, query: .init(text: "私有工具串"))
        XCTAssertTrue(privateText.hits.isEmpty)
        let empty = try await store.sidebarSearch(owner: chat.owner, query: .init())
        XCTAssertTrue(empty.hits.isEmpty)
    }

    func testSidebarPinsPersistAndMaterialPaginationResumesWithinAChat() async throws {
        let url = try databaseURL(), store = try ConversationStore(url: url)
        var chat = conversation(title: "相册")
        chat.messages[0].attachments = (0..<5).map { ChatAttachment(id: UUID(), kind: .image, mimeType: "image/png", name: "照片-\($0).png", byteCount: 12) }
        try await store.save(chat)
        try await store.setPinned(true, id: chat.id, owner: chat.owner)
        let reopened = try ConversationStore(url: url)
        let pins = try await reopened.list(owner: chat.owner, pinnedOnly: true)
        XCTAssertEqual(pins.map(\.id), [chat.id])
        let query = SidebarSearchQuery(text: "照片", category: .images, pinnedOnly: true)
        let first = try await reopened.sidebarSearch(owner: chat.owner, query: query, limit: 2)
        let second = try await reopened.sidebarSearch(owner: chat.owner, query: query, after: try XCTUnwrap(first.next), limit: 2)
        let third = try await reopened.sidebarSearch(owner: chat.owner, query: query, after: try XCTUnwrap(second.next), limit: 2)
        let all = first.hits + second.hits + third.hits
        XCTAssertEqual(all.count, 5)
        XCTAssertEqual(Set(all.map(\.id)).count, 5)
        XCTAssertNil(third.next)
        try await reopened.delete(id: chat.id, owner: chat.owner)
        let remaining = try await store.list(owner: chat.owner, pinnedOnly: true)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testSidebarIndexBackfillsAFileFromAnOlderInstallationAndTracksEdits() async throws {
        let url = try databaseURL(), original = try ConversationStore(url: url)
        var item = conversation(title: "旧记录")
        item.messages[0].attachments = [ChatAttachment(id: UUID(), kind: .file, mimeType: "text/plain", name: "行程资料.txt", byteCount: 30)]
        try await original.save(item)
        try executeSQLite("DELETE FROM local_metadata WHERE key='sidebar_search_v2'", at: url)
        try executeSQLite("UPDATE conversation_search SET text='旧记录' WHERE owner=? AND id=?", at: url, bindings: [item.owner, item.id.uuidString])
        let reopened = try ConversationStore(url: url)
        let query = SidebarSearchQuery(text: "行程资料", category: .documents)
        let backfilled = try await reopened.sidebarSearch(owner: item.owner, query: query)
        XCTAssertEqual(backfilled.hits.first?.title, "行程资料.txt")
        item.revision += 1
        item.messages[0].attachments = []
        try await reopened.save(item)
        let afterEdit = try await reopened.sidebarSearch(owner: item.owner, query: query)
        XCTAssertTrue(afterEdit.hits.isEmpty)
    }

    private func conversation(id: UUID = UUID(), owner: String = "alice", title: String, timestamp: Double = 1_000, revision: Int = 0) -> Conversation {
        Conversation(
            id: id, owner: owner, title: title, modelID: "test-model", reasoningEffort: "medium",
            createdAt: Date(timeIntervalSince1970: timestamp), updatedAt: Date(timeIntervalSince1970: timestamp),
            revision: revision,
            messages: [ChatMessage(role: .user, text: "你好"), ChatMessage(role: .assistant, text: "Hello 🧠", reasoning: "Reasoning")]
        )
    }

    private func databaseURL() throws -> URL {
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let root = temporary.appendingPathComponent("CoveyConversationStoreTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("private", isDirectory: true).appendingPathComponent("chat.sqlite")
    }

    private func assertStorageError(file: StaticString = #filePath, line: UInt = #line, _ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Expected ChatError.storage", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? ChatError, .storage, file: file, line: line)
        }
    }

    private func executeSQLite(_ sql: String, at url: URL, bindings: [String] = []) throws {
        try withSQLiteStatement(sql, at: url, bindings: bindings) { statement in
            guard sqlite3_step(statement) == SQLITE_DONE else { throw ChatError.storage }
        }
    }

    private func sqliteText(_ sql: String, at url: URL) throws -> String {
        try withSQLiteStatement(sql, at: url) { statement in
            guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else {
                throw ChatError.storage
            }
            return String(cString: text)
        }
    }

    private func withSQLiteStatement<T>(_ sql: String, at url: URL, bindings: [String] = [], _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil)
        guard result == SQLITE_OK, let opened = handle else {
            if let handle { sqlite3_close_v2(handle) }
            throw ChatError.storage
        }
        defer { sqlite3_close_v2(opened) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(opened, sql, -1, &statement, nil) == SQLITE_OK, let prepared = statement else {
            if let statement { sqlite3_finalize(statement) }
            throw ChatError.storage
        }
        defer { sqlite3_finalize(prepared) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in bindings.enumerated() {
            let bound = value.withCString { sqlite3_bind_text(prepared, Int32(index + 1), $0, -1, transient) }
            guard bound == SQLITE_OK else { throw ChatError.storage }
        }
        return try body(prepared)
    }
}
