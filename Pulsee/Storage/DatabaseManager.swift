import Foundation
import SQLite3

public enum DatabaseError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executionFailed(String)
    case prepareFailed(String)
    case stepFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "Failed to open SQLite database: \(msg)"
        case .executionFailed(let msg): return "SQLite execution error: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare error: \(msg)"
        case .stepFailed(let msg): return "SQLite step error: \(msg)"
        }
    }
}

/// Local SQLite + FTS5 storage engine stored at `~/Library/Application Support/Pulsee/pulsee.db`.
/// Raw screenshot images are NEVER stored—only extracted text and lightweight metadata.
public actor DatabaseManager {
    private static var transientDestructor: sqlite3_destructor_type {
        unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    }
    private static let schemaVersion: Int32 = 1

    private var db: OpaquePointer?
    public let databasePath: String

    // SQLite DDL extracted as static constants so migrations and automated schema audits share the exact SQL.
    public static let migrationV1SQL: String = """
    CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        started_at REAL NOT NULL,
        ended_at REAL,
        mode TEXT NOT NULL,
        title TEXT NOT NULL,
        notes_markdown TEXT NOT NULL DEFAULT ''
    );

    CREATE TABLE IF NOT EXISTS transcript_chunks (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL,
        speaker TEXT NOT NULL,
        text TEXT NOT NULL,
        started_at REAL NOT NULL,
        ended_at REAL NOT NULL,
        confidence REAL NOT NULL DEFAULT 1.0,
        model_id TEXT NOT NULL DEFAULT '',
        FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE CASCADE
    );

    CREATE TABLE IF NOT EXISTS screen_events (
        id TEXT PRIMARY KEY,
        session_id TEXT,
        app_bundle_id TEXT NOT NULL,
        app_name TEXT NOT NULL,
        window_title TEXT NOT NULL,
        display_id INTEGER NOT NULL DEFAULT 0,
        extracted_text TEXT NOT NULL,
        extraction_source TEXT NOT NULL,
        content_hash TEXT NOT NULL,
        captured_at REAL NOT NULL,
        FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE SET NULL
    );

    CREATE TABLE IF NOT EXISTS scratchpad_notes (
        id TEXT PRIMARY KEY,
        session_id TEXT,
        content TEXT NOT NULL,
        created_at REAL NOT NULL,
        FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE SET NULL
    );

    CREATE TABLE IF NOT EXISTS activity_cards (
        id TEXT PRIMARY KEY,
        session_id TEXT,
        title TEXT NOT NULL,
        summary TEXT NOT NULL,
        category TEXT NOT NULL,
        primary_app TEXT NOT NULL,
        started_at REAL NOT NULL,
        ended_at REAL NOT NULL,
        source_count INTEGER NOT NULL DEFAULT 1,
        FOREIGN KEY (session_id) REFERENCES sessions(id) ON DELETE SET NULL
    );

    CREATE TABLE IF NOT EXISTS task_items (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        details TEXT NOT NULL DEFAULT '',
        bucket TEXT NOT NULL,
        priority TEXT NOT NULL DEFAULT 'medium',
        source_type TEXT NOT NULL DEFAULT 'rollup',
        source_ref_id TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS exclusion_rules (
        id TEXT PRIMARY KEY,
        bundle_id TEXT NOT NULL,
        app_name TEXT NOT NULL,
        window_title_pattern TEXT,
        is_enabled INTEGER NOT NULL DEFAULT 1,
        created_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS app_metadata (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );

    CREATE INDEX IF NOT EXISTS idx_sessions_started_at ON sessions(started_at DESC);
    CREATE INDEX IF NOT EXISTS idx_transcript_session ON transcript_chunks(session_id, started_at ASC);
    CREATE INDEX IF NOT EXISTS idx_transcript_started ON transcript_chunks(started_at ASC);
    CREATE INDEX IF NOT EXISTS idx_screen_captured ON screen_events(captured_at ASC);
    CREATE INDEX IF NOT EXISTS idx_screen_session ON screen_events(session_id, captured_at ASC);
    CREATE INDEX IF NOT EXISTS idx_scratchpad_created ON scratchpad_notes(created_at ASC);
    CREATE INDEX IF NOT EXISTS idx_activity_started ON activity_cards(started_at DESC);
    CREATE INDEX IF NOT EXISTS idx_tasks_bucket ON task_items(bucket, updated_at DESC);

    CREATE VIRTUAL TABLE IF NOT EXISTS pulsee_fts USING fts5(
        source_type UNINDEXED,
        source_id UNINDEXED,
        title,
        body,
        speaker_or_app,
        occurred_at UNINDEXED,
        tokenize='porter unicode61'
    );

    -- FTS5 Sync Triggers: transcript_chunks
    CREATE TRIGGER IF NOT EXISTS trg_transcript_ai AFTER INSERT ON transcript_chunks BEGIN
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('transcript', NEW.id, NEW.speaker || ' transcript', NEW.text, NEW.speaker, NEW.started_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_transcript_au AFTER UPDATE ON transcript_chunks BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'transcript' AND source_id = OLD.id;
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('transcript', NEW.id, NEW.speaker || ' transcript', NEW.text, NEW.speaker, NEW.started_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_transcript_ad AFTER DELETE ON transcript_chunks BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'transcript' AND source_id = OLD.id;
    END;

    -- FTS5 Sync Triggers: screen_events
    CREATE TRIGGER IF NOT EXISTS trg_screen_ai AFTER INSERT ON screen_events BEGIN
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('screen', NEW.id, NEW.window_title, NEW.extracted_text, NEW.app_name, NEW.captured_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_screen_au AFTER UPDATE ON screen_events BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'screen' AND source_id = OLD.id;
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('screen', NEW.id, NEW.window_title, NEW.extracted_text, NEW.app_name, NEW.captured_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_screen_ad AFTER DELETE ON screen_events BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'screen' AND source_id = OLD.id;
    END;

    -- FTS5 Sync Triggers: scratchpad_notes
    CREATE TRIGGER IF NOT EXISTS trg_scratchpad_ai AFTER INSERT ON scratchpad_notes BEGIN
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('scratchpad', NEW.id, 'Scratchpad Note', NEW.content, 'Me', NEW.created_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_scratchpad_au AFTER UPDATE ON scratchpad_notes BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'scratchpad' AND source_id = OLD.id;
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('scratchpad', NEW.id, 'Scratchpad Note', NEW.content, 'Me', NEW.created_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_scratchpad_ad AFTER DELETE ON scratchpad_notes BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'scratchpad' AND source_id = OLD.id;
    END;

    -- FTS5 Sync Triggers: activity_cards
    CREATE TRIGGER IF NOT EXISTS trg_activity_ai AFTER INSERT ON activity_cards BEGIN
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('activity', NEW.id, NEW.title, NEW.summary, NEW.primary_app, NEW.started_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_activity_au AFTER UPDATE ON activity_cards BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'activity' AND source_id = OLD.id;
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('activity', NEW.id, NEW.title, NEW.summary, NEW.primary_app, NEW.started_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_activity_ad AFTER DELETE ON activity_cards BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'activity' AND source_id = OLD.id;
    END;

    -- FTS5 Sync Triggers: task_items
    CREATE TRIGGER IF NOT EXISTS trg_task_ai AFTER INSERT ON task_items BEGIN
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('task', NEW.id, NEW.title, NEW.details, NEW.bucket, NEW.updated_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_task_au AFTER UPDATE ON task_items BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'task' AND source_id = OLD.id;
        INSERT INTO pulsee_fts(source_type, source_id, title, body, speaker_or_app, occurred_at)
        VALUES ('task', NEW.id, NEW.title, NEW.details, NEW.bucket, NEW.updated_at);
    END;

    CREATE TRIGGER IF NOT EXISTS trg_task_ad AFTER DELETE ON task_items BEGIN
        DELETE FROM pulsee_fts WHERE source_type = 'task' AND source_id = OLD.id;
    END;
    """

    public init(databaseURL: URL = AppDirectories.databaseURL) throws {
        let path: String
        if databaseURL.path == ":memory:" || databaseURL.absoluteString == ":memory:" {
            path = ":memory:"
        } else {
            let parent = databaseURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: nil)
            path = databaseURL.path
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(path, &handle, flags, nil)
        guard status == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(msg)
        }

        do {
            try Self.bootstrapDatabase(handle: handle, enableWAL: path != ":memory:")
        } catch {
            sqlite3_close(handle)
            throw error
        }

        self.databasePath = path
        self.db = handle
    }

    public init(inMemory: Bool) throws {
        precondition(inMemory, "Use init(databaseURL:) for file-backed databases.")
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(":memory:", &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        guard status == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(msg)
        }

        do {
            try Self.bootstrapDatabase(handle: handle, enableWAL: false)
        } catch {
            sqlite3_close(handle)
            throw error
        }

        self.databasePath = ":memory:"
        self.db = handle
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public func close() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    // MARK: - Migrations & Seeding

    nonisolated private static func bootstrapDatabase(handle: OpaquePointer, enableWAL: Bool) throws {
        if enableWAL {
            try execute("PRAGMA journal_mode = WAL;", on: handle)
            try execute("PRAGMA synchronous = NORMAL;", on: handle)
        }
        try execute("PRAGMA foreign_keys = ON;", on: handle)
        try execute("PRAGMA busy_timeout = 5000;", on: handle)
        try runMigrations(on: handle)
        try seedDefaultExclusionRulesIfNeeded(on: handle)
    }

    nonisolated private static func runMigrations(on handle: OpaquePointer) throws {
        let currentVersion = try queryScalarInt("PRAGMA user_version;", on: handle)
        if currentVersion < 1 {
            try execute("BEGIN IMMEDIATE TRANSACTION;", on: handle)
            do {
                try execute(Self.migrationV1SQL, on: handle)
                try execute("PRAGMA user_version = \(Self.schemaVersion);", on: handle)
                try execute("COMMIT;", on: handle)
            } catch {
                try? execute("ROLLBACK;", on: handle)
                throw error
            }
        }
    }

    nonisolated private static func seedDefaultExclusionRulesIfNeeded(on handle: OpaquePointer) throws {
        let count = try queryScalarInt("SELECT COUNT(*) FROM exclusion_rules;", on: handle)
        guard count == 0 else { return }

        let defaults: [(bundleId: String, appName: String, titlePattern: String?)] = [
            ("com.1password.1password", "1Password", nil),
            ("com.apple.keychainaccess", "Keychain Access", nil),
            ("com.bitwarden.desktop", "Bitwarden", nil),
            ("com.apple.Passwords", "Passwords", nil),
            ("*", "Any Browser", "Private Browsing"),
            ("*", "Any Browser", "Incognito"),
            ("*", "Any Browser", "InPrivate")
        ]

        let sql = """
        INSERT INTO exclusion_rules (id, bundle_id, app_name, window_title_pattern, is_enabled, created_at)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        for entry in defaults {
            let stmt = try prepare(sql, on: handle)
            defer { sqlite3_finalize(stmt) }
            bindTextStatic(stmt, index: 1, value: UUID().uuidString)
            bindTextStatic(stmt, index: 2, value: entry.bundleId)
            bindTextStatic(stmt, index: 3, value: entry.appName)
            if let pattern = entry.titlePattern {
                bindTextStatic(stmt, index: 4, value: pattern)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            sqlite3_bind_int(stmt, 5, 1)
            sqlite3_bind_double(stmt, 6, Date().timeIntervalSince1970)
            try stepDone(stmt, on: handle)
        }
    }

    // MARK: - Sessions

    public func createSession(_ session: CaptureSession) throws {
        let sql = """
        INSERT OR REPLACE INTO sessions (id, started_at, ended_at, mode, title, notes_markdown)
        VALUES (?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: session.id)
        sqlite3_bind_double(stmt, 2, session.startedAt.timeIntervalSince1970)
        bindOptionalDouble(stmt, index: 3, value: session.endedAt?.timeIntervalSince1970)
        bindText(stmt, index: 4, value: session.mode.rawValue)
        bindText(stmt, index: 5, value: session.title)
        bindText(stmt, index: 6, value: session.notesMarkdown)
        try stepDone(stmt)
    }

    public func updateSession(_ session: CaptureSession) throws {
        let sql = """
        UPDATE sessions
        SET ended_at = ?, mode = ?, title = ?, notes_markdown = ?
        WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindOptionalDouble(stmt, index: 1, value: session.endedAt?.timeIntervalSince1970)
        bindText(stmt, index: 2, value: session.mode.rawValue)
        bindText(stmt, index: 3, value: session.title)
        bindText(stmt, index: 4, value: session.notesMarkdown)
        bindText(stmt, index: 5, value: session.id)
        try stepDone(stmt)
    }

    public func fetchSessions(limit: Int = 50) throws -> [CaptureSession] {
        let sql = """
        SELECT id, started_at, ended_at, mode, title, notes_markdown
        FROM sessions
        ORDER BY started_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var results: [CaptureSession] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let endedAt: Date? = sqlite3_column_type(stmt, 2) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
            results.append(
                CaptureSession(
                    id: readText(stmt, index: 0),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    endedAt: endedAt,
                    mode: CaptureMode(rawValue: readText(stmt, index: 3)) ?? .full,
                    title: readText(stmt, index: 4),
                    notesMarkdown: readText(stmt, index: 5)
                )
            )
        }
        return results
    }

    // MARK: - Transcripts

    public func insertTranscript(_ chunk: TranscriptChunk) throws {
        let sql = """
        INSERT INTO transcript_chunks (id, session_id, speaker, text, started_at, ended_at, confidence, model_id)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: chunk.id)
        bindText(stmt, index: 2, value: chunk.sessionId)
        bindText(stmt, index: 3, value: chunk.speaker.rawValue)
        bindText(stmt, index: 4, value: chunk.text)
        sqlite3_bind_double(stmt, 5, chunk.startedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 6, chunk.endedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 7, Double(chunk.confidence))
        bindText(stmt, index: 8, value: chunk.modelId)
        try stepDone(stmt)
    }

    public func fetchTranscripts(since: Date? = nil, sessionId: String? = nil, limit: Int = 500) throws -> [TranscriptChunk] {
        var clauses: [String] = []
        var params: [Any] = []
        if let since {
            clauses.append("started_at > ?")
            params.append(since.timeIntervalSince1970)
        }
        if let sessionId {
            clauses.append("session_id = ?")
            params.append(sessionId)
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, session_id, speaker, text, started_at, ended_at, confidence, model_id
        FROM transcript_chunks
        \(whereClause)
        ORDER BY started_at ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        for param in params {
            if let dbl = param as? Double {
                sqlite3_bind_double(stmt, bindIdx, dbl)
            } else if let str = param as? String {
                bindText(stmt, index: bindIdx, value: str)
            }
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(limit))

        var results: [TranscriptChunk] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                TranscriptChunk(
                    id: readText(stmt, index: 0),
                    sessionId: readText(stmt, index: 1),
                    speaker: Speaker(rawValue: readText(stmt, index: 2)) ?? .them,
                    text: readText(stmt, index: 3),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    confidence: Float(sqlite3_column_double(stmt, 6)),
                    modelId: readText(stmt, index: 7)
                )
            )
        }
        return results
    }

    // MARK: - Screen Events

    public func insertScreenEvent(_ event: ScreenEvent) throws {
        let sql = """
        INSERT INTO screen_events (id, session_id, app_bundle_id, app_name, window_title, display_id, extracted_text, extraction_source, content_hash, captured_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: event.id)
        bindOptionalText(stmt, index: 2, value: event.sessionId)
        bindText(stmt, index: 3, value: event.appBundleId)
        bindText(stmt, index: 4, value: event.appName)
        bindText(stmt, index: 5, value: event.windowTitle)
        sqlite3_bind_int64(stmt, 6, Int64(event.displayId))
        bindText(stmt, index: 7, value: event.extractedText)
        bindText(stmt, index: 8, value: event.extractionSource.rawValue)
        bindText(stmt, index: 9, value: event.contentHash)
        sqlite3_bind_double(stmt, 10, event.capturedAt.timeIntervalSince1970)
        try stepDone(stmt)
    }

    public func fetchScreenEvents(since: Date? = nil, sessionId: String? = nil, limit: Int = 200) throws -> [ScreenEvent] {
        var clauses: [String] = []
        var params: [Any] = []
        if let since {
            clauses.append("captured_at > ?")
            params.append(since.timeIntervalSince1970)
        }
        if let sessionId {
            clauses.append("session_id = ?")
            params.append(sessionId)
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, session_id, app_bundle_id, app_name, window_title, display_id, extracted_text, extraction_source, content_hash, captured_at
        FROM screen_events
        \(whereClause)
        ORDER BY captured_at ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        for param in params {
            if let dbl = param as? Double {
                sqlite3_bind_double(stmt, bindIdx, dbl)
            } else if let str = param as? String {
                bindText(stmt, index: bindIdx, value: str)
            }
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(limit))

        var results: [ScreenEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ScreenEvent(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    appBundleId: readText(stmt, index: 2),
                    appName: readText(stmt, index: 3),
                    windowTitle: readText(stmt, index: 4),
                    displayId: UInt32(max(0, sqlite3_column_int64(stmt, 5))),
                    extractedText: readText(stmt, index: 6),
                    extractionSource: ExtractionSource(rawValue: readText(stmt, index: 7)) ?? .accessibility,
                    contentHash: readText(stmt, index: 8),
                    capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                )
            )
        }
        return results
    }

    public func fetchRecentScreenEvents(sessionId: String? = nil, limit: Int = 50) throws -> [ScreenEvent] {
        let whereClause = sessionId != nil ? "WHERE session_id = ?" : ""
        let sql = """
        SELECT id, session_id, app_bundle_id, app_name, window_title, display_id, extracted_text, extraction_source, content_hash, captured_at
        FROM screen_events
        \(whereClause)
        ORDER BY captured_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        if let sessionId {
            bindText(stmt, index: bindIdx, value: sessionId)
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(limit))

        var results: [ScreenEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ScreenEvent(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    appBundleId: readText(stmt, index: 2),
                    appName: readText(stmt, index: 3),
                    windowTitle: readText(stmt, index: 4),
                    displayId: UInt32(max(0, sqlite3_column_int64(stmt, 5))),
                    extractedText: readText(stmt, index: 6),
                    extractionSource: ExtractionSource(rawValue: readText(stmt, index: 7)) ?? .accessibility,
                    contentHash: readText(stmt, index: 8),
                    capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                )
            )
        }
        return results
    }

    // MARK: - Scratchpad Notes

    public func insertScratchpadNote(_ note: ScratchpadNote) throws {
        let sql = """
        INSERT INTO scratchpad_notes (id, session_id, content, created_at)
        VALUES (?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: note.id)
        bindOptionalText(stmt, index: 2, value: note.sessionId)
        bindText(stmt, index: 3, value: note.content)
        sqlite3_bind_double(stmt, 4, note.createdAt.timeIntervalSince1970)
        try stepDone(stmt)
    }

    public func fetchScratchpadNotes(since: Date? = nil, sessionId: String? = nil, limit: Int = 200) throws -> [ScratchpadNote] {
        var clauses: [String] = []
        var params: [Any] = []
        if let since {
            clauses.append("created_at > ?")
            params.append(since.timeIntervalSince1970)
        }
        if let sessionId {
            clauses.append("session_id = ?")
            params.append(sessionId)
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, session_id, content, created_at
        FROM scratchpad_notes
        \(whereClause)
        ORDER BY created_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var bindIdx: Int32 = 1
        for param in params {
            if let dbl = param as? Double {
                sqlite3_bind_double(stmt, bindIdx, dbl)
            } else if let str = param as? String {
                bindText(stmt, index: bindIdx, value: str)
            }
            bindIdx += 1
        }
        sqlite3_bind_int(stmt, bindIdx, Int32(limit))

        var results: [ScratchpadNote] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ScratchpadNote(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    content: readText(stmt, index: 2),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                )
            )
        }
        return results
    }

    public func fetchScratchpadNotes(from start: Date, to end: Date, limit: Int = 40) throws -> [ScratchpadNote] {
        let sql = """
        SELECT id, session_id, content, created_at
        FROM scratchpad_notes
        WHERE created_at >= ? AND created_at <= ?
        ORDER BY created_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 3, Int32(limit))

        var results: [ScratchpadNote] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ScratchpadNote(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    content: readText(stmt, index: 2),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                )
            )
        }
        return results
    }

    // MARK: - Activity Cards

    public func insertActivityCard(_ card: ActivityCard) throws {
        let sql = """
        INSERT INTO activity_cards (id, session_id, title, summary, category, primary_app, started_at, ended_at, source_count)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: card.id)
        bindOptionalText(stmt, index: 2, value: card.sessionId)
        bindText(stmt, index: 3, value: card.title)
        bindText(stmt, index: 4, value: card.summary)
        bindText(stmt, index: 5, value: card.category.rawValue)
        bindText(stmt, index: 6, value: card.primaryApp)
        sqlite3_bind_double(stmt, 7, card.startedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 8, card.endedAt.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 9, Int32(card.sourceCount))
        try stepDone(stmt)
    }

    public func fetchActivityCards(forDay date: Date? = nil, limit: Int = 200) throws -> [ActivityCard] {
        let sql: String
        let startTs: Double?
        let endTs: Double?

        if let date {
            let cal = Calendar.current
            let start = cal.startOfDay(for: date)
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
            startTs = start.timeIntervalSince1970
            endTs = end.timeIntervalSince1970
            sql = """
            SELECT id, session_id, title, summary, category, primary_app, started_at, ended_at, source_count
            FROM activity_cards
            WHERE started_at >= ? AND started_at < ?
            ORDER BY started_at DESC
            LIMIT ?;
            """
        } else {
            startTs = nil
            endTs = nil
            sql = """
            SELECT id, session_id, title, summary, category, primary_app, started_at, ended_at, source_count
            FROM activity_cards
            ORDER BY started_at DESC
            LIMIT ?;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        if let startTs, let endTs {
            sqlite3_bind_double(stmt, idx, startTs); idx += 1
            sqlite3_bind_double(stmt, idx, endTs); idx += 1
        }
        sqlite3_bind_int(stmt, idx, Int32(limit))

        var results: [ActivityCard] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ActivityCard(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    summary: readText(stmt, index: 3),
                    category: ActivityCategory(rawValue: readText(stmt, index: 4)) ?? .other,
                    primaryApp: readText(stmt, index: 5),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                    sourceCount: Int(sqlite3_column_int(stmt, 8))
                )
            )
        }
        return results
    }

    public func fetchActivityCards(from start: Date, to end: Date, limit: Int = 40) throws -> [ActivityCard] {
        let sql = """
        SELECT id, session_id, title, summary, category, primary_app, started_at, ended_at, source_count
        FROM activity_cards
        WHERE started_at >= ? AND started_at <= ?
        ORDER BY started_at DESC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 3, Int32(limit))

        var results: [ActivityCard] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ActivityCard(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    summary: readText(stmt, index: 3),
                    category: ActivityCategory(rawValue: readText(stmt, index: 4)) ?? .other,
                    primaryApp: readText(stmt, index: 5),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                    sourceCount: Int(sqlite3_column_int(stmt, 8))
                )
            )
        }
        return results
    }

    public func deleteSession(id: String) throws {
        let stmt = try prepare("DELETE FROM sessions WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        try stepDone(stmt)
    }

    public func deleteActivityCard(id: String) throws {
        let stmt = try prepare("DELETE FROM activity_cards WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        try stepDone(stmt)
    }

    public func deleteScreenEvents(appName: String) throws {
        let stmt = try prepare("DELETE FROM screen_events WHERE app_name = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: appName)
        try stepDone(stmt)
    }

    public func deleteActivityCards(primaryApp: String) throws {
        let stmt = try prepare("DELETE FROM activity_cards WHERE primary_app = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: primaryApp)
        try stepDone(stmt)
    }

    public func fetchScreenEvents(from start: Date, to end: Date, appName: String? = nil, limit: Int = 30) throws -> [ScreenEvent] {
        var sql = """
        SELECT id, session_id, app_bundle_id, app_name, window_title, display_id, extracted_text, extraction_source, content_hash, captured_at
        FROM screen_events
        WHERE captured_at >= ? AND captured_at <= ?
        """
        if appName != nil {
            sql += " AND app_name = ?"
        }
        sql += " ORDER BY captured_at ASC LIMIT ?;"

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        sqlite3_bind_double(stmt, idx, start.timeIntervalSince1970); idx += 1
        sqlite3_bind_double(stmt, idx, end.timeIntervalSince1970); idx += 1
        if let appName {
            bindText(stmt, index: idx, value: appName); idx += 1
        }
        sqlite3_bind_int(stmt, idx, Int32(limit))

        var results: [ScreenEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ScreenEvent(
                    id: readText(stmt, index: 0),
                    sessionId: readOptionalText(stmt, index: 1),
                    appBundleId: readText(stmt, index: 2),
                    appName: readText(stmt, index: 3),
                    windowTitle: readText(stmt, index: 4),
                    displayId: UInt32(max(0, sqlite3_column_int64(stmt, 5))),
                    extractedText: readText(stmt, index: 6),
                    extractionSource: ExtractionSource(rawValue: readText(stmt, index: 7)) ?? .accessibility,
                    contentHash: readText(stmt, index: 8),
                    capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                )
            )
        }
        return results
    }

    public func fetchTranscripts(from start: Date, to end: Date, limit: Int = 30) throws -> [TranscriptChunk] {
        let sql = """
        SELECT id, session_id, speaker, text, started_at, ended_at, confidence, model_id
        FROM transcript_chunks
        WHERE ended_at >= ? AND started_at <= ?
        ORDER BY started_at ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 3, Int32(limit))

        var results: [TranscriptChunk] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                TranscriptChunk(
                    id: readText(stmt, index: 0),
                    sessionId: readText(stmt, index: 1),
                    speaker: Speaker(rawValue: readText(stmt, index: 2)) ?? .them,
                    text: readText(stmt, index: 3),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
                    endedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    confidence: Float(sqlite3_column_double(stmt, 6)),
                    modelId: readText(stmt, index: 7)
                )
            )
        }
        return results
    }

    // MARK: - Task Items (Did / Doing / Need to Do)

    public func upsertTaskItem(_ item: TaskItem) throws {
        let sql = """
        INSERT INTO task_items (id, title, details, bucket, priority, source_type, source_ref_id, created_at, updated_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            title = excluded.title,
            details = excluded.details,
            bucket = excluded.bucket,
            priority = excluded.priority,
            updated_at = excluded.updated_at;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: item.id)
        bindText(stmt, index: 2, value: item.title)
        bindText(stmt, index: 3, value: item.details)
        bindText(stmt, index: 4, value: item.bucket.rawValue)
        bindText(stmt, index: 5, value: item.priority.rawValue)
        bindText(stmt, index: 6, value: item.sourceType.rawValue)
        bindOptionalText(stmt, index: 7, value: item.sourceRefId)
        sqlite3_bind_double(stmt, 8, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 9, item.updatedAt.timeIntervalSince1970)
        try stepDone(stmt)
    }

    public func deleteTaskItem(id: String) throws {
        let stmt = try prepare("DELETE FROM task_items WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        try stepDone(stmt)
    }

    public func fetchTaskItems(bucket: TaskBucket? = nil) throws -> [TaskItem] {
        let sql: String
        if bucket != nil {
            sql = """
            SELECT id, title, details, bucket, priority, source_type, source_ref_id, created_at, updated_at
            FROM task_items
            WHERE bucket = ?
            ORDER BY updated_at DESC;
            """
        } else {
            sql = """
            SELECT id, title, details, bucket, priority, source_type, source_ref_id, created_at, updated_at
            FROM task_items
            ORDER BY updated_at DESC;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if let bucket {
            bindText(stmt, index: 1, value: bucket.rawValue)
        }

        var results: [TaskItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                TaskItem(
                    id: readText(stmt, index: 0),
                    title: readText(stmt, index: 1),
                    details: readText(stmt, index: 2),
                    bucket: TaskBucket(rawValue: readText(stmt, index: 3)) ?? .needToDo,
                    priority: TaskPriority(rawValue: readText(stmt, index: 4)) ?? .medium,
                    sourceType: TaskSourceType(rawValue: readText(stmt, index: 5)) ?? .rollup,
                    sourceRefId: readOptionalText(stmt, index: 6),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8))
                )
            )
        }
        return results
    }

    // MARK: - Exclusion Rules

    public func saveExclusionRule(_ rule: ExclusionRule) throws {
        let sql = """
        INSERT INTO exclusion_rules (id, bundle_id, app_name, window_title_pattern, is_enabled, created_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            bundle_id = excluded.bundle_id,
            app_name = excluded.app_name,
            window_title_pattern = excluded.window_title_pattern,
            is_enabled = excluded.is_enabled;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: rule.id)
        bindText(stmt, index: 2, value: rule.bundleId)
        bindText(stmt, index: 3, value: rule.appName)
        bindOptionalText(stmt, index: 4, value: rule.windowTitlePattern)
        sqlite3_bind_int(stmt, 5, rule.isEnabled ? 1 : 0)
        sqlite3_bind_double(stmt, 6, rule.createdAt.timeIntervalSince1970)
        try stepDone(stmt)
    }

    public func deleteExclusionRule(id: String) throws {
        let stmt = try prepare("DELETE FROM exclusion_rules WHERE id = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        try stepDone(stmt)
    }

    public func fetchExclusionRules() throws -> [ExclusionRule] {
        let sql = """
        SELECT id, bundle_id, app_name, window_title_pattern, is_enabled, created_at
        FROM exclusion_rules
        ORDER BY created_at ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var results: [ExclusionRule] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                ExclusionRule(
                    id: readText(stmt, index: 0),
                    bundleId: readText(stmt, index: 1),
                    appName: readText(stmt, index: 2),
                    windowTitlePattern: readOptionalText(stmt, index: 3),
                    isEnabled: sqlite3_column_int(stmt, 4) != 0,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
                )
            )
        }
        return results
    }

    // MARK: - Metadata / Watermark

    public func getMetadata(key: String) throws -> String? {
        let stmt = try prepare("SELECT value FROM app_metadata WHERE key = ?;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return readText(stmt, index: 0)
        }
        return nil
    }

    public func setMetadata(key: String, value: String) throws {
        let sql = """
        INSERT INTO app_metadata (key, value) VALUES (?, ?)
        ON CONFLICT(key) DO UPDATE SET value = excluded.value;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: key)
        bindText(stmt, index: 2, value: value)
        try stepDone(stmt)
    }

    // MARK: - FTS5 Full-Text Search

    public static func sanitizeFTSQuery(_ rawQuery: String) -> String {
        let parts = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return "" }
        return parts.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    public func search(query: String, limit: Int = 50) throws -> [SearchResult] {
        let ftsQuery = Self.sanitizeFTSQuery(query)
        guard !ftsQuery.isEmpty else { return [] }

        let sql = """
        SELECT
            source_type,
            source_id,
            title,
            snippet(pulsee_fts, 3, '«', '»', '…', 18),
            speaker_or_app,
            occurred_at,
            bm25(pulsee_fts) AS rank
        FROM pulsee_fts
        WHERE pulsee_fts MATCH ?
        ORDER BY rank ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: ftsQuery)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var results: [SearchResult] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                SearchResult(
                    sourceType: readText(stmt, index: 0),
                    sourceId: readText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    snippet: readText(stmt, index: 3),
                    speakerOrApp: readText(stmt, index: 4),
                    occurredAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    rank: sqlite3_column_double(stmt, 6)
                )
            )
        }
        return results
    }

    public static func sanitizeRelaxedFTSQuery(_ terms: [String]) -> String {
        let cleaned = terms
            .flatMap { $0.components(separatedBy: CharacterSet.alphanumerics.inverted) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return "" }
        return cleaned.map { "\"\($0)\"*" }.joined(separator: " OR ")
    }

    public func searchAnyKeyword(
        terms: [String],
        since: Date? = nil,
        until: Date? = nil,
        limit: Int = 25
    ) throws -> [SearchResult] {
        let ftsQuery = Self.sanitizeRelaxedFTSQuery(terms)
        guard !ftsQuery.isEmpty else { return [] }

        var sql = """
        SELECT
            source_type,
            source_id,
            title,
            snippet(pulsee_fts, 3, '«', '»', '…', 20),
            speaker_or_app,
            occurred_at,
            bm25(pulsee_fts) AS rank
        FROM pulsee_fts
        WHERE pulsee_fts MATCH ?
        """
        if since != nil {
            sql += " AND occurred_at >= ?"
        }
        if until != nil {
            sql += " AND occurred_at <= ?"
        }
        sql += " ORDER BY rank ASC LIMIT ?;"

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        bindText(stmt, index: idx, value: ftsQuery); idx += 1
        if let since {
            sqlite3_bind_double(stmt, idx, since.timeIntervalSince1970); idx += 1
        }
        if let until {
            sqlite3_bind_double(stmt, idx, until.timeIntervalSince1970); idx += 1
        }
        sqlite3_bind_int(stmt, idx, Int32(limit))

        var results: [SearchResult] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                SearchResult(
                    sourceType: readText(stmt, index: 0),
                    sourceId: readText(stmt, index: 1),
                    title: readText(stmt, index: 2),
                    snippet: readText(stmt, index: 3),
                    speakerOrApp: readText(stmt, index: 4),
                    occurredAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5)),
                    rank: sqlite3_column_double(stmt, 6)
                )
            )
        }
        return results
    }

    public func resolveNavigationTarget(sourceType: String, sourceId: String) throws -> SearchNavigationTarget? {
        switch sourceType.lowercased() {
        case "transcript":
            let stmt = try prepare("SELECT session_id FROM transcript_chunks WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let sid = readText(stmt, index: 0)
                return .session(sessionId: sid, highlightTranscriptId: sourceId, highlightScratchpadId: nil)
            }
            return nil

        case "scratchpad":
            let stmt = try prepare("SELECT session_id FROM scratchpad_notes WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                if let sid = readOptionalText(stmt, index: 0), !sid.isEmpty {
                    return .session(sessionId: sid, highlightTranscriptId: nil, highlightScratchpadId: sourceId)
                }
                return .liveScratchpad(noteId: sourceId)
            }
            return nil

        case "screen":
            let stmt = try prepare("SELECT session_id, captured_at FROM screen_events WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let sid = readOptionalText(stmt, index: 0)
                let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                return .liveScreen(eventId: sourceId, sessionId: sid, occurredAt: date)
            }
            return nil

        case "activity":
            let stmt = try prepare("SELECT started_at FROM activity_cards WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let date = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
                return .timelineCard(cardId: sourceId, date: date)
            }
            return nil

        case "task":
            let stmt = try prepare("SELECT bucket FROM task_items WHERE id = ? LIMIT 1;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: sourceId)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let bucket = TaskBucket(rawValue: readText(stmt, index: 0)) ?? .needToDo
                return .task(taskId: sourceId, bucket: bucket)
            }
            return nil

        case "calendar":
            return nil

        default:
            return nil
        }
    }

    // MARK: - Export & Maintenance

    public func exportDayMarkdown(for date: Date) throws -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm"

        let cards = try fetchActivityCards(forDay: date, limit: 200).sorted { $0.startedAt < $1.startedAt }
        let tasks = try fetchTaskItems()
        let did = tasks.filter { $0.bucket == .did }
        let doing = tasks.filter { $0.bucket == .doing }
        let needToDo = tasks.filter { $0.bucket == .needToDo }

        var md: [String] = ["# Pulsee Log — \(dateFormatter.string(from: date))", ""]

        md.append("## Did")
        if did.isEmpty {
            md.append("- _Nothing completed yet_")
        } else {
            md.append(contentsOf: did.map { "- [x] \($0.title)\($0.details.isEmpty ? "" : " — \($0.details)")" })
        }
        md.append("")

        md.append("## Doing")
        if doing.isEmpty {
            md.append("- _No active items_")
        } else {
            md.append(contentsOf: doing.map { "- [-] \($0.title)\($0.details.isEmpty ? "" : " — \($0.details)")" })
        }
        md.append("")

        md.append("## Need to Do")
        if needToDo.isEmpty {
            md.append("- _No upcoming items_")
        } else {
            md.append(contentsOf: needToDo.map { "- [ ] \($0.title)\($0.details.isEmpty ? "" : " — \($0.details)")" })
        }
        md.append("")

        md.append("## Activity Timeline")
        if cards.isEmpty {
            md.append("_No activity cards recorded for this date._")
        } else {
            for card in cards {
                md.append("### \(timeFormatter.string(from: card.startedAt))–\(timeFormatter.string(from: card.endedAt)) · \(card.title)")
                md.append("**Category:** \(card.category.displayName) · **App:** \(card.primaryApp)")
                md.append("")
                md.append(card.summary)
                md.append("")
            }
        }

        return md.joined(separator: "\n")
    }

    public func databaseFileSizeBytes() -> Int64 {
        guard databasePath != ":memory:" else { return 0 }
        let fm = FileManager.default
        let paths = [databasePath, "\(databasePath)-wal", "\(databasePath)-shm"]
        return paths.reduce(Int64(0)) { sum, p in
            let size = (try? fm.attributesOfItem(atPath: p)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    public func clearCapturedData() throws {
        try execute("""
        BEGIN IMMEDIATE TRANSACTION;
        DELETE FROM transcript_chunks;
        DELETE FROM screen_events;
        DELETE FROM scratchpad_notes;
        DELETE FROM activity_cards;
        DELETE FROM task_items;
        DELETE FROM sessions;
        DELETE FROM pulsee_fts;
        DELETE FROM app_metadata;
        COMMIT;
        """)
        try? execute("VACUUM;")
    }

    // MARK: - Low-Level SQLite Helpers

    nonisolated private static func execute(_ sql: String, on handle: OpaquePointer) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if status != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errMsg)
            throw DatabaseError.executionFailed(msg)
        }
    }

    nonisolated private static func prepare(_ sql: String, on handle: OpaquePointer) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard status == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(handle)))
        }
        return stmt
    }

    nonisolated private static func stepDone(_ stmt: OpaquePointer, on handle: OpaquePointer) throws {
        let status = sqlite3_step(stmt)
        guard status == SQLITE_DONE else {
            let msg = String(cString: sqlite3_errmsg(handle))
            throw DatabaseError.stepFailed(msg)
        }
    }

    nonisolated private static func queryScalarInt(_ sql: String, on handle: OpaquePointer) throws -> Int {
        let stmt = try prepare(sql, on: handle)
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    nonisolated private static func bindTextStatic(_ stmt: OpaquePointer, index: Int32, value: String) {
        sqlite3_bind_text(stmt, index, value, -1, Self.transientDestructor)
    }

    private func execute(_ sql: String) throws {
        guard let db else { throw DatabaseError.openFailed("Database handle is closed.") }
        try Self.execute(sql, on: db)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw DatabaseError.openFailed("Database handle is closed.") }
        return try Self.prepare(sql, on: db)
    }

    private func stepDone(_ stmt: OpaquePointer) throws {
        guard let db else { throw DatabaseError.openFailed("Database handle is closed.") }
        try Self.stepDone(stmt, on: db)
    }

    private func queryScalarInt(_ sql: String) throws -> Int {
        guard let db else { throw DatabaseError.openFailed("Database handle is closed.") }
        return try Self.queryScalarInt(sql, on: db)
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String) {
        Self.bindTextStatic(stmt, index: index, value: value)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            bindText(stmt, index: index, value: value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer, index: Int32, value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func readText(_ stmt: OpaquePointer, index: Int32) -> String {
        guard let cstr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cstr)
    }

    private func readOptionalText(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cstr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: cstr)
    }
}
