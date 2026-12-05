import Foundation

/// Incident persistence (schema v2).
extension FileGuardDatabase {
    private static let incidentColumns = """
        id, folder_id, rule, severity, status, opened_at, updated_at, closed_at, title, explanation, affected_count,
        sample_paths, kind_counts, first_event_at, last_event_at, recommendations, review_note, threshold, is_demo
        """

    private static func json<T: Encodable>(_ v: T) -> String? {
        (try? JSONEncoder().encode(v)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func decode<T: Decodable>(_ s: String?, as: T.Type) -> T? {
        s.flatMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    private static func incident(_ r: SQLiteRow) -> Incident {
        Incident(id: UUID(uuidString: r.string(0)) ?? UUID(), folderID: UUID(uuidString: r.string(1)) ?? UUID(),
                 rule: IncidentRule(rawValue: r.string(2)) ?? .bulkRemoval,
                 severity: IncidentSeverity(rawValue: r.int(3)) ?? .medium,
                 status: IncidentStatus(rawValue: r.string(4)) ?? .open,
                 openedAt: r.date(5), updatedAt: r.date(6), closedAt: r.optionalDate(7), title: r.string(8),
                 explanation: r.string(9), affectedCount: r.int(10),
                 samplePaths: decode(r.optionalString(11), as: [String].self) ?? [],
                 kindCounts: decode(r.optionalString(12), as: [String: Int].self) ?? [:],
                 firstEventAt: r.optionalDate(13), lastEventAt: r.optionalDate(14),
                 recommendations: decode(r.optionalString(15), as: [String].self) ?? [],
                 reviewNote: r.optionalString(16), thresholdDescription: r.string(17), isDemo: r.int(18) != 0)
    }

    /// Inserts or updates an incident and attaches evidence events. The user's status/note are never overwritten
    /// by detector updates (they are set only through `setIncidentStatus`).
    public func upsertIncident(_ i: Incident, evidence: [UUID] = []) throws {
        try db.transaction {
            try db.run("""
                INSERT INTO incidents(id, folder_id, rule, severity, status, opened_at, updated_at, closed_at, title, explanation,
                    affected_count, sample_paths, kind_counts, first_event_at, last_event_at, recommendations, review_note, threshold, is_demo)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET severity = excluded.severity, updated_at = excluded.updated_at,
                    title = excluded.title, explanation = excluded.explanation, affected_count = excluded.affected_count,
                    sample_paths = excluded.sample_paths, kind_counts = excluded.kind_counts,
                    first_event_at = excluded.first_event_at, last_event_at = excluded.last_event_at,
                    recommendations = excluded.recommendations, threshold = excluded.threshold
                """, [i.id, i.folderID, i.rule.rawValue, i.severity.rawValue, i.status.rawValue, i.openedAt, i.updatedAt,
                      i.closedAt, i.title, i.explanation, i.affectedCount, Self.json(i.samplePaths), Self.json(i.kindCounts),
                      i.firstEventAt, i.lastEventAt, Self.json(i.recommendations), i.reviewNote, i.thresholdDescription,
                      i.isDemo])
            for e in evidence {
                try db.run("INSERT OR IGNORE INTO incident_events(incident_id, event_uuid) VALUES (?, ?)", [i.id, e])
            }
        }
    }

    public func incident(id: UUID) throws -> Incident? {
        try db.first("SELECT \(Self.incidentColumns) FROM incidents WHERE id = ?", [id], Self.incident)
    }

    /// Newest first. `statuses` nil = all.
    public func incidents(statuses: Set<IncidentStatus>? = nil, limit: Int = 200) throws -> [Incident] {
        var sql = "SELECT \(Self.incidentColumns) FROM incidents"
        var args: [SQLBindable] = []
        if let s = statuses, !s.isEmpty {
            sql += " WHERE status IN (\(Array(repeating: "?", count: s.count).joined(separator: ",")))"
            args += s.map(\.rawValue).sorted()
        }
        sql += " ORDER BY opened_at DESC LIMIT ?"
        args.append(limit)
        return try db.rows(sql, args, Self.incident)
    }

    public func setIncidentStatus(_ id: UUID, _ status: IncidentStatus, note: String?, at now: Date) throws {
        try db.run("UPDATE incidents SET status = ?, review_note = ?, closed_at = ? WHERE id = ?",
                   [status.rawValue, note, status == .open ? nil : now, id])
    }

    public func markIncidentNotified(_ id: UUID, at now: Date) throws {
        try db.run("UPDATE incidents SET notified_at = ? WHERE id = ?", [now, id])
    }

    /// All evidence events of an incident, oldest first.
    public func evidenceEvents(forIncident id: UUID, limit: Int = 10_000) throws -> [FileEvent] {
        try db.rows("""
            SELECT \(Self.eventColumns) FROM file_events
            WHERE uuid IN (SELECT event_uuid FROM incident_events WHERE incident_id = ?)
            ORDER BY observed_at, id LIMIT ?
            """, [id, limit], Self.event)
    }

    public func evidenceCount(forIncident id: UUID) throws -> Int {
        Int(try db.scalarInt("SELECT count(*) FROM incident_events WHERE incident_id = ?", [id]))
    }

    public func openIncidentCount() throws -> Int {
        Int(try db.scalarInt("SELECT count(*) FROM incidents WHERE status = 'open'"))
    }

    /// Folder-level statistics for the unusual-activity baseline: average events per `window` over `days`,
    /// and how many hours of history that average is based on.
    public func activityBaseline(folderID: MonitoredFolder.ID, window: TimeInterval, days: Double, now: Date) throws -> IncidentDetector.Baseline {
        let since = now.addingTimeInterval(-days * 86_400)
        let first = try db.first("SELECT min(observed_at) FROM file_events WHERE folder_id = ? AND observed_at >= ?",
                                 [folderID, since]) { $0.optionalDate(0) } ?? nil
        guard let start = first else { return IncidentDetector.Baseline(averagePerWindow: 0, historyHours: 0) }
        let total = Double(try db.scalarInt("SELECT count(*) FROM file_events WHERE folder_id = ? AND observed_at >= ?", [folderID, start]))
        let span = max(window, now.timeIntervalSince(start))
        return IncidentDetector.Baseline(averagePerWindow: total / (span / window), historyHours: span / 3600)
    }

    // MARK: Detection settings

    static let detectionSettingsKey = "incidents.settings"

    public func detectionSettings() throws -> DetectionSettings {
        Self.decode(try setting(Self.detectionSettingsKey), as: DetectionSettings.self) ?? .default
    }

    public func saveDetectionSettings(_ s: DetectionSettings) throws {
        try setSetting(Self.detectionSettingsKey, Self.json(s))
    }
}
