import Foundation
import SQLite3

actor ConversationStore {
    private let database: ConversationDatabase

    init(url: URL) throws {
        database = try ConversationDatabase.open(url: url)
    }

    func list(owner: String, query: String = "", limit: Int = 100, offset: Int = 0) throws -> [ConversationSummary] {
        let pattern = "%" + query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
        return try database.statement(
            """
            SELECT id, title, preview, model_id, created_at, updated_at, revision
            FROM conversations
            WHERE owner = ? AND deleted = 0
              AND (? = '' OR title LIKE ? ESCAPE '\\' OR preview LIKE ? ESCAPE '\\')
            ORDER BY updated_at DESC, id ASC
            LIMIT ? OFFSET ?
            """,
            [.text(owner), .text(query), .text(pattern), .text(pattern), .integer(max(0, limit)), .integer(max(0, offset))]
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
