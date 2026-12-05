import Foundation

/// The live FileMonitoringEngine: manages the user's folders, one `FolderMonitor` per folder,
/// security-scoped access, persistence of events (HistoryStore) and gaps, and aggregate status.
public actor MonitoringEngine: FileMonitoringService {
    public struct Options: Sendable {
        public var monitor = FolderMonitor.Options()
        public var exclusions = ExclusionRules.default
        public var maxRecentGaps = 200
        public init() {}
    }

    private let configuration: AppConfiguration
    private let history: any HistoryStore
    private let folderStore: MonitoredFolderStore
    private let checkpoints: CheckpointStore
    private let access: FolderAccessManager
    private let probe: any FileSystemProbe
    private let options: Options
    private let clock: @Sendable () -> Date

    private var folders: [MonitoredFolder] = []
    private var paused = false
    private var started = false
    private var monitors: [MonitoredFolder.ID: FolderMonitor] = [:]
    private var accessed: [MonitoredFolder.ID: URL] = [:]
    private var statuses: [MonitoredFolder.ID: FolderStatus] = [:]
    private var gapsByID: [UUID: MonitoringGap] = [:]
    private var gapOrder: [UUID] = []
    private var status: MonitoringStatus = .starting

    private let statusBroadcast = Broadcast<MonitoringStatus>(replayLatest: true)
    private let eventBroadcast = Broadcast<[FileEvent]>(replayLatest: false)
    private let gapBroadcast = Broadcast<MonitoringGap>(replayLatest: false, bufferSize: 512)
    private let folderBroadcast = Broadcast<[FolderStatus]>(replayLatest: true)

    public init(configuration: AppConfiguration, history: any HistoryStore, access: FolderAccessManager,
                probe: any FileSystemProbe = LocalFileSystemProbe(), options: Options = Options(),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.history = history
        self.folderStore = MonitoredFolderStore(url: configuration.dataDirectory.appendingPathComponent("folders.json"))
        self.checkpoints = CheckpointStore(directory: configuration.dataDirectory.appendingPathComponent("Checkpoints", isDirectory: true))
        self.access = access
        self.probe = probe
        self.options = options
        self.clock = clock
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
        let saved = folderStore.load()
        folders = saved.folders
        paused = saved.paused
        for f in folders {
            statuses[f.id] = FolderStatus(folder: f, state: .starting)
        }
        publishFolders()
        for f in folders { await launch(f) }
        recomputeStatus()
    }

    public func pause() async {
        guard !paused else { return }
        paused = true
        persistFolders()
        for m in monitors.values { await m.pause() }
        recomputeStatus()
    }

    public func resume() async {
        guard paused else { return }
        paused = false
        persistFolders()
        for m in monitors.values { await m.resume() }
        recomputeStatus()
    }

    public func stop() async {
        for m in monitors.values { await m.stop() }
        monitors.removeAll()
        for (_, url) in accessed { access.stopAccessing(url) }
        accessed.removeAll()
        started = false
        setStatus(.stopped)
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
        for f in folders where f.path == path || path.hasPrefix(f.path + "/") || f.path.hasPrefix(path + "/") {
            throw FileGuardError.folderAlreadyMonitored(displayName: name)
        }
        let bookmark = try access.makeBookmark(for: url)
        let folder = MonitoredFolder(displayName: name, path: path, bookmark: bookmark, addedAt: clock(), origin: .live)
        folders.append(folder)
        persistFolders()
        statuses[folder.id] = FolderStatus(folder: folder, state: .starting)
        publishFolders()
        Log.monitoring.notice("Folder added (\(self.folders.count, privacy: .public) total)")
        if started { await launch(folder, alreadyAccessible: url) }
        recomputeStatus()
        return folder
    }

    public func removeFolder(id: MonitoredFolder.ID) async {
        if let m = monitors.removeValue(forKey: id) { await m.stop() }
        checkpoints.delete(id)
        if let url = accessed.removeValue(forKey: id) { access.stopAccessing(url) }
        folders.removeAll { $0.id == id }
        statuses[id] = nil
        persistFolders()
        publishFolders()
        recomputeStatus()
    }

    // MARK: - Internals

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
                    replace(updated)
                }
            } catch {
                let gap = MonitoringGap(folderID: folder.id, reason: .folderUnavailable, detectedAt: clock(),
                                        startedAt: clock(), detail: "Access to this folder could not be restored. Select it again to continue monitoring.")
                receiveGaps([gap])
                updateState(folder.id, .unavailable(reason: "access needs to be granted again"), tracked: 0)
                return
            }
        }
        let current = folders.first { $0.id == folder.id } ?? folder
        let monitor = FolderMonitor(folder: current, root: root, probe: probe, exclusions: options.exclusions,
                                    checkpoints: checkpoints, options: options.monitor, clock: clock) { [weak self] out in
            await self?.receive(out, from: folder.id)
        }
        monitors[folder.id] = monitor
        await monitor.start()
        if paused { await monitor.pause() }
    }

    private func receive(_ out: FolderMonitor.Output, from id: MonitoredFolder.ID) async {
        switch out {
        case .events(let events):
            do {
                try await history.append(events)
            } catch {
                Log.database.error("History append failed: \(String(describing: error), privacy: .public)")
                setStatus(.degraded(reason: "history could not be saved"))
            }
            statuses[id]?.lastEventAt = clock()
            eventBroadcast.send(events)
        case .gaps(let gaps):
            receiveGaps(gaps)
        case .state(let s, let tracked):
            updateState(id, s, tracked: tracked)
        }
    }

    private func receiveGaps(_ gaps: [MonitoringGap]) {
        for g in gaps {
            if gapsByID[g.id] == nil { gapOrder.append(g.id) }
            gapsByID[g.id] = g
            gapBroadcast.send(g)
            Log.monitoring.notice("Monitoring gap: \(g.reason.rawValue, privacy: .public)")
        }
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

    private func replace(_ folder: MonitoredFolder) {
        if let i = folders.firstIndex(where: { $0.id == folder.id }) { folders[i] = folder }
        statuses[folder.id]?.folder = folder
        persistFolders()
    }

    private func persistFolders() {
        do { try folderStore.save(.init(folders: folders, paused: paused)) } catch {
            Log.settings.error("Saving folder list failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func publishFolders() { folderBroadcast.send(folderStatuses()) }

    private func recomputeStatus() {
        guard started else { return }
        let all = folderStatuses()
        if all.isEmpty { setStatus(.notConfigured); return }
        if paused { setStatus(.paused); return }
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
