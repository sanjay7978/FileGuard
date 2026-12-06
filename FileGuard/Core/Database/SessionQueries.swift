import Foundation

/// Developer sessions (schema v4) and cloud-state queries over the monitor's snapshot.
extension FileGuardDatabase {
    private static let sessionColumns = "id, name, started_at, ended_at, git_enabled, git_baseline, git_final, note"

    private func decodeGit(_ s: String?) -> [GitSnapshot] {
        guard let s, let d = s.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([GitSnapshot].self, from: d)) ?? []
    }

    private func encodeGit(_ g: [GitSnapshot]) -> String? {
        guard !g.isEmpty, let d = try? JSONEncoder().encode(g) else { return nil }
        return String(decoding: d, as: UTF8.self)
    }

    private func sessionRow(_ r: SQLiteRow) -> (Int64, DeveloperSession) {
        let id = r.int64(0)
        return (id, DeveloperSession(id: id, name: r.string(1), folderIDs: [], startedAt: r.date(2), endedAt: r.optionalDate(3),
                                     gitEnabled: r.int(4) != 0, gitBaseline: decodeGit(r.optionalString(5)),
                                     gitFinal: decodeGit(r.optionalString(6)), note: r.optionalString(7)))
    }

    private func attachFolders(_ s: DeveloperSession) throws -> DeveloperSession {
        var s = s
        s.folderIDs = try db.rows("SELECT folder_id FROM developer_session_folders WHERE session_id = ? ORDER BY folder_id", [s.id]) {
            UUID(uuidString: $0.string(0))
        }.compactMap { $0 }
        return s
    }

    public func insertSession(name: String, folderIDs: [MonitoredFolder.ID], startedAt: Date, gitEnabled: Bool,
                              gitBaseline: [GitSnapshot]) throws -> DeveloperSession {
        try db.transaction {
            try db.run("INSERT INTO developer_sessions(name, started_at, git_enabled, git_baseline) VALUES (?,?,?,?)",
                       [name, startedAt, gitEnabled, encodeGit(gitBaseline)])
            let id = db.lastInsertRowID
            for f in Set(folderIDs) {
                try db.run("INSERT INTO developer_session_folders(session_id, folder_id) VALUES (?,?)", [id, f])
            }
            return DeveloperSession(id: id, name: name, folderIDs: folderIDs.sorted { $0.uuidString < $1.uuidString },
                                    startedAt: startedAt, gitEnabled: gitEnabled, gitBaseline: gitBaseline)
        }
    }

    /// Ends a session (only if still active). Returns the updated session.
    public func endSession(_ id: Int64, at end: Date, gitFinal: [GitSnapshot]) throws -> DeveloperSession? {
        try db.run("UPDATE developer_sessions SET ended_at = ?, git_final = ? WHERE id = ? AND ended_at IS NULL",
                   [end, encodeGit(gitFinal), id])
        return try session(id)
    }

    public func renameSession(_ id: Int64, to name: String, note: String?) throws {
        try db.run("UPDATE developer_sessions SET name = ?, note = ? WHERE id = ?", [name, note, id])
    }

    /// Deletes the session record only. The file events it covered stay in history.
    public func deleteSession(_ id: Int64) throws {
        try db.run("DELETE FROM developer_sessions WHERE id = ?", [id])
    }

    public func session(_ id: Int64) throws -> DeveloperSession? {
        guard let s = try db.first("SELECT \(Self.sessionColumns) FROM developer_sessions WHERE id = ?", [id], { sessionRow($0).1 }) else { return nil }
        return try attachFolders(s)
    }

    public func sessions(limit: Int = 500) throws -> [DeveloperSession] {
        try db.rows("SELECT \(Self.sessionColumns) FROM developer_sessions ORDER BY started_at DESC, id DESC LIMIT ?", [limit]) {
            sessionRow($0).1
        }.map(attachFolders)
    }

    public func activeSession() throws -> DeveloperSession? {
        guard let s = try db.first("SELECT \(Self.sessionColumns) FROM developer_sessions WHERE ended_at IS NULL ORDER BY started_at DESC LIMIT 1", [], { sessionRow($0).1 }) else { return nil }
        return try attachFolders(s)
    }

    /// Stored events of the given folders observed in [from, to], oldest first, at most `limit` (+ whether more exist).
    public func events(folderIDs: [MonitoredFolder.ID], from: Date, to: Date, limit: Int) throws -> (events: [FileEvent], truncated: Bool) {
        guard !folderIDs.isEmpty else { return ([], false) }
        let marks = Array(repeating: "?", count: folderIDs.count).joined(separator: ",")
        var args: [SQLBindable] = folderIDs.map { $0 as SQLBindable }
        args += [from, to, limit + 1]
        var rows = try db.rows("""
            SELECT \(Self.eventColumns) FROM file_events
            WHERE folder_id IN (\(marks)) AND observed_at >= ? AND observed_at <= ?
            ORDER BY observed_at, id LIMIT ?
            """, args, Self.event)
        let truncated = rows.count > limit
        if truncated { rows.removeLast() }
        return (rows, truncated)
    }

    // MARK: Cloud state (from the monitor's snapshot — no filesystem access, nothing downloaded)

    /// Files known in a folder's snapshot, and how many of them are cloud placeholders (SF_DATALESS).
    public func cloudCounts(folderID: MonitoredFolder.ID) throws -> (files: Int, placeholders: Int, placeholderBytes: Int64) {
        try db.first("""
            SELECT count(*), COALESCE(sum((file_flags & 1073741824) != 0), 0),
                   COALESCE(sum(CASE WHEN (file_flags & 1073741824) != 0 THEN size ELSE 0 END), 0)
            FROM snapshot_entries WHERE folder_id = ? AND kind = 'file'
            """, [folderID]) { (Int($0.int64(0)), Int($0.int64(1)), $0.int64(2)) } ?? (0, 0, 0)
    }

    /// Cloud placeholders under an absolute path (used before running Git, which could otherwise download them).
    public func placeholderCount(folderID: MonitoredFolder.ID, under absolutePath: String) throws -> Int {
        let pat = Self.escapeLike(absolutePath) + "/%"
        return Int(try db.scalarInt("""
            SELECT count(*) FROM snapshot_entries
            WHERE folder_id = ? AND kind = 'file' AND (file_flags & 1073741824) != 0 AND path LIKE ? ESCAPE '\\'
            """, [folderID, pat]))
    }

    /// Cloud download-state events of a folder since a date (newest first).
    public func cloudEvents(folderID: MonitoredFolder.ID, since: Date, limit: Int = 200) throws -> [FileEvent] {
        try events(matching: EventQuery(folderID: folderID, kinds: [.contentEvicted, .contentDownloaded], from: since, limit: limit))
    }
}
