import Foundation

/// Versions (schema v3) and recovery records.
extension FileGuardDatabase {
    static let versionColumns = "id, folder_id, record_id, path, name, sha256, size, modified_at, captured_at"

    static func version(_ r: SQLiteRow) -> FileVersion {
        FileVersion(id: r.int64(0), folderID: UUID(uuidString: r.string(1)) ?? UUID(), recordID: r.optionalInt64(2),
                    path: r.string(3), name: r.string(4), sha256: r.string(5), size: r.int64(6),
                    modifiedAt: r.optionalDate(7), capturedAt: r.date(8))
    }

    public func hasVersionObject(_ sha: String) throws -> Bool {
        try db.scalarInt("SELECT count(*) FROM version_objects WHERE sha256 = ?", [sha]) > 0
    }

    /// Adds a version row (and the object row if new) in one transaction.
    public func insertVersion(folderID: UUID, recordID: Int64?, path: String, sha: String, size: Int64, modifiedAt: Date?,
                              capturedAt: Date, eventID: UUID?) throws -> FileVersion {
        try db.transaction {
            try db.run("INSERT OR IGNORE INTO version_objects(sha256, size, stored_at) VALUES (?,?,?)", [sha, size, capturedAt])
            try db.run("""
                INSERT INTO file_versions(folder_id, record_id, path, name, sha256, size, modified_at, captured_at, event_uuid)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [folderID, recordID, path, (path as NSString).lastPathComponent, sha, size, modifiedAt, capturedAt, eventID])
            return FileVersion(id: db.lastInsertRowID, folderID: folderID, recordID: recordID, path: path,
                               name: (path as NSString).lastPathComponent, sha256: sha, size: size, modifiedAt: modifiedAt,
                               capturedAt: capturedAt)
        }
    }

    /// Newest first.
    public func versions(ofRecord id: Int64) throws -> [FileVersion] {
        try db.rows("SELECT \(Self.versionColumns) FROM file_versions WHERE record_id = ? ORDER BY captured_at DESC, id DESC", [id], Self.version)
    }

    public func latestVersion(folderID: UUID, path: String) throws -> FileVersion? {
        try db.first("SELECT \(Self.versionColumns) FROM file_versions WHERE folder_id = ? AND path = ? ORDER BY captured_at DESC, id DESC LIMIT 1",
                     [folderID, path], Self.version)
    }

    public func versionStorageBytes() throws -> Int64 { try db.scalarInt("SELECT COALESCE(sum(size), 0) FROM version_objects") }
    public func versionCount() throws -> Int { Int(try db.scalarInt("SELECT count(*) FROM file_versions")) }

    /// Retention, then quota (oldest first). Returns objects no longer referenced (to delete from disk).
    public func enforceVersionPolicy(retentionCutoff: Date, quotaBytes: Int64) throws -> (deletedVersions: Int, orphanedObjects: [String]) {
        try db.transaction {
            try db.run("DELETE FROM file_versions WHERE captured_at < ?", [retentionCutoff])
            var deleted = db.changes
            func orphans() throws -> [String] {
                try db.rows("SELECT sha256 FROM version_objects o WHERE NOT EXISTS (SELECT 1 FROM file_versions v WHERE v.sha256 = o.sha256)", []) { $0.string(0) }
            }
            var gone = try orphans()
            for sha in gone { try db.run("DELETE FROM version_objects WHERE sha256 = ?", [sha]) }
            while try db.scalarInt("SELECT COALESCE(sum(size), 0) FROM version_objects") > quotaBytes {
                guard let oldest = try db.first("SELECT id FROM file_versions ORDER BY captured_at, id LIMIT 1", [], { $0.int64(0) }) else { break }
                try db.run("DELETE FROM file_versions WHERE id = ?", [oldest])
                deleted += 1
                let more = try orphans()
                for sha in more { try db.run("DELETE FROM version_objects WHERE sha256 = ?", [sha]) }
                gone += more
            }
            return (deleted, gone)
        }
    }

    /// Deletes all versions (optionally of one folder). Returns objects to remove from disk.
    public func deleteVersions(folderID: UUID? = nil) throws -> [String] {
        try db.transaction {
            if let f = folderID { try db.run("DELETE FROM file_versions WHERE folder_id = ?", [f]) } else { try db.run("DELETE FROM file_versions") }
            let orphans = try db.rows("SELECT sha256 FROM version_objects o WHERE NOT EXISTS (SELECT 1 FROM file_versions v WHERE v.sha256 = o.sha256)", []) { $0.string(0) }
            for sha in orphans { try db.run("DELETE FROM version_objects WHERE sha256 = ?", [sha]) }
            return orphans
        }
    }

    // MARK: Recovery records

    public func recordRecovery(recordID: Int64?, source: String, destination: String?, succeeded: Bool, detail: String?,
                               sha256: String?, verified: Bool, startedAt: Date, finishedAt: Date) throws {
        try db.run("""
            INSERT INTO recovery_records(record_id, source, destination, status, created_at, completed_at, detail, sha256, verified)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, [recordID, source, destination, succeeded ? "completed" : "failed", startedAt, finishedAt, detail, sha256, verified])
    }

    public func recoveryRecords(limit: Int = 200) throws -> [RecoveryRecord] {
        try db.rows("SELECT id, record_id, source, destination, status, created_at, completed_at, detail, sha256, verified FROM recovery_records ORDER BY created_at DESC LIMIT ?",
                    [limit]) { r in
            RecoveryRecord(id: r.int64(0), recordID: r.optionalInt64(1), source: r.string(2), destination: r.optionalString(3),
                           status: r.string(4), createdAt: r.date(5), completedAt: r.optionalDate(6), detail: r.optionalString(7),
                           sha256: r.optionalString(8), verified: r.int(9) != 0)
        }
    }

    // MARK: Versioning settings

    static let versioningSettingsKey = "versioning.settings"

    public func versioningSettings() throws -> VersioningSettings {
        guard let s = try setting(Self.versioningSettingsKey), let v = try? JSONDecoder().decode(VersioningSettings.self, from: Data(s.utf8)) else {
            return .default
        }
        return v
    }

    public func saveVersioningSettings(_ v: VersioningSettings) throws {
        try setSetting(Self.versioningSettingsKey, String(decoding: try JSONEncoder().encode(v), as: UTF8.self))
    }
}
