import Foundation
import SQLite3

/// FileGuard's SQLite database (ADR-0009). One actor owns one connection; every write is transactional.
///
/// Responsibilities: event history + file records (identity followed across renames/moves), historical
/// name search, monitoring checkpoints and snapshots, gaps, folders, settings, retention, integrity.
///
/// Durability rule: if events cannot be written (disk full, I/O error), they are kept in a bounded retry
/// buffer and retried on the next write; checkpoints are refused until the buffer is flushed, so the
/// monitor's resume point can never get ahead of the stored history. If the buffer overflows, the number
/// of lost events is recorded as a monitoring gap once storage works again — never silently.
public actor FileGuardDatabase: HistoryStore, CheckpointPersistence {
    public nonisolated let url: URL?
    public nonisolated let recovery: DatabaseRecovery?
    /// Module-internal so query extensions in other files (InvestigationQueries.swift) can use it.
    let db: SQLiteConnection
    private var retryBuffer: [FileEvent] = []
    private var lostEventsByFolder: [MonitoredFolder.ID: Int] = [:]
    public let maxRetryBuffer: Int

    // MARK: - Opening, configuration, recovery

    /// Opens (or creates) the database at `url`, migrating it to the latest schema. If the file is damaged
    /// or not a database, it is moved aside (kept for the user) and a fresh database is created;
    /// `recovery` then describes what happened. A schema NEWER than this app is never touched.
    public static func open(at url: URL, migrator: Migrator = Migrator(), maxRetryBuffer: Int = 100_000,
                            now: Date = Date()) throws -> FileGuardDatabase {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let c = try connect(url.path, migrator: migrator, now: now)
            return FileGuardDatabase(connection: c, url: url, recovery: nil, maxRetryBuffer: maxRetryBuffer)
        } catch let e as SQLiteError where e.isCorruption {
            let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
            let backup = url.deletingLastPathComponent().appendingPathComponent("history-damaged-\(stamp).sqlite")
            let fm = FileManager.default
            try fm.moveItem(at: url, to: backup)
            for suffix in ["-wal", "-shm"] { try? fm.removeItem(atPath: url.path + suffix) }
            Log.database.error("Database damaged (\(e.code, privacy: .public)); moved aside and recreated")
            let c = try connect(url.path, migrator: migrator, now: now)
            return FileGuardDatabase(connection: c, url: url,
                                     recovery: DatabaseRecovery(backupURL: backup, reason: e.message),
                                     maxRetryBuffer: maxRetryBuffer)
        }
    }

    /// In-memory database (tests, demo, or last-resort fallback).
    public static func inMemory(migrator: Migrator = Migrator(), maxRetryBuffer: Int = 100_000) throws -> FileGuardDatabase {
        FileGuardDatabase(connection: try connect(":memory:", migrator: migrator, now: Date()), url: nil, recovery: nil,
                          maxRetryBuffer: maxRetryBuffer)
    }

    private static func connect(_ path: String, migrator: Migrator, now: Date) throws -> SQLiteConnection {
        let fm = FileManager.default
        if path != ":memory:" && !fm.fileExists(atPath: path) {
            // Create owner-only BEFORE SQLite opens it: SQLite gives the -wal/-shm files the same permissions,
            // and they contain recent history pages (private paths).
            fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let c = try SQLiteConnection(path: path)
        if c.userVersion == 0 {
            // Must precede the first table: lets retention return space to the OS gradually.
            try c.execute("PRAGMA auto_vacuum = INCREMENTAL")
        }
        if path != ":memory:" { try c.execute("PRAGMA journal_mode = WAL") }
        // secure_delete=FAST: deleted rows are overwritten in pages already being written (retention, clear) at no extra I/O.
        try c.execute("PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON; PRAGMA temp_store = MEMORY; PRAGMA secure_delete = FAST")
        let check = try c.first("PRAGMA quick_check") { $0.string(0) } ?? "no result"
        guard check == "ok" else { throw SQLiteError(code: SQLITE_CORRUPT, message: check, sql: "PRAGMA quick_check") }
        try migrator.migrate(c, now: now)
        if path != ":memory:" {
            for p in [path, path + "-wal", path + "-shm"] where fm.fileExists(atPath: p) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p)
            }
        }
        return c
    }

    init(connection: SQLiteConnection, url: URL?, recovery: DatabaseRecovery?, maxRetryBuffer: Int) {
        db = connection
        self.url = url
        self.recovery = recovery
        self.maxRetryBuffer = maxRetryBuffer
    }

    public var schemaVersion: Int { db.userVersion }

    // MARK: - Event persistence

    public func append(_ events: [FileEvent]) throws { _ = try storeNew(events) }

    /// Like `append`, but returns which of `events` were newly stored. Replays (same raw FSEvents ids as a stored
    /// event) are skipped and not returned, so callers don't feed them to incidents, versions or the UI again.
    @discardableResult
    public func storeNew(_ events: [FileEvent]) throws -> [FileEvent] {
        guard !events.isEmpty || !retryBuffer.isEmpty else { return [] }
        let batch = retryBuffer + events
        let incoming = Set(events.map(\.id))
        var stored: [FileEvent] = []
        do {
            try db.transaction {
                stored = []
                for e in batch where try write(e) && incoming.contains(e.id) { stored.append(e) }
                try writeLostEventGaps(now: batch.last?.observedAt ?? Date())
            }
            retryBuffer.removeAll()
            lostEventsByFolder.removeAll()
            return stored
        } catch let error as SQLiteError where !Self.isStorageError(error) && batch.count > 1 {
            // A failure that isn't "storage unavailable" (e.g. a constraint) must not hold back the other events:
            // write them one by one; only the failing ones stay buffered for retry (bounded below). Phase 9 fix.
            var failed: [FileEvent] = []
            stored = []
            for e in batch {
                do {
                    if try db.transaction({ try write(e) }), incoming.contains(e.id) { stored.append(e) }
                } catch { failed.append(e) }
            }
            retryBuffer = failed
            if retryBuffer.count > maxRetryBuffer {
                let overflow = retryBuffer.prefix(retryBuffer.count - maxRetryBuffer)
                for e in overflow { lostEventsByFolder[e.folderID, default: 0] += 1 }
                retryBuffer.removeFirst(overflow.count)
            }
            Log.database.error("\(failed.count, privacy: .public) event(s) could not be written and are kept for retry: \(String(describing: error), privacy: .private)")
            if !failed.isEmpty { throw FileGuardError.storageFailure(underlying: String(describing: error)) }
            return stored
        } catch {
            retryBuffer = batch
            if retryBuffer.count > maxRetryBuffer {
                let overflow = retryBuffer.prefix(retryBuffer.count - maxRetryBuffer)
                for e in overflow { lostEventsByFolder[e.folderID, default: 0] += 1 }
                retryBuffer.removeFirst(overflow.count)
            }
            Log.database.error("Event write failed, \(self.retryBuffer.count, privacy: .public) buffered: \(String(describing: error), privacy: .private)")
            throw FileGuardError.storageFailure(underlying: String(describing: error))
        }
    }

    /// Errors that mean "storage unavailable right now" (retry later) rather than "this data can't be written".
    static func isStorageError(_ e: SQLiteError) -> Bool {
        [SQLITE_FULL, SQLITE_IOERR, SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_NOMEM, SQLITE_PROTOCOL]
            .contains(e.code & 0xFF)
    }


    public var pendingWriteCount: Int { retryBuffer.count }

    /// Retries buffered events. Returns true when nothing is left unsaved.
    @discardableResult
    public func flushPendingWrites() -> Bool {
        guard !retryBuffer.isEmpty else { return true }
        return (try? append([])) != nil
    }

    private func writeLostEventGaps(now: Date) throws {
        for (folder, n) in lostEventsByFolder where n > 0 {
            try upsertGapRow(MonitoringGap(folderID: folder, reason: .storageFailure, detectedAt: now,
                                           detail: "\(n) event(s) could not be saved because storage was unavailable (for example, the disk was full). Changes during that time are missing from history.",
                                           reconciledChanges: nil))
        }
    }

    /// Writes one event and updates the file record it belongs to. Runs inside the caller's transaction.
    /// Returns false when the event is a replay that is already stored (nothing written).
    @discardableResult
    private func write(_ e: FileEvent) throws -> Bool {
        // After a crash, monitoring resumes from the last checkpoint and macOS replays the same raw events: they are
        // re-derived with new UUIDs. The raw FSEvents IDs identify them, so a replay is never stored twice (Phase 9).
        if !e.sourceEventIDs.isEmpty,
           try db.scalarInt("""
               SELECT count(*) FROM file_events WHERE folder_id = ? AND path = ? AND kind = ? AND source_event_ids = ? LIMIT 1
               """, [e.folderID, e.path, e.kind.rawValue, e.sourceEventIDs.map(String.init).joined(separator: ",")]) > 0 {
            return false
        }
        let now = e.observedAt
        var recordID: Int64?
        switch e.kind {
        case .created, .movedIntoScope, .hardLinkCreated:
            if let r = try presentRecord(e.folderID, e.path), try recordIdentity(r) == e.identity || e.identity == nil {
                try touch(r, e)
                recordID = r
            } else {
                if let stale = try presentRecord(e.folderID, e.path) { try markRemoved(stale, at: now) }
                recordID = try insertRecord(e, status: .present)
            }

        case .modified, .metadataChanged, .contentEvicted, .contentDownloaded:
            if let r = try presentRecord(e.folderID, e.path) {
                try touch(r, e)
                recordID = r
            } else {
                recordID = try insertRecord(e, status: .present)
            }

        case .renamed, .moved:
            let prev = e.previousPath ?? e.path
            let source = try e.identity.flatMap { try presentRecord(e.folderID, identity: $0, at: prev) }
                ?? (try presentRecord(e.folderID, prev))
            if let occupant = try presentRecord(e.folderID, e.path), occupant != source {
                try markRemoved(occupant, at: now)   // something was overwritten at the destination
            }
            if let r = source {
                try relocate(r, to: e.path, at: now)
                try touch(r, e)
                if e.itemKind == .directory { try relocateDescendants(e.folderID, from: prev, to: e.path, at: now) }
                recordID = r
            } else {
                recordID = try insertRecord(e, status: .present)
                if let p = e.previousPath { try addPath(recordID!, p, at: now) }
            }

        case .replaced:
            // Atomic save: history continues by PATH (the identity changes, see ADR-0002).
            let r = try presentRecord(e.folderID, e.path) ?? insertRecord(e, status: .present)
            try touch(r, e)
            if let tmp = e.previousPath, let t = try presentRecord(e.folderID, tmp), t != r {
                try db.run("UPDATE file_records SET status = 'merged', merged_into = ?, removed_at = ?, last_seen_at = ? WHERE id = ?",
                           [r, now, now, t])
            }
            recordID = r

        case .removed:
            if let r = try presentRecord(e.folderID, e.path) {
                try markRemoved(r, at: now)
                if e.itemKind == .directory { try markDescendantsRemoved(e.folderID, under: e.path, at: now) }
                recordID = r
            } else {
                recordID = try insertRecord(e, status: .removed)
            }

        case .transient:
            recordID = nil
        }

        try db.run("""
            INSERT OR IGNORE INTO file_events(uuid, folder_id, record_id, kind, confidence, path, previous_path, name,
                previous_name, item_kind, device, inode, observed_at, source_event_ids, raw_flags, size, modified_at,
                notes, origin)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [e.id, e.folderID, recordID, e.kind.rawValue, e.confidence.rawValue, e.path, e.previousPath,
                  Self.name(e.path), e.previousPath.map(Self.name), e.itemKind?.rawValue,
                  e.identity?.device, e.identity?.inode, e.observedAt,
                  e.sourceEventIDs.isEmpty ? nil : e.sourceEventIDs.map(String.init).joined(separator: ","),
                  e.rawFlags, e.size, e.modifiedAt, Self.encodeNotes(e.notes), e.origin.rawValue])
        return true
    }

    // MARK: Record helpers

    private static func name(_ path: String) -> String { path == "." ? "" : (path as NSString).lastPathComponent }

    private func presentRecord(_ folder: UUID, _ path: String) throws -> Int64? {
        try db.first("SELECT id FROM file_records WHERE folder_id = ? AND current_path = ? AND status = 'present' ORDER BY id DESC LIMIT 1",
                     [folder, path]) { $0.int64(0) }
    }

    private func presentRecord(_ folder: UUID, identity: FileIdentity, at path: String) throws -> Int64? {
        try db.first("SELECT id FROM file_records WHERE folder_id = ? AND device = ? AND inode = ? AND status = 'present' AND current_path = ? LIMIT 1",
                     [folder, identity.device, identity.inode, path]) { $0.int64(0) }
    }

    private func recordIdentity(_ id: Int64) throws -> FileIdentity? {
        try db.first("SELECT device, inode FROM file_records WHERE id = ?", [id]) { r in
            r.isNull(0) ? nil : FileIdentity(device: r.uint64(0), inode: r.uint64(1))
        } ?? nil
    }

    private func insertRecord(_ e: FileEvent, status: RecordStatus) throws -> Int64 {
        try db.run("""
            INSERT INTO file_records(folder_id, device, inode, item_kind, current_path, current_name, status,
                first_seen_at, last_seen_at, removed_at, size, modified_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
            """, [e.folderID, e.identity?.device, e.identity?.inode, e.itemKind?.rawValue, e.path, Self.name(e.path),
                  status.rawValue, e.observedAt, e.observedAt, status == .removed ? e.observedAt : nil, e.size, e.modifiedAt])
        let id = db.lastInsertRowID
        try addPath(id, e.path, at: e.observedAt)
        return id
    }

    /// Updates last-seen metadata (and identity, which changes on atomic saves).
    private func touch(_ id: Int64, _ e: FileEvent) throws {
        try db.run("""
            UPDATE file_records SET last_seen_at = ?, size = COALESCE(?, size), modified_at = COALESCE(?, modified_at),
                device = COALESCE(?, device), inode = COALESCE(?, inode), item_kind = COALESCE(?, item_kind)
            WHERE id = ?
            """, [e.observedAt, e.size, e.modifiedAt, e.identity?.device, e.identity?.inode, e.itemKind?.rawValue, id])
    }

    private func relocate(_ id: Int64, to path: String, at now: Date) throws {
        try db.run("UPDATE file_records SET current_path = ?, current_name = ?, last_seen_at = ? WHERE id = ?",
                   [path, Self.name(path), now, id])
        try addPath(id, path, at: now)
    }

    private func addPath(_ id: Int64, _ path: String, at now: Date) throws {
        let name = Self.name(path).searchNormalized
        try db.run("INSERT OR IGNORE INTO record_paths(record_id, path, name, first_seen_at, last_seen_at) VALUES (?,?,?,?,?)",
                   [id, path, name, now, now])
        if db.changes == 1 {
            let known = try db.scalarInt("SELECT count(*) FROM record_paths WHERE record_id = ? AND name = ?", [id, name])
            if known == 1 && !name.isEmpty { try db.run("INSERT INTO name_index(name, record_id) VALUES (?, ?)", [name, id]) }
        } else {
            try db.run("UPDATE record_paths SET last_seen_at = ? WHERE record_id = ? AND path = ?", [now, id, path])
        }
    }

    private func markRemoved(_ id: Int64, at now: Date) throws {
        try db.run("UPDATE file_records SET status = 'removed', removed_at = ?, last_seen_at = ? WHERE id = ?", [now, now, id])
    }

    /// Range predicate over the (folder_id, current_path) index: "dir/" ≤ path < "dir0" ('0' follows '/').
    private static let underPrefix = "folder_id = ? AND status = 'present' AND current_path >= ? AND current_path < ?"

    private func relocateDescendants(_ folder: UUID, from old: String, to new: String, at now: Date) throws {
        let lo = old + "/", hi = old + "0"
        let n = old.utf8.count
        try db.run("""
            INSERT OR IGNORE INTO record_paths(record_id, path, name, first_seen_at, last_seen_at)
            SELECT id, ? || substr(current_path, ?), current_name, ?, ? FROM file_records WHERE \(Self.underPrefix)
            """, [new, n + 1, now, now, folder, lo, hi])
        try db.run("UPDATE file_records SET current_path = ? || substr(current_path, ?), last_seen_at = ? WHERE \(Self.underPrefix)",
                   [new, n + 1, now, folder, lo, hi])
    }

    private func markDescendantsRemoved(_ folder: UUID, under path: String, at now: Date) throws {
        try db.run("UPDATE file_records SET status = 'removed', removed_at = ?, last_seen_at = ? WHERE \(Self.underPrefix)",
                   [now, now, folder, path + "/", path + "0"])
    }

    private static func encodeNotes(_ notes: [String]) -> String? {
        guard !notes.isEmpty, let d = try? JSONEncoder().encode(notes) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    private static func decodeNotes(_ s: String?) -> [String] {
        guard let s, let a = try? JSONDecoder().decode([String].self, from: Data(s.utf8)) else { return [] }
        return a
    }

    // MARK: - Reading events

    static let eventColumns = """
        uuid, folder_id, kind, confidence, path, previous_path, item_kind, device, inode, observed_at,
        source_event_ids, notes, origin, raw_flags, size, modified_at
        """

    static func event(_ r: SQLiteRow) -> FileEvent {
        let ids = r.optionalString(10)?.split(separator: ",").compactMap { UInt64($0) } ?? []
        return FileEvent(id: UUID(uuidString: r.string(0)) ?? UUID(), folderID: UUID(uuidString: r.string(1)) ?? UUID(),
                         kind: FileEventKind(rawValue: r.string(2)) ?? .transient,
                         confidence: Confidence(rawValue: r.string(3)) ?? .unknown,
                         path: r.string(4), previousPath: r.optionalString(5),
                         itemKind: r.optionalString(6).flatMap(ItemKind.init(rawValue:)),
                         identity: r.isNull(7) ? nil : FileIdentity(device: r.uint64(7), inode: r.uint64(8)),
                         observedAt: r.date(9), sourceEventIDs: ids, notes: decodeNotes(r.optionalString(11)),
                         origin: DataOrigin(rawValue: r.string(12)) ?? .live,
                         rawFlags: r.isNull(13) ? nil : UInt32(truncatingIfNeeded: r.int64(13)),
                         size: r.optionalInt64(14), modifiedAt: r.optionalDate(15))
    }

    public func recentEvents(limit: Int, offset: Int) throws -> [FileEvent] {
        guard limit > 0, offset >= 0 else { return [] }
        return try db.rows("SELECT \(Self.eventColumns) FROM file_events ORDER BY observed_at DESC, id DESC LIMIT ? OFFSET ?",
                           [limit, offset], Self.event)
    }

    public func count() throws -> Int { Int(try db.scalarInt("SELECT count(*) FROM file_events")) }

    public func events(matching q: EventQuery) throws -> [FileEvent] {
        var clauses: [String] = []
        var args: [SQLBindable] = []
        if let f = q.folderID { clauses.append("folder_id = ?"); args.append(f) }
        if let r = q.recordID { clauses.append("record_id = ?"); args.append(r) }
        if let from = q.from { clauses.append("observed_at >= ?"); args.append(from) }
        if let to = q.to { clauses.append("observed_at <= ?"); args.append(to) }
        if let kinds = q.kinds, !kinds.isEmpty {
            clauses.append("kind IN (\(Array(repeating: "?", count: kinds.count).joined(separator: ",")))")
            args += kinds.map(\.rawValue).sorted()
        }
        if let c = q.confidences, !c.isEmpty {
            clauses.append("confidence IN (\(Array(repeating: "?", count: c.count).joined(separator: ",")))")
            args += c.map(\.rawValue).sorted()
        }
        if let t = q.text?.trimmingCharacters(in: .whitespaces), !t.isEmpty {
            let pat = "%" + Self.escapeLike(t) + "%"
            clauses.append("(path LIKE ? ESCAPE '\\' OR previous_path LIKE ? ESCAPE '\\')")
            args += [pat, pat]
        }
        if let x = q.fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")), !x.isEmpty {
            clauses.append("name LIKE ? ESCAPE '\\'")
            args.append("%." + Self.escapeLike(x))
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        args += [max(0, q.limit), max(0, q.offset)]
        return try db.rows("SELECT \(Self.eventColumns) FROM file_events \(whereSQL) ORDER BY observed_at DESC, id DESC LIMIT ? OFFSET ?",
                           args, Self.event)
    }

    /// A record's events in chronological order (its "story").
    public func history(ofRecord id: Int64) throws -> [FileEvent] {
        try db.rows("SELECT \(Self.eventColumns) FROM file_events WHERE record_id = ? ORDER BY observed_at, id", [id], Self.event)
    }

    /// Events per `bucket`-second interval and kind since `since` (for charts).
    public func activityHistogram(since: Date, bucket: TimeInterval, folderID: MonitoredFolder.ID? = nil) throws -> [ActivityBucket] {
        let b = max(60, bucket)
        var sql = "SELECT CAST(observed_at / ? AS INTEGER) AS slot, kind, count(*) FROM file_events WHERE observed_at >= ?"
        var args: [SQLBindable] = [b, since]
        if let f = folderID { sql += " AND folder_id = ?"; args.append(f) }
        sql += " GROUP BY slot, kind ORDER BY slot"
        return try db.rows(sql, args) { r in
            ActivityBucket(start: Date(timeIntervalSince1970: Double(r.int64(0)) * b),
                           kind: FileEventKind(rawValue: r.string(1)) ?? .transient, count: r.int(2))
        }
    }

    public func summary(since: Date) throws -> ActivitySummary {
        ActivitySummary(
            eventsInWindow: Int(try db.scalarInt("SELECT count(*) FROM file_events WHERE observed_at >= ?", [since])),
            removalsInWindow: Int(try db.scalarInt("SELECT count(*) FROM file_events WHERE observed_at >= ? AND kind = 'removed'", [since])),
            presentFiles: Int(try db.scalarInt("SELECT count(*) FROM file_records WHERE status = 'present' AND (item_kind IS NULL OR item_kind != 'directory')")),
            openGaps: Int(try db.scalarInt("SELECT count(*) FROM monitoring_gaps WHERE started_at IS NOT NULL AND ended_at IS NULL AND reason != 'inaccessible-items'")))
    }

    /// The file record an event belongs to (nil for transient events or after retention).
    public func recordID(forEvent id: UUID) throws -> Int64? {
        try db.first("SELECT record_id FROM file_events WHERE uuid = ?", [id]) { $0.optionalInt64(0) } ?? nil
    }

    /// Gaps of one folder that overlap [from, to] (to judge how complete a file's history is).
    public func gaps(folderID: MonitoredFolder.ID, overlapping from: Date, _ to: Date) throws -> [MonitoringGap] {
        try recentGaps(limit: 10_000).filter { g in
            g.folderID == folderID && (g.startedAt ?? g.detectedAt) <= to && (g.endedAt ?? g.detectedAt) >= from
        }
    }

    // MARK: - Records & search

    static let recordColumns = "id, folder_id, device, inode, item_kind, current_path, current_name, status, first_seen_at, last_seen_at, removed_at, size, modified_at"

    static func record(_ r: SQLiteRow) -> FileRecord {
        FileRecord(id: r.int64(0), folderID: UUID(uuidString: r.string(1)) ?? UUID(),
                   identity: r.isNull(2) ? nil : FileIdentity(device: r.uint64(2), inode: r.uint64(3)),
                   itemKind: r.optionalString(4).flatMap(ItemKind.init(rawValue:)), currentPath: r.string(5),
                   currentName: r.string(6), status: RecordStatus(rawValue: r.string(7)) ?? .removed,
                   firstSeenAt: r.date(8), lastSeenAt: r.date(9), removedAt: r.optionalDate(10),
                   size: r.optionalInt64(11), modifiedAt: r.optionalDate(12))
    }

    public func record(id: Int64) throws -> FileRecord? {
        try db.first("SELECT \(Self.recordColumns) FROM file_records WHERE id = ?", [id], Self.record)
    }

    /// Every path the record has had, oldest first.
    public func paths(ofRecord id: Int64) throws -> [String] {
        try db.rows("SELECT path FROM record_paths WHERE record_id = ? ORDER BY first_seen_at, path", [id]) { $0.string(0) }
    }

    /// Search by current or any previous name: case-insensitive substring, Unicode-normalized.
    /// Uses the trigram index for ≥3 characters, otherwise a scan of known names.
    public func searchFiles(_ q: FileSearchQuery) throws -> [FileSearchResult] {
        let text = q.text.trimmingCharacters(in: .whitespaces).searchNormalized
        guard !text.isEmpty || q.hasNonTextFilters else { return [] }
        let pattern = "%" + Self.escapeLike(text) + "%"
        var clauses: [String] = []
        var args: [SQLBindable] = []
        if !text.isEmpty {
            if text.count >= 3 && !text.contains("%") && !text.contains("_") && !text.contains("\\") {
                clauses.append("r.id IN (SELECT record_id FROM name_index WHERE name LIKE ?)")   // trigram-accelerated
                args.append("%" + text + "%")
            } else {
                clauses.append("r.id IN (SELECT record_id FROM record_paths WHERE name LIKE ? ESCAPE '\\')")
                args.append(pattern)
            }
        }
        if let p = q.pathContains?.trimmingCharacters(in: CharacterSet(charactersIn: " /")), !p.isEmpty {
            // Known path: matches any path the file has had (current or former).
            clauses.append("EXISTS (SELECT 1 FROM record_paths kp WHERE kp.record_id = r.id AND kp.path LIKE ? ESCAPE '\\')")
            args.append("%" + Self.escapeLike(p.searchNormalized) + "%")
        }
        if let x = q.fileExtension?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")), !x.isEmpty {
            clauses.append("EXISTS (SELECT 1 FROM record_paths xp WHERE xp.record_id = r.id AND xp.name LIKE ? ESCAPE '\\')")
            args.append("%." + Self.escapeLike(x.searchNormalized))
        }
        // Time range: the file was known to FileGuard at some point inside [from, to].
        if let from = q.seenFrom { clauses.append("COALESCE(r.removed_at, r.last_seen_at) >= ?"); args.append(from) }
        if let to = q.seenTo { clauses.append("r.first_seen_at <= ?"); args.append(to) }
        if let f = q.folderID { clauses.append("r.folder_id = ?"); args.append(f) }
        if !q.includeRemoved { clauses.append("r.status = 'present'") }
        args += [max(0, q.limit), max(0, q.offset)]
        let records = try db.rows("""
            SELECT \(Self.recordColumns.split(separator: ",").map { "r." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
            FROM file_records r WHERE \(clauses.joined(separator: " AND "))
            ORDER BY (r.status = 'present') DESC, r.last_seen_at DESC, r.id DESC LIMIT ? OFFSET ?
            """, args, Self.record)
        return try records.map { rec in
            let names = text.isEmpty ? [] :
                try db.rows("SELECT DISTINCT name FROM record_paths WHERE record_id = ? AND name LIKE ? ESCAPE '\\' ORDER BY first_seen_at",
                            [rec.id, pattern]) { $0.string(0) }
            return FileSearchResult(record: rec, matchedNames: names)
        }
    }

    static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - Checkpoints (CheckpointPersistence)

    public func loadCheckpoint(_ folderID: MonitoredFolder.ID) -> FolderCheckpoint? {
        do {
            guard let head = try db.first("SELECT root_path, volume_uuid, last_event_id, saved_at, pending FROM monitoring_checkpoints WHERE folder_id = ?",
                                          [folderID], { r in (r.string(0), r.optionalString(1), r.uint64(2), r.date(3), r.optionalData(4)) }) else { return nil }
            let entries = try db.rows("SELECT path, device, inode, kind, size, modified_ns, changed_ns, link_count, mode, file_flags FROM snapshot_entries WHERE folder_id = ?",
                                      [folderID]) { r in
                FileEntry(path: r.string(0), identity: FileIdentity(device: r.uint64(1), inode: r.uint64(2)),
                          kind: ItemKind(rawValue: r.string(3)) ?? .other, size: r.int64(4), modifiedNs: r.int64(5),
                          changedNs: r.int64(6), linkCount: r.uint64(7), mode: UInt32(truncatingIfNeeded: r.int64(8)),
                          fileFlags: UInt32(truncatingIfNeeded: r.int64(9)))
            }
            let pending = head.4.flatMap { try? PropertyListDecoder().decode([EventNormalizer.PendingRemoval].self, from: $0) } ?? []
            return FolderCheckpoint(folderID: folderID, rootPath: head.0, volumeUUID: head.1, lastEventID: head.2,
                                    savedAt: head.3, snapshot: SnapshotStore(entries), pending: pending)
        } catch {
            Log.database.error("Checkpoint unreadable: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    public func saveCheckpoint(_ u: CheckpointUpdate) throws {
        // Never let the resume point overtake unsaved history.
        guard flushPendingWrites() else {
            throw FileGuardError.storageFailure(underlying: "\(retryBuffer.count) event(s) not yet saved")
        }
        let pendingData = u.pending.isEmpty ? nil : try PropertyListEncoder().encode(u.pending)
        do {
            try db.transaction {
                switch u.snapshot {
                case .full(let all):
                    try db.run("DELETE FROM snapshot_entries WHERE folder_id = ?", [u.folderID])
                    for e in all { try upsertEntry(u.folderID, e) }
                case .delta(let ups, let dels):
                    for p in dels { try db.run("DELETE FROM snapshot_entries WHERE folder_id = ? AND path = ?", [u.folderID, p]) }
                    for e in ups { try upsertEntry(u.folderID, e) }
                }
                try db.run("""
                    INSERT INTO monitoring_checkpoints(folder_id, root_path, volume_uuid, last_event_id, saved_at, pending)
                    VALUES (?,?,?,?,?,?)
                    ON CONFLICT(folder_id) DO UPDATE SET root_path = excluded.root_path, volume_uuid = excluded.volume_uuid,
                        last_event_id = excluded.last_event_id, saved_at = excluded.saved_at, pending = excluded.pending
                    """, [u.folderID, u.rootPath, u.volumeUUID, u.lastEventID, u.savedAt, pendingData])
            }
        } catch {
            throw FileGuardError.storageFailure(underlying: String(describing: error))
        }
    }

    private func upsertEntry(_ folder: UUID, _ e: FileEntry) throws {
        try db.run("""
            INSERT OR REPLACE INTO snapshot_entries(folder_id, path, device, inode, kind, size, modified_ns, changed_ns,
                link_count, mode, file_flags) VALUES (?,?,?,?,?,?,?,?,?,?,?)
            """, [folder, e.path, e.identity.device, e.identity.inode, e.kind.rawValue, e.size, e.modifiedNs, e.changedNs,
                  e.linkCount, e.mode, e.fileFlags])
    }

    public func deleteCheckpoint(_ folderID: MonitoredFolder.ID) {
        try? db.transaction {
            try db.run("DELETE FROM snapshot_entries WHERE folder_id = ?", [folderID])
            try db.run("DELETE FROM monitoring_checkpoints WHERE folder_id = ?", [folderID])
        }
    }

    // MARK: - Folders & settings

    public func folders() throws -> [MonitoredFolder] {
        try db.rows("SELECT id, display_name, path, bookmark, added_at, origin FROM monitored_folders WHERE removed_at IS NULL ORDER BY sort_order, added_at",
                    []) { r in
            MonitoredFolder(id: UUID(uuidString: r.string(0)) ?? UUID(), displayName: r.string(1), path: r.string(2),
                            bookmark: r.optionalData(3), addedAt: r.date(4), origin: DataOrigin(rawValue: r.string(5)) ?? .live)
        }
    }

    public func upsertFolder(_ f: MonitoredFolder) throws {
        try db.run("""
            INSERT INTO monitored_folders(id, display_name, path, bookmark, added_at, origin) VALUES (?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET display_name = excluded.display_name, path = excluded.path,
                bookmark = excluded.bookmark, removed_at = NULL
            """, [f.id, f.displayName, f.path, f.bookmark, f.addedAt, f.origin.rawValue])
    }

    /// Soft delete: the folder stops being monitored, its recorded history stays searchable.
    public func markFolderRemoved(_ id: MonitoredFolder.ID, at now: Date) throws {
        try db.transaction {
            try db.run("UPDATE monitored_folders SET removed_at = ? WHERE id = ?", [now, id])
            try db.run("DELETE FROM snapshot_entries WHERE folder_id = ?", [id])
            try db.run("DELETE FROM monitoring_checkpoints WHERE folder_id = ?", [id])
        }
    }

    public func setting(_ key: String) throws -> String? {
        try db.first("SELECT value FROM settings WHERE key = ?", [key]) { $0.string(0) }
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value {
            try db.run("INSERT INTO settings(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
        } else {
            try db.run("DELETE FROM settings WHERE key = ?", [key])
        }
    }

    // MARK: - Gaps

    public func upsertGap(_ g: MonitoringGap) throws { try upsertGapRow(g) }

    private func upsertGapRow(_ g: MonitoringGap) throws {
        try db.run("""
            INSERT INTO monitoring_gaps(id, folder_id, reason, detected_at, started_at, ended_at, detail, reconciled_changes)
            VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET ended_at = excluded.ended_at, detail = excluded.detail,
                reconciled_changes = excluded.reconciled_changes
            """, [g.id, g.folderID, g.reason.rawValue, g.detectedAt, g.startedAt, g.endedAt, g.detail, g.reconciledChanges])
    }

    /// Newest first.
    public func recentGaps(limit: Int = 200) throws -> [MonitoringGap] {
        try db.rows("SELECT id, folder_id, reason, detected_at, started_at, ended_at, detail, reconciled_changes FROM monitoring_gaps ORDER BY detected_at DESC LIMIT ?",
                    [limit]) { r in
            MonitoringGap(id: UUID(uuidString: r.string(0)) ?? UUID(), folderID: UUID(uuidString: r.string(1)) ?? UUID(),
                          reason: GapReason(rawValue: r.string(2)) ?? .eventsDropped, detectedAt: r.date(3),
                          startedAt: r.optionalDate(4), endedAt: r.optionalDate(5), detail: r.string(6),
                          reconciledChanges: r.optionalInt64(7).map(Int.init))
        }
    }

    // MARK: - Clearing, retention, maintenance, integrity

    /// "Clear history": forgets all events, records, names, gaps, incidents, recovery records and developer sessions,
    /// then VACUUMs and truncates the WAL so the data is really removed from disk (not left in the -wal file).
    /// Monitoring state (folders, checkpoints, the current file list) is kept: it is needed to keep monitoring and is
    /// deleted when a folder is removed. Stored versions have their own "Delete All Versions" control.
    public func removeAll() throws {
        try db.transaction {
            for t in ["incident_events", "incidents", "file_events", "record_paths", "name_index", "recovery_records", "file_records",
                      "monitoring_gaps", "developer_session_folders", "developer_sessions"] {
                try db.run("DELETE FROM \(t)")
            }
        }
        retryBuffer.removeAll()
        lostEventsByFolder.removeAll()
        try db.execute("VACUUM")
        try? db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public var sizeInBytes: Int64 {
        let pages = (try? db.scalarInt("PRAGMA page_count")) ?? 0
        let free = (try? db.scalarInt("PRAGMA freelist_count")) ?? 0
        let size = (try? db.scalarInt("PRAGMA page_size")) ?? 4096
        return (pages - free) * size
    }

    /// Deletes history older than the policy allows and, if the database is still too large, the oldest
    /// events until it fits. Present (existing) file records and monitoring state are never deleted.
    /// - Parameter maxChunks: bounds the work done in one call (each chunk is ≤10,000 / 5,000 events), so the
    ///   database actor isn't held for long and event writes can interleave. `report.complete` says whether more
    ///   remains; the engine calls again until it is complete (Phase 9 fix).
    public func applyRetention(_ policy: RetentionPolicy, now: Date = Date(), maxChunks: Int = .max) throws -> RetentionReport {
        var report = RetentionReport()
        report.bytesBefore = sizeInBytes
        let cutoff = now.addingTimeInterval(-Double(max(1, policy.maxAgeDays)) * 86_400)
        var budget = maxChunks
        let aged = try deleteEvents("observed_at < ?", [cutoff], maxChunks: budget)
        report.eventsDeleted = aged.deleted
        budget -= aged.chunks
        if !aged.done {
            report.complete = false
            report.bytesAfter = sizeInBytes
            return report
        }
        report.gapsDeleted = try db.transaction { () -> Int in
            try db.run("DELETE FROM monitoring_gaps WHERE detected_at < ?", [cutoff])
            let gaps = db.changes
            // Closed incidents older than the cutoff go too (open ones stay until the user handles them).
            try db.run("DELETE FROM incidents WHERE status != 'open' AND updated_at < ?", [cutoff])
            return gaps
        }
        var guardrail = 0
        while sizeInBytes > policy.maxDatabaseBytes && guardrail < 10_000 {
            guardrail += 1
            if budget <= 0 { report.complete = false; break }
            budget -= 1
            let n = try db.transaction { () -> Int in
                try db.run("DELETE FROM file_events WHERE id IN (SELECT id FROM file_events ORDER BY observed_at, id LIMIT 5000)")
                return db.changes
            }
            report.eventsDeletedForSize += n
            report.recordsDeleted += try deleteOrphanRecords(before: now)
            try db.execute("PRAGMA incremental_vacuum")
            if n == 0 { break }   // nothing left to delete: the remaining size is monitoring state
        }
        report.recordsDeleted += try deleteOrphanRecords(before: cutoff)
        try db.execute("PRAGMA incremental_vacuum")
        report.bytesAfter = sizeInBytes
        return report
    }

    /// Deletes in chunks so a large purge never holds the write lock for long.
    private func deleteEvents(_ predicate: String, _ args: [SQLBindable], maxChunks: Int = .max) throws -> (deleted: Int, chunks: Int, done: Bool) {
        var total = 0, chunks = 0
        while chunks < maxChunks {
            chunks += 1
            let n = try db.transaction { () -> Int in
                try db.run("DELETE FROM file_events WHERE id IN (SELECT id FROM file_events WHERE \(predicate) LIMIT 10000)", args)
                return db.changes
            }
            total += n
            if n < 10_000 { return (total, chunks, true) }
        }
        return (total, chunks, false)
    }

    /// Removed/merged records with no remaining events and last seen before `date`.
    private func deleteOrphanRecords(before date: Date) throws -> Int {
        try db.transaction {
            let ids = try db.rows("""
                SELECT r.id FROM file_records r WHERE r.status != 'present' AND r.last_seen_at < ?
                AND NOT EXISTS (SELECT 1 FROM file_events e WHERE e.record_id = r.id)
                AND NOT EXISTS (SELECT 1 FROM file_records m WHERE m.merged_into = r.id)
                """, [date]) { $0.int64(0) }
            for id in ids {
                try db.run("DELETE FROM name_index WHERE record_id = ?", [id])
                try db.run("DELETE FROM record_paths WHERE record_id = ?", [id])
                try db.run("UPDATE recovery_records SET record_id = NULL WHERE record_id = ?", [id])
                try db.run("DELETE FROM file_records WHERE id = ?", [id])
            }
            return ids.count
        }
    }

    /// Full `PRAGMA integrity_check` (slow on big databases; quick_check runs at every open). Empty = healthy.
    public func integrityProblems() throws -> [String] {
        let rows = try db.rows("PRAGMA integrity_check", []) { $0.string(0) }
        let fk = try db.rows("PRAGMA foreign_key_check", []) { "foreign key violation in \($0.string(0))" }
        return (rows == ["ok"] ? [] : rows) + fk
    }

    /// Routine maintenance: planner statistics, WAL truncation, returning free pages to the OS.
    public func maintenance() throws {
        try db.execute("PRAGMA optimize")
        try db.execute("PRAGMA incremental_vacuum")
        if url != nil { try db.execute("PRAGMA wal_checkpoint(TRUNCATE)") }
    }

    public func statistics() throws -> DatabaseStatistics {
        DatabaseStatistics(events: Int(try db.scalarInt("SELECT count(*) FROM file_events")),
                           records: Int(try db.scalarInt("SELECT count(*) FROM file_records")),
                           presentRecords: Int(try db.scalarInt("SELECT count(*) FROM file_records WHERE status = 'present'")),
                           gaps: Int(try db.scalarInt("SELECT count(*) FROM monitoring_gaps")),
                           bytes: sizeInBytes, pendingWrites: retryBuffer.count)
    }

    // MARK: - Test hooks

    /// Runs raw SQL (tests only: e.g. simulating failures or inspecting the schema).
    func _execute(_ sql: String) throws { try db.execute(sql) }
    func _scalar(_ sql: String, _ args: [SQLBindable] = []) throws -> Int64 { try db.scalarInt(sql, args) }
}
