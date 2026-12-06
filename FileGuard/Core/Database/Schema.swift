import Foundation

/// One forward-only schema migration.
public struct Migration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String

    public init(version: Int, name: String, sql: String) {
        self.version = version
        self.name = name
        self.sql = sql
    }
}

/// Applies migrations in order, each in its own transaction, tracking progress in `PRAGMA user_version`
/// and a `schema_migrations` log. Never runs a migration twice; never goes backwards.
public struct Migrator: Sendable {
    public let migrations: [Migration]

    public init(_ migrations: [Migration] = Schema.migrations) {
        precondition(migrations.enumerated().allSatisfy { $0.offset + 1 == $0.element.version },
                     "migration versions must be 1, 2, 3… without gaps")
        self.migrations = migrations
    }

    public var latestVersion: Int { migrations.last?.version ?? 0 }

    /// - Returns: versions applied by this call.
    @discardableResult
    public func migrate(_ db: SQLiteConnection, now: Date = Date()) throws -> [Int] {
        let current = db.userVersion
        guard current <= latestVersion else {
            throw FileGuardError.storageFailure(underlying: "database schema v\(current) is newer than this app (v\(latestVersion))")
        }
        var applied: [Int] = []
        for m in migrations where m.version > current {
            try db.transaction {
                try db.execute(m.sql)
                try db.execute("CREATE TABLE IF NOT EXISTS schema_migrations(version INTEGER PRIMARY KEY, name TEXT NOT NULL, applied_at REAL NOT NULL)")
                try db.run("INSERT INTO schema_migrations(version, name, applied_at) VALUES (?, ?, ?)", [m.version, m.name, now])
                try db.setUserVersion(m.version)
            }
            applied.append(m.version)
            Log.database.notice("Applied migration v\(m.version, privacy: .public) \(m.name, privacy: .public)")
        }
        return applied
    }
}

public enum Schema {
    /// v3 — Phase 7 recovery and opt-in versioning.
    static let v3 = Migration(version: 3, name: "versions-and-recovery", sql: """
    -- Content-addressed copies (deduplicated by SHA-256). Files live under <data>/Versions/objects/.
    CREATE TABLE version_objects(
        sha256 TEXT PRIMARY KEY,
        size INTEGER NOT NULL,
        stored_at REAL NOT NULL
    ) WITHOUT ROWID;
    -- One row per captured version of a file.
    CREATE TABLE file_versions(
        id INTEGER PRIMARY KEY,
        folder_id TEXT NOT NULL,
        record_id INTEGER REFERENCES file_records(id) ON DELETE SET NULL,
        path TEXT NOT NULL,                     -- relative path when captured
        name TEXT NOT NULL,
        sha256 TEXT NOT NULL REFERENCES version_objects(sha256),
        size INTEGER NOT NULL,
        modified_at REAL,
        captured_at REAL NOT NULL,
        event_uuid TEXT
    );
    CREATE INDEX file_versions_record ON file_versions(record_id, captured_at);
    CREATE INDEX file_versions_path ON file_versions(folder_id, path, captured_at);
    CREATE INDEX file_versions_captured ON file_versions(captured_at);
    CREATE INDEX file_versions_sha ON file_versions(sha256);
    ALTER TABLE recovery_records ADD COLUMN sha256 TEXT;
    ALTER TABLE recovery_records ADD COLUMN verified INTEGER NOT NULL DEFAULT 0;
    """)

    /// v2 — Phase 6 incidents. The v1 `incidents` table was created as a placeholder and never written by any
    /// release (verified: no code path inserted into it), so it is replaced rather than altered.
    static let v2 = Migration(version: 2, name: "incidents", sql: """
    DROP TABLE incidents;
    CREATE TABLE incidents(
        id TEXT PRIMARY KEY,
        folder_id TEXT NOT NULL,
        rule TEXT NOT NULL,
        severity INTEGER NOT NULL,
        status TEXT NOT NULL CHECK(status IN ('open','reviewed','dismissed')),
        opened_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        closed_at REAL,
        title TEXT NOT NULL,
        explanation TEXT NOT NULL,
        affected_count INTEGER NOT NULL DEFAULT 0,
        sample_paths TEXT,                      -- JSON array
        kind_counts TEXT,                       -- JSON object
        first_event_at REAL,
        last_event_at REAL,
        recommendations TEXT,                   -- JSON array
        review_note TEXT,
        threshold TEXT NOT NULL DEFAULT '',
        is_demo INTEGER NOT NULL DEFAULT 0,
        notified_at REAL
    );
    CREATE INDEX incidents_status_opened ON incidents(status, opened_at);
    CREATE INDEX incidents_folder_rule ON incidents(folder_id, rule, opened_at);
    -- Every event that is evidence for an incident (not only the sample).
    CREATE TABLE incident_events(
        incident_id TEXT NOT NULL REFERENCES incidents(id) ON DELETE CASCADE,
        event_uuid TEXT NOT NULL,
        PRIMARY KEY(incident_id, event_uuid)
    ) WITHOUT ROWID;
    """)

    public static let migrations: [Migration] = [v1, v2, v3, v4]

    /// v4 — Phase 8 developer sessions (ADR-0015). The v1 `developer_sessions` placeholder was never written by any
    /// release (verified: no code path inserted into it), so it is extended rather than replaced. Sessions are time
    /// windows over `file_events`; `file_events.session_id` stays unused (events are never re-tagged).
    static let v4 = Migration(version: 4, name: "developer-sessions", sql: """
    ALTER TABLE developer_sessions ADD COLUMN git_enabled INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE developer_sessions ADD COLUMN git_baseline TEXT;   -- JSON [GitSnapshot] at start
    ALTER TABLE developer_sessions ADD COLUMN git_final TEXT;      -- JSON [GitSnapshot] at stop
    ALTER TABLE developer_sessions ADD COLUMN note TEXT;
    CREATE TABLE developer_session_folders(
        session_id INTEGER NOT NULL REFERENCES developer_sessions(id) ON DELETE CASCADE,
        folder_id TEXT NOT NULL,
        PRIMARY KEY(session_id, folder_id)
    ) WITHOUT ROWID;
    CREATE INDEX developer_sessions_started ON developer_sessions(started_at);
    """)

    /// v1 — Phase 3 initial schema. Times are REAL seconds since 1970 (UTC). Paths are relative to the
    /// monitored folder. Nullable columns mean "genuinely unknown" (never invented).
    static let v1 = Migration(version: 1, name: "initial-schema", sql: """
    CREATE TABLE monitored_folders(
        id TEXT PRIMARY KEY,
        display_name TEXT NOT NULL,
        path TEXT NOT NULL,
        bookmark BLOB,
        added_at REAL NOT NULL,
        removed_at REAL,                          -- soft delete: history of removed folders is kept
        origin TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0
    );

    -- One row per file identity FileGuard has seen. Survives renames/moves (path changes, id stays).
    CREATE TABLE file_records(
        id INTEGER PRIMARY KEY,
        folder_id TEXT NOT NULL REFERENCES monitored_folders(id),
        device INTEGER,
        inode INTEGER,
        item_kind TEXT,
        current_path TEXT NOT NULL,              -- last known path (relative)
        current_name TEXT NOT NULL,
        status TEXT NOT NULL CHECK(status IN ('present','removed','merged')),
        first_seen_at REAL NOT NULL,
        last_seen_at REAL NOT NULL,
        removed_at REAL,
        size INTEGER,
        modified_at REAL,
        merged_into INTEGER REFERENCES file_records(id)
    );
    CREATE INDEX file_records_path ON file_records(folder_id, current_path);
    CREATE INDEX file_records_identity ON file_records(folder_id, device, inode) WHERE status = 'present';
    CREATE INDEX file_records_status_seen ON file_records(status, last_seen_at);

    -- Every path (and therefore name) a record has had: powers "search by previous filename".
    CREATE TABLE record_paths(
        record_id INTEGER NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        path TEXT NOT NULL,
        name TEXT NOT NULL,
        first_seen_at REAL NOT NULL,
        last_seen_at REAL NOT NULL,
        PRIMARY KEY(record_id, path)
    ) WITHOUT ROWID;

    -- Case-insensitive substring search over every name ever seen (trigram FTS5; ≥3 characters).
    CREATE VIRTUAL TABLE name_index USING fts5(name, record_id UNINDEXED, tokenize = 'trigram');

    CREATE TABLE file_events(
        id INTEGER PRIMARY KEY,
        uuid TEXT NOT NULL UNIQUE,
        folder_id TEXT NOT NULL REFERENCES monitored_folders(id),
        record_id INTEGER REFERENCES file_records(id) ON DELETE SET NULL,
        kind TEXT NOT NULL,
        confidence TEXT NOT NULL,
        path TEXT NOT NULL,
        previous_path TEXT,
        name TEXT NOT NULL,
        previous_name TEXT,
        item_kind TEXT,
        device INTEGER,
        inode INTEGER,
        observed_at REAL NOT NULL,              -- when FileGuard observed it, not when it happened
        source_event_ids TEXT,                  -- comma-separated raw FSEvents IDs
        raw_flags INTEGER,
        size INTEGER,
        modified_at REAL,
        notes TEXT,                             -- JSON array of strings
        origin TEXT NOT NULL,
        session_id INTEGER REFERENCES developer_sessions(id)
    );
    CREATE INDEX file_events_observed ON file_events(observed_at);
    CREATE INDEX file_events_folder_observed ON file_events(folder_id, observed_at);
    CREATE INDEX file_events_record ON file_events(record_id, observed_at);
    CREATE INDEX file_events_path ON file_events(folder_id, path);

    -- Per-stream resume point (ADR-0007). Saved in the same transaction as snapshot changes.
    CREATE TABLE monitoring_checkpoints(
        folder_id TEXT PRIMARY KEY REFERENCES monitored_folders(id),
        root_path TEXT NOT NULL,
        volume_uuid TEXT,
        last_event_id INTEGER NOT NULL,
        saved_at REAL NOT NULL,
        pending BLOB                            -- pending removals (binary plist)
    );

    -- The monitor's working snapshot, persisted incrementally.
    CREATE TABLE snapshot_entries(
        folder_id TEXT NOT NULL,
        path TEXT NOT NULL,                     -- absolute
        device INTEGER NOT NULL,
        inode INTEGER NOT NULL,
        kind TEXT NOT NULL,
        size INTEGER NOT NULL,
        modified_ns INTEGER NOT NULL,
        changed_ns INTEGER NOT NULL,
        link_count INTEGER NOT NULL,
        mode INTEGER NOT NULL,
        file_flags INTEGER NOT NULL,
        PRIMARY KEY(folder_id, path)
    ) WITHOUT ROWID;

    CREATE TABLE monitoring_gaps(
        id TEXT PRIMARY KEY,
        folder_id TEXT NOT NULL,
        reason TEXT NOT NULL,
        detected_at REAL NOT NULL,
        started_at REAL,
        ended_at REAL,
        detail TEXT NOT NULL,
        reconciled_changes INTEGER
    );
    CREATE INDEX monitoring_gaps_detected ON monitoring_gaps(detected_at);

    -- Created now so later phases extend rather than invent the schema (Phases 6–8).
    CREATE TABLE incidents(
        id INTEGER PRIMARY KEY,
        folder_id TEXT,
        rule TEXT NOT NULL,
        severity TEXT NOT NULL,
        status TEXT NOT NULL,
        opened_at REAL NOT NULL,
        closed_at REAL,
        summary TEXT NOT NULL,
        evidence TEXT
    );
    CREATE TABLE recovery_records(
        id INTEGER PRIMARY KEY,
        record_id INTEGER REFERENCES file_records(id) ON DELETE SET NULL,
        source TEXT NOT NULL,
        destination TEXT,
        status TEXT NOT NULL,
        created_at REAL NOT NULL,
        completed_at REAL,
        detail TEXT
    );
    CREATE TABLE developer_sessions(
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        folder_id TEXT,
        started_at REAL NOT NULL,
        ended_at REAL,
        summary TEXT
    );
    CREATE TABLE settings(
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
    );
    """)
}
