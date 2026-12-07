import Foundation

/// The live FileMonitoringEngine: manages the user's folders, one `FolderMonitor` per folder,
/// security-scoped access, and persistence (SQLite via `FileGuardDatabase`) of events, gaps, folders
/// and checkpoints. Also runs retention and database maintenance on a schedule.
public actor MonitoringEngine: FileMonitoringService {
    public struct Options: Sendable {
        public var monitor = FolderMonitor.Options()
        public var exclusions = ExclusionRules.default
        public var maxRecentGaps = 200
        /// How often retention + maintenance run (first run shortly after start).
        public var maintenanceInterval: Duration = .seconds(3_600)
        public var firstMaintenanceDelay: Duration = .seconds(30)
        public init() {}
    }

    static let pausedSettingKey = "monitoring.paused"
    static let exclusionsSettingKey = "monitoring.userExclusions"

    private let configuration: AppConfiguration
    private let database: FileGuardDatabase
    private let access: FolderAccessManager
    private let probe: any FileSystemProbe
    private let options: Options
    private let clock: @Sendable () -> Date
    private let retentionPolicy: @Sendable () -> RetentionPolicy
    private let incidents: IncidentService?
    private let versioning: VersionStore?

    private var folders: [MonitoredFolder] = []
    private var paused = false
    private var started = false
    private var storageFailing = false
    private var monitors: [MonitoredFolder.ID: FolderMonitor] = [:]
    private var accessed: [MonitoredFolder.ID: URL] = [:]
    private var statuses: [MonitoredFolder.ID: FolderStatus] = [:]
    private var gapsByID: [UUID: MonitoringGap] = [:]
    private var gapOrder: [UUID] = []
    private var status: MonitoringStatus = .starting
    private var addingPaths: Set<String> = []
    /// The user's own exclusions (Phase 9), applied on top of `options.exclusions` (built-in housekeeping items).
    public private(set) var userExclusions = ExclusionRules()
    private var effectiveExclusions: ExclusionRules { options.exclusions.merged(with: userExclusions) }
    private var storageRetryTask: Task<Void, Never>?
    private var maintenanceTask: Task<Void, Never>?
    public private(set) var lastRetentionReport: RetentionReport?

    private let statusBroadcast = Broadcast<MonitoringStatus>(replayLatest: true)
    private let eventBroadcast = Broadcast<[FileEvent]>(replayLatest: false)
    private let gapBroadcast = Broadcast<MonitoringGap>(replayLatest: false, bufferSize: 512)
    private let folderBroadcast = Broadcast<[FolderStatus]>(replayLatest: true)

    public init(configuration: AppConfiguration, database: FileGuardDatabase, access: FolderAccessManager,
                probe: any FileSystemProbe = LocalFileSystemProbe(), options: Options = Options(),
                clock: @escaping @Sendable () -> Date = Date.init,
                retentionPolicy: @escaping @Sendable () -> RetentionPolicy = {
                    RetentionPolicy(maxAgeDays: SettingsStore.defaultRetentionDays, maxDatabaseBytes: SettingsStore.defaultMaxDatabaseBytes)
                }, incidents: IncidentService? = nil, versioning: VersionStore? = nil) {
        self.incidents = incidents
        self.versioning = versioning
        self.configuration = configuration
        self.database = database
        self.access = access
        self.probe = probe
        self.options = options
        self.clock = clock
        self.retentionPolicy = retentionPolicy
        statusBroadcast.send(.starting)
        folderBroadcast.send([])
    }

    // MARK: - Streams & queries

    public nonisolated func statusUpdates() -> AsyncStream<MonitoringStatus> { statusBroadcast.stream() }
    public nonisolated func events() -> AsyncStream<[FileEvent]> { eventBroadcast.stream() }
    public nonisolated func gaps() -> AsyncStream<MonitoringGap> { gapBroadcast.stream() }
    public nonisolated func folderUpdates() -> AsyncStream<[FolderStatus]> { folderBroadcast.stream() }

    public func currentStatus() -> MonitoringStatus { status }
    public func folderStatuses() -> [FolderStatus] { folders.compactMap { statuses[$0.id] } }
    public func recentGaps() -> [MonitoringGap] { gapOrder.reversed().compactMap { gapsByID[$0] } }

    // MARK: - Lifecycle

    public func start() async {
        guard !started else { return }
        started = true
        await importLegacyFolderList()
        do {
            folders = try await database.folders()
            paused = try await database.setting(Self.pausedSettingKey) == "1"
            if let json = try await database.setting(Self.exclusionsSettingKey), let d = json.data(using: .utf8),
               let r = try? JSONDecoder().decode(ExclusionRules.self, from: d) {
                userExclusions = r
            }
            for g in try await database.recentGaps(limit: options.maxRecentGaps).reversed() { remember(g) }
        } catch {
            Log.database.error("Loading monitoring state failed: \(String(describing: error), privacy: .private)")
            storageFailing = true
        }
        for f in folders { statuses[f.id] = FolderStatus(folder: f, state: .starting) }
        publishFolders()
        await syncIncidentFolderNames()
        for f in folders { await launch(f) }
        recomputeStatus()
        scheduleMaintenance()
    }

    public func pause() async {
        guard !paused else { return }
        paused = true
        try? await database.setSetting(Self.pausedSettingKey, "1")
        for m in monitors.values { await m.pause() }
        recomputeStatus()
    }

    public func resume() async {
        guard paused else { return }
        paused = false
        try? await database.setSetting(Self.pausedSettingKey, "0")
        for m in monitors.values { await m.resume() }
        recomputeStatus()
    }

    public func stop() async {
        maintenanceTask?.cancel(); maintenanceTask = nil
        storageRetryTask?.cancel(); storageRetryTask = nil
        // Stop folders concurrently (each flushes FSEvents and saves its checkpoint).
        await withTaskGroup(of: Void.self) { g in
            for m in monitors.values { g.addTask { await m.stop() } }
        }
        monitors.removeAll()
        for (_, url) in accessed { access.stopAccessing(url) }
        accessed.removeAll()
        await database.flushPendingWrites()
        try? await database.maintenance()
        started = false
        setStatus(.stopped)
    }

    /// Replaces the user's exclusions and applies them: every folder is restarted with a fresh baseline so its file
    /// list matches the new rules. History already recorded is kept. Items now excluded are no longer recorded;
    /// items no longer excluded are picked up by the new baseline (their earlier changes are unknown).
    public func setUserExclusions(_ rules: ExclusionRules) async throws {
        let data = try JSONEncoder().encode(rules)
        try await database.setSetting(Self.exclusionsSettingKey, String(decoding: data, as: UTF8.self))
        userExclusions = rules
        guard started else { return }
        let running = folders
        for f in running {
            if let m = monitors.removeValue(forKey: f.id) { await m.stop() }
            if let url = accessed.removeValue(forKey: f.id) { access.stopAccessing(url) }
            await database.deleteCheckpoint(f.id)
        }
        for f in running where folders.contains(where: { $0.id == f.id }) { await launch(f) }
        recomputeStatus()
        Log.monitoring.notice("Exclusions changed (\(rules.namePatterns.count + rules.relativePaths.count, privacy: .public) rules); folders re-baselined")
    }

    // MARK: - Folder management

    @discardableResult
    public func addFolder(at url: URL) async throws -> MonitoredFolder {
        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        let path = canonicalPath(url)
        guard path != "/" else { throw FileGuardError.folderNotAllowed(displayName: name, reason: "the whole disk is too broad; choose a specific folder") }
        guard case .entry(let e) = probe.stat(path), e.kind == .directory else {
            throw FileGuardError.folderNotAllowed(displayName: name, reason: "it is not a readable folder")
        }
        let pathURL = URL(fileURLWithPath: path, isDirectory: true)
        if configuration.isInsideDataDirectory(pathURL) || configuration.folderContainsDataDirectory(pathURL) {
            throw FileGuardError.folderNotAllowed(displayName: name, reason: "it contains FileGuard's own data")
        }
        for p in folders.map(\.path) + Array(addingPaths) where p == path || path.hasPrefix(p + "/") || p.hasPrefix(path + "/") {
            throw FileGuardError.folderAlreadyMonitored(displayName: name)
        }
        // Reserved before the first await, so a double submission can't add the same folder twice (Phase 9 fix).
        addingPaths.insert(path)
        defer { addingPaths.remove(path) }
        let bookmark = try access.makeBookmark(for: url)
        let folder = MonitoredFolder(displayName: name, path: path, bookmark: bookmark, addedAt: clock(), origin: .live)
        do { try await database.upsertFolder(folder) } catch {
            throw FileGuardError.storageFailure(underlying: String(describing: error))
        }
        folders.append(folder)
        statuses[folder.id] = FolderStatus(folder: folder, state: .starting)
        publishFolders()
        await syncIncidentFolderNames()
        Log.monitoring.notice("Folder added (\(self.folders.count, privacy: .public) total)")
        if started { await launch(folder, alreadyAccessible: url) }
        recomputeStatus()
        return folder
    }

    /// Stops monitoring a folder. Its recorded history is kept (soft delete) and stays searchable.
    public func removeFolder(id: MonitoredFolder.ID) async {
        if let m = monitors.removeValue(forKey: id) { await m.stop() }
        try? await database.markFolderRemoved(id, at: clock())
        if let url = accessed.removeValue(forKey: id) { access.stopAccessing(url) }
        folders.removeAll { $0.id == id }
        statuses[id] = nil
        publishFolders()
        recomputeStatus()
    }

    public func relinkFolder(id: MonitoredFolder.ID, to url: URL) async throws {
        guard var folder = folders.first(where: { $0.id == id }) else { return }
        let path = canonicalPath(url)
        guard case .entry(let e) = probe.stat(path), e.kind == .directory else {
            throw FileGuardError.folderNotAllowed(displayName: url.lastPathComponent, reason: "it is not a readable folder")
        }
        for f in folders where f.id != id && (f.path == path || path.hasPrefix(f.path + "/") || f.path.hasPrefix(path + "/")) {
            throw FileGuardError.folderAlreadyMonitored(displayName: url.lastPathComponent)
        }
        if configuration.folderContainsDataDirectory(URL(fileURLWithPath: path)) {
            throw FileGuardError.folderNotAllowed(displayName: url.lastPathComponent, reason: "it contains FileGuard's own data")
        }
        folder.bookmark = try access.makeBookmark(for: url)
        folder.path = path
        if let m = monitors.removeValue(forKey: id) { await m.stop() }
        if let old = accessed.removeValue(forKey: id) { access.stopAccessing(old) }
        await replace(folder)
        statuses[id] = FolderStatus(folder: folder, state: .starting)
        publishFolders()
        if started { await launch(folder, alreadyAccessible: url) }
        recomputeStatus()
    }

    /// Runs retention and maintenance now (also scheduled hourly).
    @discardableResult
    public func runMaintenance() async -> RetentionReport? {
        do {
            // In bounded slices: between slices other work (event writes, checkpoints, UI queries) gets the database.
            var report = try await database.applyRetention(retentionPolicy(), now: clock(), maxChunks: 4)
            var slices = 1
            while !report.complete && slices < 5_000 {
                await Task.yield()
                let more = try await database.applyRetention(retentionPolicy(), now: clock(), maxChunks: 4)
                report.eventsDeleted += more.eventsDeleted
                report.eventsDeletedForSize += more.eventsDeletedForSize
                report.recordsDeleted += more.recordsDeleted
                report.gapsDeleted += more.gapsDeleted
                report.bytesAfter = more.bytesAfter
                report.complete = more.complete
                slices += 1
            }
            try await database.maintenance()
            lastRetentionReport = report
            if report.eventsDeleted + report.eventsDeletedForSize > 0 {
                Log.database.notice("Retention removed \(report.eventsDeleted + report.eventsDeletedForSize, privacy: .public) old event(s)")
            }
            return report
        } catch {
            Log.database.error("Maintenance failed: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    // MARK: - Internals

    private func scheduleMaintenance() {
        maintenanceTask?.cancel()
        let first = options.firstMaintenanceDelay, every = options.maintenanceInterval
        maintenanceTask = Task { [weak self] in
            try? await Task.sleep(for: first)
            while !Task.isCancelled {
                await self?.runMaintenance()
                try? await Task.sleep(for: every)
            }
        }
    }

    /// Phase 2 kept the folder list in folders.json and checkpoints in files. Import the folders once;
    /// old checkpoints are discarded (the folders get a fresh baseline). History was in memory then.
    private func importLegacyFolderList() async {
        let legacyURL = configuration.dataDirectory.appendingPathComponent("folders.json")
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return }
        let legacy = MonitoredFolderStore(url: legacyURL).load()
        do {
            if try await database.folders().isEmpty {
                for f in legacy.folders { try await database.upsertFolder(f) }
                try await database.setSetting(Self.pausedSettingKey, legacy.paused ? "1" : "0")
            }
            try FileManager.default.moveItem(at: legacyURL, to: legacyURL.appendingPathExtension("imported"))
            try? FileManager.default.removeItem(at: configuration.dataDirectory.appendingPathComponent("Checkpoints"))
            Log.database.notice("Imported \(legacy.folders.count, privacy: .public) folder(s) from the Phase 2 file")
        } catch {
            Log.database.error("Legacy folder import failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func launch(_ folder: MonitoredFolder, alreadyAccessible: URL? = nil) async {
        var root = folder.path
        if let url = alreadyAccessible {
            if access.startAccessing(url) { accessed[folder.id] = url }
        } else if let bookmark = folder.bookmark {
            do {
                let resolved = try access.resolve(bookmark, displayName: folder.displayName)
                if access.startAccessing(resolved.url) { accessed[folder.id] = resolved.url }
                root = canonicalPath(resolved.url)
                if resolved.isStale || root != folder.path {
                    // The folder moved or the bookmark needs refreshing: keep following it by identity.
                    var updated = folder
                    updated.path = root
                    if let fresh = try? access.makeBookmark(for: resolved.url) { updated.bookmark = fresh }
                    await replace(updated)
                }
            } catch {
                let gap = MonitoringGap(folderID: folder.id, reason: .folderUnavailable, detectedAt: clock(),
                                        startedAt: clock(), detail: "Access to this folder could not be restored. Select it again to continue monitoring.")
                await receiveGaps([gap])
                updateState(folder.id, .unavailable(reason: "access needs to be granted again"), tracked: 0)
                return
            }
        }
        // The folder may have been removed while this launch was suspended: never resurrect it.
        guard let current = folders.first(where: { $0.id == folder.id }) else {
            if let url = accessed.removeValue(forKey: folder.id) { access.stopAccessing(url) }
            return
        }
        let monitor = FolderMonitor(folder: current, root: root, probe: probe, exclusions: effectiveExclusions,
                                    checkpoints: database, options: options.monitor, clock: clock) { [weak self] out in
            await self?.receive(out, from: folder.id)
        }
        monitors[folder.id] = monitor
        await monitor.start()
        if paused { await monitor.pause() }
    }

    private func receive(_ out: FolderMonitor.Output, from id: MonitoredFolder.ID) async {
        switch out {
        case .events(let incoming):
            // Replays after a crash (already stored) are dropped here, so they don't reach the UI, incident rules or
            // versioning a second time (Phase 9: they used to open a duplicate incident after relaunch).
            var events = incoming
            do {
                events = try await database.storeNew(incoming)   // persist first…
                if storageFailing { storageFailing = false; recomputeStatus() }
            } catch {
                // Buffered inside the database for retry; checkpoints are held back until it succeeds.
                if !storageFailing { storageFailing = true; recomputeStatus() }
                startStorageRetry()
            }
            guard !events.isEmpty else { return }
            statuses[id]?.lastEventAt = clock()
            eventBroadcast.send(events)                 // …then notify
            await incidents?.process(events)            // rule evaluation on stored events
            if let root = monitors[id]?.root {          // opt-in versioning (only enabled folders; queued, non-blocking)
                await versioning?.enqueue(events, folderRoot: root)
            }
        case .gaps(let gaps):
            await receiveGaps(gaps)
        case .state(let s, let tracked):
            updateState(id, s, tracked: tracked)
        }
    }

    /// While writes are failing (e.g. disk full), retry every 5 s even if no new events arrive, so buffered events
    /// are saved as soon as space is available and the status clears (Phase 9 fix).
    private func startStorageRetry() {
        guard storageRetryTask == nil else { return }
        storageRetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                if await self.retryStorage() { return }
            }
        }
    }

    private func retryStorage() async -> Bool {
        let ok = await database.flushPendingWrites()
        if ok {
            storageRetryTask = nil
            if storageFailing { storageFailing = false; recomputeStatus() }
        }
        return ok
    }

    private func receiveGaps(_ gaps: [MonitoringGap]) async {
        for g in gaps {
            remember(g)
            try? await database.upsertGap(g)
            gapBroadcast.send(g)
            await incidents?.process(gap: g)
            Log.monitoring.notice("Monitoring gap: \(g.reason.rawValue, privacy: .public)")
        }
    }

    private func remember(_ g: MonitoringGap) {
        if gapsByID[g.id] == nil { gapOrder.append(g.id) }
        gapsByID[g.id] = g
        while gapOrder.count > options.maxRecentGaps { gapsByID[gapOrder.removeFirst()] = nil }
    }

    private func updateState(_ id: MonitoredFolder.ID, _ s: FolderState, tracked: Int) {
        guard var st = statuses[id] else { return }
        st.state = s
        st.trackedItemCount = tracked
        statuses[id] = st
        publishFolders()
        recomputeStatus()
    }

    private func replace(_ folder: MonitoredFolder) async {
        if let i = folders.firstIndex(where: { $0.id == folder.id }) { folders[i] = folder }
        statuses[folder.id]?.folder = folder
        try? await database.upsertFolder(folder)
    }

    private func publishFolders() { folderBroadcast.send(folderStatuses()) }

    private func syncIncidentFolderNames() async {
        await incidents?.setFolderNames(Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.displayName) }))
    }

    private func recomputeStatus() {
        guard started else { return }
        let all = folderStatuses()
        if all.isEmpty { setStatus(.notConfigured); return }
        if paused { setStatus(.paused); return }
        if storageFailing { setStatus(.degraded(reason: "history can't be saved right now (changes are being kept in memory)")); return }
        let unavailable = all.filter { if case .unavailable = $0.state { return true }; return false }
        if !unavailable.isEmpty {
            setStatus(.degraded(reason: "\(unavailable.count) folder\(unavailable.count == 1 ? " is" : "s are") unavailable"))
            return
        }
        if all.contains(where: { $0.state == .scanning || $0.state == .starting }) { setStatus(.starting); return }
        setStatus(.monitoring(folderCount: all.count))
    }

    private func setStatus(_ s: MonitoringStatus) {
        guard s != status else { return }
        status = s
        statusBroadcast.send(s)
    }

    /// Test/diagnostic access to a folder's monitor.
    public func monitor(for id: MonitoredFolder.ID) -> FolderMonitor? { monitors[id] }
}
