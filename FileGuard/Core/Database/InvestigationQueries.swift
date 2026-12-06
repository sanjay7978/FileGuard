import Foundation

/// Read-only queries used by the InvestigationEngine. All bound parameters; all indexed paths.
extension FileGuardDatabase {
    public struct PathVisit: Sendable, Hashable {
        public let path: String
        public let firstSeen: Date
        public let lastSeen: Date
    }

    /// Every path the record has had, in the order FileGuard first saw it there.
    public func pathHistory(ofRecord id: Int64) throws -> [PathVisit] {
        try db.rows("SELECT path, first_seen_at, last_seen_at FROM record_paths WHERE record_id = ? ORDER BY first_seen_at, path",
                    [id]) { PathVisit(path: $0.string(0), firstSeen: $0.date(1), lastSeen: $0.date(2)) }
    }

    /// Other records that have had any of `names` (exact, Unicode-normalized). Different files — never assumed equal.
    public func records(sharingNames names: [String], excluding id: Int64, limit: Int = 20) throws -> [FileRecord] {
        let normalized = Array(Set(names.map(\.searchNormalized))).filter { !$0.isEmpty }
        guard !normalized.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: normalized.count).joined(separator: ",")
        let cols = Self.recordColumns.split(separator: ",").map { "r." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
        return try db.rows("""
            SELECT \(cols) FROM file_records r
            WHERE r.id != ? AND r.id IN (SELECT record_id FROM record_paths WHERE name IN (\(marks)))
            ORDER BY r.last_seen_at DESC LIMIT ?
            """, [id] + normalized + [limit], Self.record)
    }

    /// Records (any folder) with the same device + inode, other than `id`.
    public func records(withIdentity identity: FileIdentity, excluding id: Int64) throws -> [FileRecord] {
        try db.rows("SELECT \(Self.recordColumns) FROM file_records WHERE device = ? AND inode = ? AND id != ? ORDER BY first_seen_at",
                    [identity.device, identity.inode, id], Self.record)
    }

    /// Temporary files of atomic saves that became this record's content.
    public func recordsMerged(into id: Int64) throws -> [FileRecord] {
        try db.rows("SELECT \(Self.recordColumns) FROM file_records WHERE merged_into = ? ORDER BY last_seen_at", [id], Self.record)
    }

    /// Where the monitor's latest snapshot has this identity in `folderID` (absolute paths).
    public func snapshotPaths(folderID: MonitoredFolder.ID, identity: FileIdentity) throws -> [String] {
        try db.rows("SELECT path FROM snapshot_entries WHERE folder_id = ? AND device = ? AND inode = ?",
                    [folderID, identity.device, identity.inode]) { $0.string(0) }
    }

    /// Folder rename/move events in a time window (to explain paths that changed with a parent folder).
    public func folderMoves(folderID: MonitoredFolder.ID, from: Date, to: Date) throws -> [FileEvent] {
        try db.rows("""
            SELECT \(Self.eventColumns) FROM file_events
            WHERE folder_id = ? AND item_kind = 'directory' AND kind IN ('renamed', 'moved') AND observed_at BETWEEN ? AND ?
            ORDER BY observed_at, id
            """, [folderID, from, to], Self.event)
    }

    /// Records first seen in a window (candidates for "where did it go").
    public func records(firstSeenFrom from: Date, to: Date, excluding id: Int64, limit: Int = 200) throws -> [FileRecord] {
        try db.rows("SELECT \(Self.recordColumns) FROM file_records WHERE first_seen_at BETWEEN ? AND ? AND id != ? ORDER BY first_seen_at LIMIT ?",
                    [from, to, id, limit], Self.record)
    }

    /// Records removed in a window (candidates for "where did it come from").
    public func records(removedFrom from: Date, to: Date, excluding id: Int64, limit: Int = 200) throws -> [FileRecord] {
        try db.rows("SELECT \(Self.recordColumns) FROM file_records WHERE status = 'removed' AND removed_at BETWEEN ? AND ? AND id != ? ORDER BY removed_at DESC LIMIT ?",
                    [from, to, id, limit], Self.record)
    }

    /// The first event of a record (how FileGuard first learned about it).
    public func firstEvent(ofRecord id: Int64) throws -> FileEvent? {
        try db.first("SELECT \(Self.eventColumns) FROM file_events WHERE record_id = ? ORDER BY observed_at, id LIMIT 1", [id], Self.event)
    }

    public func lastEvent(ofRecord id: Int64) throws -> FileEvent? {
        try db.first("SELECT \(Self.eventColumns) FROM file_events WHERE record_id = ? ORDER BY observed_at DESC, id DESC LIMIT 1", [id], Self.event)
    }
}

extension FileGuardDatabase {
    /// For a `merged` record: the record whose content it became.
    public func mergedInto(recordID id: Int64) throws -> Int64? {
        try db.first("SELECT merged_into FROM file_records WHERE id = ?", [id]) { $0.optionalInt64(0) } ?? nil
    }
}

extension FileGuardDatabase {
    /// Files that left their folder, most recent first (candidates for recovery).
    public func removedRecords(limit: Int = 100) throws -> [FileRecord] {
        try db.rows("SELECT \(Self.recordColumns) FROM file_records WHERE status = 'removed' AND (item_kind IS NULL OR item_kind != 'directory') ORDER BY removed_at DESC LIMIT ?",
                    [limit], Self.record)
    }
}
