import FileGuardCore
import Foundation
import Observation

/// UI-facing state for the whole app. Lives on the main actor; all heavy work stays in services.
/// The model never writes history: services persist events before notifying (see FileMonitoringService).
@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment
    private(set) var status: MonitoringStatus = .starting
    /// Newest first, bounded.
    private(set) var recentEvents: [FileEvent] = []
    private(set) var totalEventCount = 0
    private(set) var folders: [FolderStatus] = []
    /// Newest first, bounded.
    private(set) var gaps: [MonitoringGap] = []
    var lastError: FileGuardError?
    let startupError: FileGuardError?

    static let recentLimit = 50
    static let gapLimit = 50
    private var subscriptions: [Task<Void, Never>] = []
    private var started = false

    /// Current search (historical filename search).
    var searchText = ""
    private(set) var searchResults: [FileSearchResult] = []
    private var searchTask: Task<Void, Never>?

    init(environment: AppEnvironment, startupError: FileGuardError? = nil) {
        self.environment = environment
        self.startupError = startupError ?? environment.startupIssue
    }

    var isDemo: Bool { environment.isDemo }
    var canTogglePause: Bool {
        switch status {
        case .monitoring, .paused, .degraded: true
        default: false
        }
    }
    var openGapCount: Int { gaps.filter { $0.endedAt == nil && $0.reason != .inaccessibleItems }.count }

    /// Idempotent. Subscribes to service streams, then starts monitoring.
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
        subscriptions.append(Task { [weak self] in for await f in folderStream { self?.folders = f } })
        await loadPersistedHistory()
        await m.start()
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

    func removeFolder(_ id: MonitoredFolder.ID) async {
        await environment.monitoring.removeFolder(id: id)
    }

    /// Shows what was recorded in earlier sessions (history now survives restarts).
    func loadPersistedHistory() async {
        do {
            recentEvents = try await environment.history.recentEvents(limit: Self.recentLimit, offset: 0)
            totalEventCount = try await environment.history.count()
            if let db = environment.database {
                gaps = Array(try await db.recentGaps(limit: Self.gapLimit))
            }
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    /// Debounced search by current or previous filename.
    func search(_ text: String) {
        searchText = text
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { searchResults = []; return }
        let history = environment.history
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let results = (try? await history.searchFiles(FileSearchQuery(text: trimmed, limit: 50))) ?? []
            guard !Task.isCancelled else { return }
            self?.searchResults = results
        }
    }

    func clearHistory() async {
        do {
            try await environment.history.removeAll()
            recentEvents = []
            totalEventCount = 0
            searchResults = []
            gaps = []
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

    private func record(_ batch: [FileEvent]) {
        guard !batch.isEmpty else { return }
        recentEvents.insert(contentsOf: batch.reversed(), at: 0)
        if recentEvents.count > Self.recentLimit { recentEvents.removeLast(recentEvents.count - Self.recentLimit) }
        totalEventCount += batch.count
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
