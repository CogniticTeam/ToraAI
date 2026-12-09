import Foundation
import SQLite3

actor ConversationStore {
    private let database: ConversationDatabase

    init(url: URL) throws {
        database = try ConversationDatabase.open(url: url)
    }

    func list(owner: String, query: String = "", limit: Int = 100, offset: Int = 0, pinnedOnly: Bool = false) throws -> [ConversationSummary] {
        let pattern = "%" + query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
        return try database.statement(
            """
            SELECT id, title, preview, model_id, created_at, updated_at, revision
            FROM conversations
            WHERE owner = ? AND deleted = 0
              \(pinnedOnly ? "AND EXISTS(SELECT 1 FROM sidebar_pins AS p WHERE p.owner=conversations.owner AND p.conversation_id=conversations.id)" : "")
              AND (? = '' OR title LIKE ? ESCAPE '\\' OR preview LIKE ? ESCAPE '\\'
                   OR (? = 1 AND EXISTS(SELECT 1 FROM conversation_search WHERE owner = conversations.owner AND id = conversations.id AND text MATCH ?))
                   OR (? = 0 AND CAST(body AS TEXT) LIKE ? ESCAPE '\\'))
            ORDER BY updated_at DESC, id ASC
            LIMIT ? OFFSET ?
            """,
            [.text(owner), .text(query), .text(pattern), .text(pattern), .integer(query.count >= 3 ? 1 : 0),
             .text("\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""),
             .integer(query.count >= 3 ? 1 : 0), .text(pattern), .integer(max(0, limit)), .integer(max(0, offset))]
        ) { statement in
            var summaries: [ConversationSummary] = []
            while try database.step(statement) {
                guard let id = UUID(uuidString: try database.text(statement, at: 0)) else {
                    throw ChatError.storage
                }
                summaries.append(ConversationSummary(
                    id: id,
                    title: try database.text(statement, at: 1),
                    preview: try database.text(statement, at: 2),
                    modelID: try database.text(statement, at: 3),
                    createdAt: Date(timeIntervalSinceReferenceDate: try database.number(statement, at: 4)),
                    updatedAt: Date(timeIntervalSinceReferenceDate: try database.number(statement, at: 5)),
                    revision: try database.integer(statement, at: 6)
                ))
            }
            return summaries
        }
    }

    func setPinned(_ pinned: Bool, id: UUID, owner: String) throws {
        if pinned {
            try database.execute("""
                INSERT OR IGNORE INTO sidebar_pins(owner, conversation_id)
                SELECT owner, id FROM conversations WHERE owner=? AND id=? AND deleted=0
                """, [.text(owner), .text(id.uuidString)])
        } else {
            try database.execute("DELETE FROM sidebar_pins WHERE owner=? AND conversation_id=?", [.text(owner), .text(id.uuidString)])
        }
    }

    func sidebarSearch(owner: String, query: SidebarSearchQuery, after: SidebarSearchCursor? = nil,
                       limit: Int = 40) throws -> SidebarSearchPage {
        guard query.showsResults, limit > 0 else { return SidebarSearchPage() }
        let term = query.term
        var criteria = ["c.owner=?", "c.deleted=0"]
        var values: [ConversationDatabase.Value] = [.text(owner)]
        if query.pinnedOnly {
            criteria.append("EXISTS(SELECT 1 FROM sidebar_pins p WHERE p.owner=c.owner AND p.conversation_id=c.id)")
        }
        if !term.isEmpty {
            // A trigram MATCH cannot represent a one- or two-character query.
            // instr is literal, including %, _, quotes and backslashes.
            let indexed = term.count >= 3
            criteria.append("c.id IN (SELECT id FROM conversation_search WHERE owner=? AND " +
                            (indexed ? "text MATCH ?)" : "instr(lower(text), lower(?))>0)"))
            values += [.text(owner), .text(indexed ? "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : term)]
        }
        if let after {
            criteria.append("(c.updated_at \(query.oldestFirst ? ">" : "<") ? OR (c.updated_at=? AND c.id>=?))")
            values += [.number(after.updated), .number(after.updated), .text(after.conversation)]
        }
        let sql = """
            SELECT c.id, c.updated_at, c.body FROM conversations c WHERE \(criteria.joined(separator: " AND "))
            ORDER BY c.updated_at \(query.oldestFirst ? "ASC" : "DESC"), c.id ASC
            """
        return try database.statement(sql, values) { statement in
            var page = SidebarSearchPage()
            let decoder = JSONDecoder()
            while try database.step(statement) {
                try Task.checkCancellation()
                let key = try database.text(statement, at: 0)
                let updated = try database.number(statement, at: 1)
                let conversation = try decoder.decode(Conversation.self, from: database.blob(statement, at: 2))
                guard conversation.owner == owner, conversation.id.uuidString == key else { throw ChatError.storage }
                let skip = after?.conversation == key && after?.updated == updated ? after?.item ?? 0 : 0
                for (index, hit) in conversation.searchHits(for: query).enumerated().dropFirst(skip) {
                    if page.hits.count == limit {
                        page.next = SidebarSearchCursor(updated: updated, conversation: key, item: index)
                        return page
                    }
                    page.hits.append(hit)
                }
            }
            return page
        }
    }

    func load(id: UUID, owner: String) throws -> Conversation? {
        try database.statement(
            "SELECT body FROM conversations WHERE owner = ? AND id = ? AND deleted = 0",
            [.text(owner), .text(id.uuidString)]
        ) { statement in
            guard try database.step(statement) else { return nil }
            let body = try database.blob(statement, at: 0)
            let conversation: Conversation
            do {
                conversation = try JSONDecoder().decode(Conversation.self, from: body)
            } catch {
                throw ChatError.storage
            }
            guard conversation.id == id, conversation.owner == owner else { throw ChatError.storage }
            // Stepping through DONE also surfaces read errors instead of treating them as a missing row.
            guard try !database.step(statement) else { throw ChatError.storage }
            return conversation
        }
    }

    func save(_ conversation: Conversation) throws {
        guard conversation.revision >= 0 else { throw ChatError.storage }
        let body: Data
        do {
            body = try JSONEncoder().encode(conversation)
        } catch {
            throw ChatError.storage
        }
        let summary = conversation.summary
        // A deleted row is a permanent tombstone. Even a higher revision must not resurrect its ID.
        try database.execute(
            """
            INSERT INTO conversations
                (owner, id, title, preview, model_id, created_at, updated_at, revision, body, deleted)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
            ON CONFLICT(owner, id) DO UPDATE SET
                title = excluded.title,
                preview = excluded.preview,
                model_id = excluded.model_id,
                created_at = excluded.created_at,
                updated_at = excluded.updated_at,
                revision = excluded.revision,
                body = excluded.body
            WHERE conversations.deleted = 0 AND excluded.revision > conversations.revision
            """,
            [
                .text(conversation.owner), .text(conversation.id.uuidString), .text(summary.title),
                .text(summary.preview), .text(summary.modelID),
                // Match Codable's reference-date epoch without a lossy round trip through Unix time.
                .number(summary.createdAt.timeIntervalSinceReferenceDate), .number(summary.updatedAt.timeIntervalSinceReferenceDate),
                .integer(summary.revision), .blob(body)
            ]
        )
    }

    func rename(id: UUID, owner: String, title: String) throws -> ConversationSummary? {
        // The write lock covers read/modify/write, including other connections to the same database.
        try database.transaction {
            guard var conversation = try load(id: id, owner: owner) else { return nil }
            let (revision, overflow) = conversation.revision.addingReportingOverflow(1)
            guard !overflow else { throw ChatError.storage }
            conversation.title = title
            conversation.userRenamed = true
            conversation.revision = revision
            conversation.updatedAt = max(Date(), conversation.updatedAt)
            try save(conversation)
            return conversation.summary
        }
    }

    func delete(id: UUID, owner: String) throws {
        try database.execute(
            """
            INSERT INTO conversations
                (owner, id, title, preview, model_id, created_at, updated_at, revision, body, deleted)
            VALUES (?, ?, '', '', '', 0, 0, 0, NULL, 1)
            ON CONFLICT(owner, id) DO UPDATE SET
                title = '', preview = '', model_id = '', body = NULL, deleted = 1
            """,
            [.text(owner), .text(id.uuidString)]
        )
    }

    func renameIfUnchanged(id: UUID, owner: String, title: String, revision: Int, replacement: String) throws -> Conversation? {
        try database.transaction {
            guard var current = try load(id: id, owner: owner), current.title == title, current.revision == revision else { return nil }
            current.title = replacement
            let (nextRevision, overflow) = current.revision.addingReportingOverflow(1)
            guard !overflow else { throw ChatError.storage }
            current.revision = nextRevision
            try save(current)
            return current
        }
    }

    func deletedIDs(owner: String) throws -> [UUID] {
        try database.statement("SELECT id FROM conversations WHERE owner=? AND deleted=1", [.text(owner)]) { statement in
            var result: [UUID] = []
            while try database.step(statement) { if let id = UUID(uuidString: try database.text(statement, at: 0)) { result.append(id) } }
            return result
        }
    }

    func clear(owner: String) throws {
        // Keep the IDs on disk: removing rows would allow an in-flight save to bring them back.
        try database.execute(
            """
            UPDATE conversations SET title = '', preview = '', model_id = '', body = NULL, deleted = 1
            WHERE owner = ? AND deleted = 0
            """,
            [.text(owner)]
        )
    }
}

private final class ConversationDatabase {
    enum Value {
        case text(String)
        case integer(Int)
        case number(Double)
        case blob(Data)
    }

    private let handle: OpaquePointer

    private init(handle: OpaquePointer) {
        self.handle = handle
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    static func open(url: URL) throws -> ConversationDatabase {
        do {
            guard url.isFileURL, !url.hasDirectoryPath, !url.path.contains("\0") else {
                throw ChatError.storage
            }
            let manager = FileManager.default
            let directory = url.deletingLastPathComponent()
            var directoryAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            var fileAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
            #if os(iOS)
            directoryAttributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
            fileAttributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
            #endif
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: directoryAttributes)
            try manager.setAttributes(directoryAttributes, ofItemAtPath: directory.path)

            var handle: OpaquePointer?
            let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
            guard result == SQLITE_OK, let openedHandle = handle else {
                if let handle { sqlite3_close_v2(handle) }
                throw ChatError.storage
            }
            let database = ConversationDatabase(handle: openedHandle)
            try manager.setAttributes(fileAttributes, ofItemAtPath: url.path)
            guard sqlite3_busy_timeout(openedHandle, 5_000) == SQLITE_OK else { throw ChatError.storage }
            try database.statement("PRAGMA journal_mode = WAL") { statement in
                guard try database.step(statement), try database.text(statement, at: 0).lowercased() == "wal",
                      try !database.step(statement) else { throw ChatError.storage }
            }
            try database.execute("PRAGMA synchronous = FULL")
            try database.statement("PRAGMA secure_delete = ON") { _ = try database.step($0) }
            try database.transaction {
                try database.execute("""
                    CREATE TABLE IF NOT EXISTS conversations (
                        owner TEXT NOT NULL,
                        id TEXT NOT NULL,
                        title TEXT NOT NULL,
                        preview TEXT NOT NULL,
                        model_id TEXT NOT NULL,
                        created_at REAL NOT NULL,
                        updated_at REAL NOT NULL,
                        revision INTEGER NOT NULL CHECK (revision >= 0),
                        body BLOB,
                        deleted INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
                        PRIMARY KEY (owner, id),
                        CHECK ((deleted = 0 AND body IS NOT NULL) OR (deleted = 1 AND body IS NULL))
                    )
                    """)
                try database.execute("""
                    CREATE INDEX IF NOT EXISTS conversations_owner_updated
                    ON conversations (owner, updated_at DESC, id ASC) WHERE deleted = 0
                    """)
            }
            // SQLite inherits the database's mode for sidecars; apply protection to existing ones as well.
            for path in [url.path + "-wal", url.path + "-shm"] where manager.fileExists(atPath: path) {
                try manager.setAttributes(fileAttributes, ofItemAtPath: path)
            }
            try database.transaction {
                try database.execute("CREATE VIRTUAL TABLE IF NOT EXISTS conversation_search USING fts5(owner UNINDEXED, id UNINDEXED, text, tokenize='trigram')")
                try database.execute("CREATE TABLE IF NOT EXISTS local_metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
                try database.execute("CREATE TABLE IF NOT EXISTS sidebar_pins(owner TEXT NOT NULL, conversation_id TEXT NOT NULL, PRIMARY KEY(owner,conversation_id))")
                try database.execute("""
                    CREATE TRIGGER IF NOT EXISTS remove_deleted_sidebar_pin AFTER UPDATE OF deleted ON conversations
                    WHEN new.deleted=1 BEGIN DELETE FROM sidebar_pins WHERE owner=new.owner AND conversation_id=new.id; END
                    """)
                let needsIndex = try database.statement("SELECT 1 FROM local_metadata WHERE key='sidebar_search_v2'") {
                    try !database.step($0)
                }
                if needsIndex {
                    // The index is derived from the conversation bodies. Rebuild and
                    // switch both triggers together, including for pre-existing chats.
                    func indexedText(_ row: String) -> String {
                        let messages = "json_each(CAST(\(row).body AS TEXT),'$.messages') AS m"
                        let visible = "json_extract(m.value,'$.role') IN ('user','assistant')"
                        return """
                            \(row).title || ' ' || COALESCE((SELECT group_concat(piece,' ') FROM (
                                SELECT json_extract(m.value,'$.text') AS piece FROM \(messages) WHERE \(visible)
                                UNION ALL SELECT json_extract(a.value,'$.name') FROM \(messages),
                                    json_each(m.value,'$.attachments') AS a WHERE \(visible)
                                UNION ALL SELECT COALESCE(json_extract(p.value,'$.title'),'') || ' ' || COALESCE(json_extract(p.value,'$.url'),'')
                                    FROM \(messages), json_each(m.value,'$.citations') AS p WHERE \(visible)
                            )), '')
                            """
                    }
                    try database.execute("DROP TRIGGER IF EXISTS conversation_search_insert")
                    try database.execute("DROP TRIGGER IF EXISTS conversation_search_update")
                    try database.execute("DELETE FROM conversation_search")
                    try database.execute("""
                        INSERT INTO conversation_search(owner,id,text)
                        SELECT c.owner,c.id,\(indexedText("c")) FROM conversations c WHERE c.deleted=0 AND json_valid(CAST(c.body AS TEXT))
                        """)
                    try database.execute("""
                        CREATE TRIGGER conversation_search_insert AFTER INSERT ON conversations
                        WHEN new.deleted=0 AND json_valid(CAST(new.body AS TEXT)) BEGIN
                          INSERT INTO conversation_search(owner,id,text) VALUES(new.owner,new.id,\(indexedText("new")));
                        END
                        """)
                    try database.execute("""
                        CREATE TRIGGER conversation_search_update AFTER UPDATE ON conversations BEGIN
                          DELETE FROM conversation_search WHERE owner=old.owner AND id=old.id;
                          INSERT INTO conversation_search(owner,id,text)
                          SELECT new.owner,new.id,\(indexedText("new")) WHERE new.deleted=0 AND json_valid(CAST(new.body AS TEXT));
                        END
                        """)
                    try database.execute("INSERT OR IGNORE INTO local_metadata(key,value) VALUES('message_fts_v1','1'),('sidebar_search_v2','1')")
                }
            }
            return database
        } catch {
            // Never expose an account identifier, filesystem path, SQL, or SQLite diagnostic to the UI.
            throw ChatError.storage
        }
    }

    func statement<T>(_ sql: String, _ values: [Value] = [], body: (OpaquePointer) throws -> T) throws -> T {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
            if let prepared { sqlite3_finalize(prepared) }
            throw ChatError.storage
        }
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_bind_parameter_count(prepared) == Int32(values.count) else { throw ChatError.storage }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let text):
                guard let count = Int32(exactly: text.utf8.count) else { throw ChatError.storage }
                result = text.withCString { sqlite3_bind_text(prepared, index, $0, count, transient) }
            case .integer(let number):
                result = sqlite3_bind_int64(prepared, index, Int64(number))
            case .number(let number):
                guard number.isFinite else { throw ChatError.storage }
                result = sqlite3_bind_double(prepared, index, number)
            case .blob(let data):
                result = data.withUnsafeBytes {
                    sqlite3_bind_blob64(prepared, index, $0.baseAddress, sqlite3_uint64($0.count), transient)
                }
            }
            guard result == SQLITE_OK else { throw ChatError.storage }
        }
        return try body(prepared)
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        try statement(sql, values) { statement in
            guard try !step(statement) else { throw ChatError.storage }
        }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            // A failed rollback is also a storage error; neither failure is silently reported as success.
            guard sqlite3_exec(handle, "ROLLBACK", nil, nil, nil) == SQLITE_OK else { throw ChatError.storage }
            throw ChatError.storage
        }
    }

    func step(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw ChatError.storage
        }
    }

    func text(_ statement: OpaquePointer, at column: Int32) throws -> String {
        guard sqlite3_column_type(statement, column) == SQLITE_TEXT,
              let bytes = sqlite3_column_text(statement, column),
              let text = String(bytes: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(statement, column))), encoding: .utf8)
        else { throw ChatError.storage }
        return text
    }

    func integer(_ statement: OpaquePointer, at column: Int32) throws -> Int {
        guard sqlite3_column_type(statement, column) == SQLITE_INTEGER,
              let number = Int(exactly: sqlite3_column_int64(statement, column)), number >= 0
        else { throw ChatError.storage }
        return number
    }

    func number(_ statement: OpaquePointer, at column: Int32) throws -> Double {
        let type = sqlite3_column_type(statement, column)
        guard type == SQLITE_FLOAT || type == SQLITE_INTEGER else { throw ChatError.storage }
        let number = sqlite3_column_double(statement, column)
        guard number.isFinite else { throw ChatError.storage }
        return number
    }

    func blob(_ statement: OpaquePointer, at column: Int32) throws -> Data {
        guard sqlite3_column_type(statement, column) == SQLITE_BLOB,
              let bytes = sqlite3_column_blob(statement, column) else { throw ChatError.storage }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
    }
}
