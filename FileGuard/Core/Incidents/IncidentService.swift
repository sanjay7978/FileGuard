import Foundation

/// IncidentDetectionEngine: feeds stored events and gaps through the detector, persists incidents with their
/// evidence, applies the notification policy, and lets the user review or dismiss incidents.
/// It never changes files, stops processes or blocks apps (spec Phase 6).
public actor IncidentService {
    private let database: FileGuardDatabase
    private let notifier: any IncidentNotifier
    private let clock: @Sendable () -> Date
    private var detector: IncidentDetector
    private var policy = NotificationPolicy()
    private var folderNames: [MonitoredFolder.ID: String] = [:]
    private var lastBaselineRefresh = Date.distantPast
    private let broadcast = Broadcast<IncidentUpdate>(replayLatest: false, bufferSize: 256)

    public init(database: FileGuardDatabase, notifier: any IncidentNotifier, settings: DetectionSettings = .default,
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.notifier = notifier
        self.clock = clock
        self.detector = IncidentDetector(settings: settings)
    }

    /// Loads persisted settings (call once at start).
    public func loadSettings() async {
        if let s = try? await database.detectionSettings() { detector.settings = s }
    }

    public nonisolated func updates() -> AsyncStream<IncidentUpdate> { broadcast.stream() }
    public var settings: DetectionSettings { detector.settings }

    public func updateSettings(_ s: DetectionSettings) async throws {
        detector.settings = s
        try await database.saveDetectionSettings(s)
    }

    public func setFolderNames(_ names: [MonitoredFolder.ID: String]) { folderNames = names }

    // MARK: - Ingestion (called by the monitoring engine after events are stored)

    public func process(_ events: [FileEvent]) async {
        guard !events.isEmpty else { return }
        await refreshBaselinesIfNeeded()
        let names = folderNames
        let updates = detector.ingest(events) { names[$0] ?? "the monitored folder" }
        for (update, evidence) in updates { await publish(update, evidence: evidence) }
    }

    public func process(gap: MonitoringGap) async {
        let names = folderNames
        if let update = detector.ingest(gap: gap, folderName: { names[$0] ?? "the monitored folder" }) {
            await publish(update, evidence: [])
        }
    }

    private func publish(_ update: IncidentUpdate, evidence: [UUID]) async {
        var incident = update.incident
        // Keep the user's decision if the incident was already reviewed/dismissed in the database.
        if case .changed = update, let stored = try? await database.incident(id: incident.id) {
            incident.status = stored.status
            incident.reviewNote = stored.reviewNote
        }
        do {
            try await database.upsertIncident(incident, evidence: evidence)
        } catch {
            Log.database.error("Incident save failed: \(String(describing: error), privacy: .private)")
        }
        let now = clock()
        if policy.shouldNotify(update, settings: detector.settings, now: now) {
            var escalated = false
            if case .grew(_, let e) = update { escalated = e }
            await notifier.notify(incident, escalated: escalated)
            try? await database.markIncidentNotified(incident.id, at: now)
        }
        broadcast.send(update)
        Log.monitoring.notice("Incident \(incident.rule.rawValue, privacy: .public) severity \(incident.severity.rawValue, privacy: .public)")
    }

    /// Folder-level statistics for the unusual-activity rule, refreshed at most every 15 minutes.
    private func refreshBaselinesIfNeeded() async {
        let now = clock()
        guard detector.settings.unusualActivity.enabled, now.timeIntervalSince(lastBaselineRefresh) > 900 else { return }
        lastBaselineRefresh = now
        let window = Double(detector.settings.unusualActivity.windowMinutes * 60)
        for id in folderNames.keys {
            // Exclude the last window so a burst in progress doesn't inflate its own baseline.
            let b = try? await database.activityBaseline(folderID: id, window: window, days: 7, now: now.addingTimeInterval(-window))
            detector.setBaseline(b, for: id)
        }
    }

    /// Test hook: set a baseline directly.
    public func setBaseline(_ b: IncidentDetector.Baseline?, for folder: MonitoredFolder.ID) {
        detector.setBaseline(b, for: folder)
        lastBaselineRefresh = clock()
    }

    // MARK: - Review

    public func incidents(statuses: Set<IncidentStatus>? = nil, limit: Int = 200) async -> [Incident] {
        (try? await database.incidents(statuses: statuses, limit: limit)) ?? []
    }

    public func markReviewed(_ id: UUID, note: String? = nil) async { await setStatus(id, .reviewed, note: note) }

    /// Dismiss as not a problem. Optionally exclude a location from future detection (it is still monitored).
    public func dismiss(_ id: UUID, note: String? = nil, ignoreLocation: String? = nil) async {
        if let loc = ignoreLocation?.trimmingCharacters(in: CharacterSet(charactersIn: " /")), !loc.isEmpty,
           !detector.settings.exclusions.contains(loc) {
            var s = detector.settings
            s.exclusions.append(loc.contains("/") ? loc + "/" : loc)
            try? await updateSettings(s)
        }
        await setStatus(id, .dismissed, note: note)
    }

    public func reopen(_ id: UUID) async { await setStatus(id, .open, note: nil) }

    private func setStatus(_ id: UUID, _ status: IncidentStatus, note: String?) async {
        let now = clock()
        try? await database.setIncidentStatus(id, status, note: note, at: now)
        if status != .open, let i = try? await database.incident(id: id) {
            detector.close(incidentID: id)
            policy.acknowledge(folder: i.folderID, rule: i.rule)
        }
        if let i = try? await database.incident(id: id) { broadcast.send(.changed(i)) }
    }

    public func evidence(for id: UUID, limit: Int = 500) async -> [FileEvent] {
        (try? await database.evidenceEvents(forIncident: id, limit: limit)) ?? []
    }

    public func openCount() async -> Int { (try? await database.openIncidentCount()) ?? 0 }
}

/// The parent folder shared by most affected paths (suggested "ignore this location").
public func commonLocation(of paths: [String]) -> String? {
    let parents = paths.map { ($0 as NSString).deletingLastPathComponent }.filter { !$0.isEmpty }
    guard !parents.isEmpty else { return nil }
    var counts: [String: Int] = [:]
    for p in parents { counts[p, default: 0] += 1 }
    guard let (best, n) = counts.max(by: { $0.value < $1.value }), Double(n) >= 0.6 * Double(paths.count) else { return nil }
    return best
}
