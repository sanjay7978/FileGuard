import FileGuardCore
import Foundation
import Observation

/// Sidebar destinations. Unimplemented ones are listed separately and clearly labelled.
enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case dashboard, activity, search, folders, incidents, recovery, developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: "Dashboard"
        case .activity: "Activity"
        case .search: "Find a File"
        case .folders: "Folders"
        case .incidents: "Incidents"
        case .recovery: "Recovery"
        case .developer: "Developer Sessions"
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.33percent"
        case .activity: "list.bullet.rectangle"
        case .search: "magnifyingglass"
        case .folders: "folder"
        case .incidents: "exclamationmark.shield"
        case .recovery: "arrow.uturn.backward.circle"
        case .developer: "hammer"
        }
    }

    /// The roadmap phase that delivers a not-yet-available screen (none are pending after Phase 8).
    var plannedPhase: Int? { nil }

    static let available: [SidebarItem] = [.dashboard, .activity, .search, .folders, .incidents, .recovery, .developer]
    static let comingLater: [SidebarItem] = []
}

/// UI-facing state for the whole app. Lives on the main actor; queries run in the database actor.
/// The model never writes history: services persist events before notifying (see FileMonitoringService).
@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment
    private(set) var status: MonitoringStatus = .starting
    /// Newest first, bounded (live feed for the menu bar and dashboard).
    private(set) var recentEvents: [FileEvent] = []
    private(set) var totalEventCount = 0
    private(set) var folders: [FolderStatus] = []
    /// Newest first, bounded.
    private(set) var gaps: [MonitoringGap] = []
    /// Incremented whenever new events are stored; screens re-query (debounced) when it changes.
    private(set) var dataVersion = 0
    var lastError: FileGuardError?
    let startupError: FileGuardError?

    // Navigation
    var selection: SidebarItem? = .dashboard
    /// File record shown in the details inspector.
    var inspectedRecordID: Int64?
    var showInspector = false
    var showOnboarding = false
    /// Text pushed into Find a File from elsewhere (menu bar, keyboard shortcut).
    var pendingSearchText: String?
    /// Activity filter pushed from an incident ("Show in Activity").
    var pendingActivityFocus: (folderID: MonitoredFolder.ID, from: Date, to: Date)?

    // Incidents
    private(set) var incidents: [Incident] = []
    var selectedIncidentID: UUID?
    private(set) var detectionSettings = DetectionSettings.default

    // Developer sessions
    private(set) var activeSession: DeveloperSession?
    var selectedSessionID: Int64?
    /// Bumped when sessions are started, stopped, renamed or deleted.
    private(set) var sessionsVersion = 0

    // Recovery & versioning
    var recoveryRecordID: Int64?
    private(set) var versioningSettings = VersioningSettings.default
    var openIncidentCount: Int { incidents.filter { $0.status == .open }.count }

    static let recentLimit = 50
    static let gapLimit = 100
    private var subscriptions: [Task<Void, Never>] = []
    private var started = false

    init(environment: AppEnvironment, startupError: FileGuardError? = nil) {
        self.environment = environment
        self.startupError = startupError ?? environment.startupIssue
    }

    var database: FileGuardDatabase { environment.database }
    var isDemo: Bool { environment.isDemo }
    var canTogglePause: Bool {
        switch status {
        case .monitoring, .paused, .degraded: true
        default: false
        }
    }
    var openGaps: [MonitoringGap] { gaps.filter { $0.startedAt != nil && $0.endedAt == nil && $0.reason != .inaccessibleItems } }
    var unavailableFolders: [FolderStatus] {
        folders.filter { if case .unavailable = $0.state { return true }; return false }
    }

    /// Idempotent. Subscribes to service streams, loads persisted history, then starts monitoring.
    func start() async {
        guard !started else { return }
        started = true
        Log.app.info("Starting (demo: \(self.isDemo, privacy: .public))")
        let m = environment.monitoring
        let statusStream = m.statusUpdates()
        let eventStream = m.events()
        let gapStream = m.gaps()
        let folderStream = m.folderUpdates()
        subscriptions.append(Task { [weak self] in for await s in statusStream { self?.status = s } })
        subscriptions.append(Task { [weak self] in for await batch in eventStream { self?.record(batch) } })
        subscriptions.append(Task { [weak self] in for await g in gapStream { self?.record(g) } })
        subscriptions.append(Task { [weak self] in for await f in folderStream { self?.apply(f) } })
        let incidentStream = environment.incidents.updates()
        subscriptions.append(Task { [weak self] in for await u in incidentStream { self?.record(u) } })
        await environment.incidents.loadSettings()
        detectionSettings = await environment.incidents.settings
        await environment.versions.loadSettings()
        versioningSettings = await environment.versions.settings
        if environment.seedDemoHistory { try? await DemoData.seed(database) }
        await loadPersistedHistory()
        activeSession = try? await environment.sessions.activeSession()
        await m.start()
        if !isDemo && !environment.settings.hasCompletedOnboarding && folders.isEmpty { showOnboarding = true }
    }

    func togglePause() async {
        if status.isPaused { await environment.monitoring.resume() } else { await environment.monitoring.pause() }
    }

    func addFolder(_ url: URL) async {
        do {
            try await environment.monitoring.addFolder(at: url)
        } catch let e as FileGuardError {
            lastError = e
        } catch {
            lastError = .monitoringUnavailable(reason: String(describing: error))
        }
    }

    func relinkFolder(_ id: MonitoredFolder.ID, to url: URL) async {
        do {
            try await environment.monitoring.relinkFolder(id: id, to: url)
        } catch let e as FileGuardError {
            lastError = e
        } catch {
            lastError = .monitoringUnavailable(reason: String(describing: error))
        }
    }

    func updateExclusions(_ rules: ExclusionRules) async {
        do {
            try await environment.monitoring.setUserExclusions(rules)
        } catch let e as FileGuardError {
            lastError = e
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    func removeFolder(_ id: MonitoredFolder.ID) async {
        await environment.monitoring.removeFolder(id: id)
    }

    func completeOnboarding() {
        environment.settings.hasCompletedOnboarding = true
        showOnboarding = false
    }

    /// Shows what was recorded in earlier sessions (history survives restarts).
    func loadPersistedHistory() async {
        do {
            recentEvents = try await environment.history.recentEvents(limit: Self.recentLimit, offset: 0)
            totalEventCount = try await environment.history.count()
            gaps = try await database.recentGaps(limit: Self.gapLimit)
            incidents = await environment.incidents.incidents()
            dataVersion += 1
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    func inspect(_ event: FileEvent) async {
        if let id = try? await database.recordID(forEvent: event.id) {
            inspectedRecordID = id
            showInspector = true
        }
    }

    func inspect(recordID: Int64) {
        inspectedRecordID = recordID
        showInspector = true
    }

    func find(_ text: String? = nil) {
        selection = .search
        pendingSearchText = text
    }

    func clearHistory() async {
        do {
            try await environment.history.removeAll()
            recentEvents = []
            totalEventCount = 0
            gaps = []
            incidents = []
            inspectedRecordID = nil
            dataVersion += 1
            Log.app.notice("History cleared by user")
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    func shutdown() async {
        await environment.monitoring.stop()
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
    }

    func folderName(_ id: MonitoredFolder.ID) -> String {
        folders.first { $0.folder.id == id }?.folder.displayName ?? (id == MockMonitoringService.demoFolder.id ? "Demo Folder" : "Removed folder")
    }

    func folderStatus(_ id: MonitoredFolder.ID) -> FolderStatus? { folders.first { $0.folder.id == id } }

    /// An investigator bound to the folders monitored right now. Only folders that are actively monitored
    /// (and therefore readable) are used to verify locations; demo folders are never checked on disk.
    func makeInvestigator() -> InvestigationEngine {
        let demoID = MockMonitoringService.demoFolder.id
        let roots: [MonitoredFolder.ID: String] = Dictionary(uniqueKeysWithValues: folders.compactMap { f in
            f.folder.origin == .live && f.state == .monitoring ? (f.folder.id, f.folder.path) : nil
        })
        let names: [MonitoredFolder.ID: String] = Dictionary(uniqueKeysWithValues: folders.map { ($0.folder.id, $0.folder.displayName) })
        return InvestigationEngine(database: database, folderRoot: { roots[$0] },
                                   folderName: { names[$0] ?? ($0 == demoID ? "Demo Folder" : "a folder no longer monitored") },
                                   isDemoFolder: { $0 == demoID })
    }

    // MARK: UI update coalescing (Phase 9)
    // Every observed property change re-renders the views that read it. Under activity, events and folder counters
    // change constantly, so they are applied to the observable state at most every `uiCoalesce` (events) and
    // `folderCoalesce` (counters/timestamps only). Folder STATE changes (e.g. unavailable) are applied immediately.
    // Measured: one change per second with the window open cost ~14 % CPU before this (docs/PERFORMANCE.md).

    static let uiCoalesce: Duration = .milliseconds(500)
    static let folderCoalesce: Duration = .seconds(1)
    private var pendingEvents: [FileEvent] = []
    private var pendingEventCount = 0
    private var eventFlushScheduled = false
    private var pendingFolders: [FolderStatus]?
    private var folderFlushScheduled = false

    private func record(_ batch: [FileEvent]) {
        guard !batch.isEmpty else { return }
        pendingEvents.append(contentsOf: batch)
        if pendingEvents.count > Self.recentLimit { pendingEvents.removeFirst(pendingEvents.count - Self.recentLimit) }
        pendingEventCount += batch.count
        guard !eventFlushScheduled else { return }
        eventFlushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.uiCoalesce)
            self?.flushEvents()
        }
    }

    private func flushEvents() {
        eventFlushScheduled = false
        guard pendingEventCount > 0 else { return }
        recentEvents.insert(contentsOf: pendingEvents.reversed(), at: 0)
        if recentEvents.count > Self.recentLimit { recentEvents.removeLast(recentEvents.count - Self.recentLimit) }
        totalEventCount += pendingEventCount
        pendingEvents.removeAll(keepingCapacity: true)
        pendingEventCount = 0
        dataVersion += 1
    }

    private func apply(_ f: [FolderStatus]) {
        let structural = f.map { [$0.id.uuidString, $0.state.title, $0.folder.displayName, $0.folder.path] }
            != folders.map { [$0.id.uuidString, $0.state.title, $0.folder.displayName, $0.folder.path] }
        if structural {
            folders = f
            pendingFolders = nil
            return
        }
        guard f != folders else { return }
        pendingFolders = f
        guard !folderFlushScheduled else { return }
        folderFlushScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.folderCoalesce)
            guard let self else { return }
            self.folderFlushScheduled = false
            if let p = self.pendingFolders { self.folders = p; self.pendingFolders = nil }
        }
    }

    // MARK: Recovery

    func makeRecoveryEngine() -> RecoveryEngine {
        RecoveryEngine(database: database, versions: environment.versions, investigator: makeInvestigator())
    }

    func openRecovery(recordID: Int64) {
        recoveryRecordID = recordID
        selection = .recovery
    }

    func updateVersioningSettings(_ v: VersioningSettings) async {
        do {
            try await environment.versions.updateSettings(v)
            versioningSettings = v
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    // MARK: Developer sessions

    /// Folders as session inputs. Only live folders being monitored now get a root (so Git can be read there).
    func sessionFolders(_ ids: [MonitoredFolder.ID]? = nil) -> [DeveloperSessionService.FolderInput] {
        folders.filter { ids?.contains($0.folder.id) ?? true }.map { f in
            DeveloperSessionService.FolderInput(id: f.folder.id, name: f.folder.displayName,
                                                root: f.folder.origin == .live && f.state == .monitoring ? f.folder.path : nil)
        }
    }

    var folderNames: [MonitoredFolder.ID: String] {
        var names = Dictionary(uniqueKeysWithValues: folders.map { ($0.folder.id, $0.folder.displayName) })
        names[MockMonitoringService.demoFolder.id] = names[MockMonitoringService.demoFolder.id] ?? "Demo Folder"
        return names
    }

    func startSession(name: String, folderIDs: [MonitoredFolder.ID], compareGit: Bool) async -> Bool {
        do {
            let s = try await environment.sessions.start(name: name, folders: sessionFolders(folderIDs), compareGit: compareGit)
            activeSession = s
            selectedSessionID = s.id
            sessionsVersion += 1
            return true
        } catch {
            lastError = .monitoringUnavailable(reason: error.localizedDescription)
            return false
        }
    }

    func stopActiveSession() async {
        guard let s = activeSession else { return }
        do {
            let ended = try await environment.sessions.stop(s.id, folders: sessionFolders(s.folderIDs))
            activeSession = nil
            selectedSessionID = ended.id
            selection = .developer
        } catch {
            lastError = .monitoringUnavailable(reason: error.localizedDescription)
        }
        sessionsVersion += 1
    }

    func renameSession(_ id: Int64, to name: String, note: String?) async {
        try? await environment.sessions.rename(id, to: name, note: note)
        if activeSession?.id == id { activeSession = try? await environment.sessions.activeSession() }
        sessionsVersion += 1
    }

    func deleteSession(_ id: Int64) async {
        try? await environment.sessions.delete(id)
        if activeSession?.id == id { activeSession = nil }
        if selectedSessionID == id { selectedSessionID = nil }
        sessionsVersion += 1
    }

    /// Storage/cloud facts for a folder. Asks macOS (metadata only) only for live folders monitored now.
    func cloudDiagnosis(for f: FolderStatus) async -> CloudFolderDiagnosis? {
        guard f.folder.origin == .live else { return nil }
        let live = f.state == .monitoring
        let path = f.folder.path
        let location = live ? await Task.detached { CloudDiagnostics.location(of: path) }.value : CloudDiagnostics.classify(path: path)
        let counts = (try? await database.cloudCounts(folderID: f.folder.id)) ?? (files: 0, placeholders: 0, placeholderBytes: 0)
        let recent = (try? await database.cloudEvents(folderID: f.folder.id, since: Date().addingTimeInterval(-7 * 86_400))) ?? []
        return CloudDiagnostics.diagnose(location: location, files: counts.files, placeholders: counts.placeholders,
                                         placeholderBytes: counts.placeholderBytes,
                                         recentEvictions: recent.filter { $0.kind == .contentEvicted }.count,
                                         recentDownloads: recent.filter { $0.kind == .contentDownloaded }.count,
                                         isUnavailable: f.state.isUnavailable)
    }

    // MARK: Incidents

    func markReviewed(_ id: UUID, note: String?) async { await environment.incidents.markReviewed(id, note: note) }

    func dismiss(_ id: UUID, note: String?, ignoreLocation: String?) async {
        await environment.incidents.dismiss(id, note: note, ignoreLocation: ignoreLocation)
        detectionSettings = await environment.incidents.settings
    }

    func reopen(_ id: UUID) async { await environment.incidents.reopen(id) }

    func updateDetectionSettings(_ s: DetectionSettings) async {
        do {
            try await environment.incidents.updateSettings(s)
            detectionSettings = s
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    func showIncident(_ id: UUID) {
        selection = .incidents
        selectedIncidentID = id
    }

    func showInActivity(_ i: Incident) {
        pendingActivityFocus = (i.folderID, (i.firstEventAt ?? i.openedAt).addingTimeInterval(-60), (i.lastEventAt ?? i.updatedAt).addingTimeInterval(60))
        selection = .activity
    }

    private func record(_ u: IncidentUpdate) {
        let i = u.incident
        if let idx = incidents.firstIndex(where: { $0.id == i.id }) {
            incidents[idx] = i
        } else {
            incidents.insert(i, at: 0)
        }
    }

    private func record(_ gap: MonitoringGap) {
        if let i = gaps.firstIndex(where: { $0.id == gap.id }) {
            gaps[i] = gap
        } else {
            gaps.insert(gap, at: 0)
            if gaps.count > Self.gapLimit { gaps.removeLast() }
        }
    }
}
