import Foundation

/// Monitors ONE folder: baseline snapshot → FSEvents stream → normalization → output.
///
/// Concurrency: an actor. FSEvents batches arrive through the source's bounded AsyncStream and are
/// processed strictly in order by a single consumer task. A ticker task finalizes pending removals and
/// saves checkpoints. All state mutation happens on the actor; outputs are sent after mutation completes.
public actor FolderMonitor {
    public struct Options: Sendable {
        public var latency: TimeInterval = 0.2
        public var queueCapacity = 1024
        public var removalGrace: TimeInterval = 1.0
        public var tickInterval: Duration = .milliseconds(250)
        public var checkpointInterval: TimeInterval = 15
        /// How often the folder root itself is checked. FSEvents sends NOTHING when the folder's own volume is
        /// force-detached (verified with a disk image on macOS 27), so without this the folder would look monitored.
        public var rootCheckInterval: TimeInterval = 5
        public var retryInterval: Duration = .seconds(15)
        public init() {}
    }

    public enum Output: Sendable {
        case events([FileEvent])
        case gaps([MonitoringGap])
        case state(FolderState, trackedItems: Int)
    }

    public nonisolated let folder: MonitoredFolder
    public nonisolated let root: String
    private let probe: any FileSystemProbe
    private let exclusions: ExclusionRules
    private let checkpoints: any CheckpointPersistence
    private let options: Options
    private let sink: @Sendable (Output) async -> Void
    private let clock: @Sendable () -> Date

    private var normalizer: EventNormalizer?
    private var source: FSEventStreamSource?
    private var consumer: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var lastEventID: UInt64 = 0
    private var volumeUUID: String?
    private var verifyAfterHistory = false
    private var dirty = false
    /// Event batches handed to the sink but not yet persisted. While > 0 the snapshot and `lastEventID` are ahead of
    /// stored history, so no checkpoint is saved (a crash then replays events instead of losing them). Phase 9 fix.
    private var emitsInFlight = 0
    /// Set by stop(). start() re-checks it after its awaits, so a stop that arrives mid-start isn't undone by a
    /// stream created afterwards (Phase 9 fix: that leaked a running FSEvents stream for a removed folder).
    private var stopRequested = false
    /// Raw events handled since free memory was last returned to the system (see MemoryRelief).
    private var rawEventsSinceRelief = 0
    private var rootIdentity: FileIdentity?
    private var lastRootCheck = Date.distantPast
    /// True until a full snapshot has been saved successfully (then only deltas are written).
    private var needsFullSave = true
    private var lastSave = Date.distantPast
    private var pauseGap: MonitoringGap?
    private var unavailableGap: MonitoringGap?
    public private(set) var state: FolderState = .starting
    /// Raw FSEvents received (diagnostics/tests).
    public private(set) var rawEventCount = 0

    public init(folder: MonitoredFolder, root: String, probe: any FileSystemProbe = LocalFileSystemProbe(),
                exclusions: ExclusionRules = .default, checkpoints: any CheckpointPersistence, options: Options = Options(),
                clock: @escaping @Sendable () -> Date = Date.init, sink: @escaping @Sendable (Output) async -> Void) {
        self.folder = folder
        self.root = canonicalPath(root)   // must match FSEvents' real paths
        self.probe = probe
        self.exclusions = exclusions
        self.checkpoints = checkpoints
        self.options = options
        self.clock = clock
        self.sink = sink
    }

    public var trackedItemCount: Int { normalizer?.snapshot.count ?? 0 }
    public var pendingRemovalCount: Int { normalizer?.pendingCount ?? 0 }

    // MARK: - Lifecycle

    /// Starts monitoring. Startup race: when there is no usable checkpoint, the current event ID is captured
    /// BEFORE the baseline scan and the stream starts from it, so changes made during the scan are replayed
    /// afterwards; normalization is idempotent, so replaying already-scanned state is harmless.
    public func start() async {
        guard source == nil else { return }
        stopRequested = false
        retry?.cancel(); retry = nil
        await setState(.scanning)
        guard case .entry(let rootEntry) = probe.stat(root), rootEntry.kind == .directory else {
            await becomeUnavailable("the folder is missing or cannot be read")
            return
        }
        let now = clock()
        rootIdentity = rootEntry.identity
        lastRootCheck = now
        volumeUUID = fseventsDatabaseUUID(forDevice: rootEntry.identity.device)
        var gaps: [MonitoringGap] = []
        let since: UInt64
        let stored = await checkpoints.loadCheckpoint(folder.id)
        if let cp = stored, cp.isUsable(rootPath: root, volumeUUID: volumeUUID) {
            normalizer = makeNormalizer(snapshot: cp.snapshot, pending: cp.pending)
            since = cp.lastEventID
            verifyAfterHistory = true
            needsFullSave = false
            Log.monitoring.info("Resuming from checkpoint (\(cp.snapshot.count, privacy: .public) items)")
        } else {
            let hadCheckpoint = normalizer != nil || stored != nil
            needsFullSave = true
            since = currentFSEventID()
            let scan = SnapshotScanner(probe: probe, exclusions: exclusions).scan(root, root: root)
            if var n = normalizer {
                normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
                // Coming back from "unavailable" without a usable checkpoint: reconcile what we knew.
                let r = n.rescan(now: now)
                normalizer = n
                gaps.append(MonitoringGap(folderID: folder.id, reason: .checkpointInvalid, detectedAt: now,
                                          detail: "History could not be resumed for this folder; it was rescanned. \(r.events.count) difference(s) found are shown as inferred.",
                                          reconciledChanges: r.events.count))
                await emit(r.events)
            } else {
                normalizer = makeNormalizer(snapshot: SnapshotStore(scan.entries), pending: [])
                if hadCheckpoint {
                    gaps.append(MonitoringGap(folderID: folder.id, reason: .checkpointInvalid, detectedAt: now,
                                              detail: "The saved history position belongs to a different volume database. A new baseline was taken; changes since FileGuard last ran are not known."))
                }
            }
            if !scan.inaccessible.isEmpty {
                gaps.append(MonitoringGap(folderID: folder.id, reason: .inaccessibleItems, detectedAt: now,
                                          detail: "\(scan.inaccessible.count) item(s) could not be read during the baseline scan."))
            }
            verifyAfterHistory = false
        }
        guard !stopRequested else { return }
        lastEventID = since
        do {
            try startSource(since: since)
        } catch {
            await becomeUnavailable("macOS could not start monitoring")
            return
        }
        if var g = unavailableGap {
            g.endedAt = now
            gaps.append(g)
            unavailableGap = nil
        }
        await sinkGaps(gaps)
        await setState(.monitoring)
        await saveCheckpoint()
        MemoryRelief.releaseIfDue()   // the baseline scan's temporary arrays are freed by now
        startTicker()
    }

    /// Stops recording. The stream is shut down safely (queued events are processed first).
    public func pause() async {
        guard state == .monitoring else { return }
        await stopSource()
        if var n = normalizer {
            normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
            let removed = n.finalizePending(now: clock(), force: true)
            normalizer = n
            await emit(removed)
        }
        let now = clock()
        pauseGap = MonitoringGap(folderID: folder.id, reason: .paused, detectedAt: now, startedAt: now,
                                 detail: "Monitoring was paused by the user. Changes made while paused are not recorded.")
        await sinkGaps([pauseGap!])
        await saveCheckpoint()
        await setState(.paused)
    }

    /// Resumes recording. The folder is re-baselined WITHOUT reporting individual changes made while
    /// paused (that is what pausing means); only their count is recorded on the pause gap (ADR-0008).
    public func resume() async {
        guard state == .paused, var n = normalizer else { return }
        normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
        let since = currentFSEventID()   // captured before the rescan (startup race)
        let now = clock()
        let (differences, inaccessible) = n.rebaseline(now: now)
        normalizer = n
        lastEventID = since
        if var g = pauseGap {
            g.endedAt = now
            g.reconciledChanges = differences
            g.detail = differences == 0
                ? "Monitoring was paused by the user. No differences were found when it resumed."
                : "Monitoring was paused by the user. \(differences) item(s) differed when it resumed; those changes were not recorded individually."
            pauseGap = nil
            await sinkGaps([g])
        }
        if !inaccessible.isEmpty {
            await sinkGaps([MonitoringGap(folderID: folder.id, reason: .inaccessibleItems, detectedAt: now,
                                          detail: "\(inaccessible.count) item(s) could not be read.")])
        }
        do { try startSource(since: since) } catch {
            await becomeUnavailable("macOS could not restart monitoring")
            return
        }
        dirty = true
        await saveCheckpoint()
        await setState(.monitoring)
        startTicker()
    }

    /// Safe shutdown: drain queued events, keep pending removals in the checkpoint, save.
    public func stop() async {
        stopRequested = true
        retry?.cancel(); retry = nil
        await stopSource()
        ticker?.cancel(); ticker = nil
        // Let a batch that is still being persisted finish (bounded), so the final checkpoint isn't skipped.
        for _ in 0..<500 where emitsInFlight > 0 { try? await Task.sleep(for: .milliseconds(10)) }
        if emitsInFlight > 0 {
            // Events are still being stored: no checkpoint (it would be ahead of history). They are replayed next launch.
            Log.monitoring.notice("Stop: \(self.emitsInFlight, privacy: .public) batch(es) still being stored; final checkpoint skipped")
        }
        await saveCheckpoint()
    }

    // MARK: - Ingestion

    private func startSource(since: UInt64) throws {
        let s = FSEventStreamSource(path: root, sinceWhen: since, latency: options.latency, capacity: options.queueCapacity)
        try s.start()
        source = s
        consumer = Task { [weak self] in
            for await batch in s.batches {
                await self?.handle(batch, from: s)
            }
        }
    }

    /// - Parameter fromConsumer: true when called from inside the consumer task itself (e.g. while handling
    ///   a RootChanged batch). It must then NOT await the consumer — that would be the task awaiting itself.
    private func stopSource(fromConsumer: Bool = false) async {
        guard let s = source else { return }
        s.stop()                     // flushes; ends the stream after queued batches
        ticker?.cancel(); ticker = nil
        if !fromConsumer {
            await consumer?.value    // drain what is buffered (batches still match `source` while draining)
        }
        if source === s { source = nil; consumer = nil }
    }

    private func handle(_ batch: [RawFSEvent], from s: FSEventStreamSource) async {
        guard var n = normalizer, s === source else { return }   // ignore leftovers from a stopped stream
        normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
        let now = clock()
        rawEventCount += batch.count
        if let maxID = batch.lazy.map(\.id).filter({ $0 != 0 }).max(), maxID > lastEventID { lastEventID = maxID }

        var r = n.process(batch, now: now)
        var events = r.events
        var gaps = r.gaps

        if s.takeOverflow() {
            let rr = n.rescan(now: now)
            events += rr.events
            gaps.append(MonitoringGap(folderID: folder.id, reason: .queueOverflow, detectedAt: now,
                                      detail: "Changes arrived faster than FileGuard could process them (\(s.droppedBatchCount) batch(es) dropped in total). The folder was rescanned; changes found are shown as inferred.",
                                      reconciledChanges: rr.events.count))
            gaps += rr.gaps
        }
        if r.historyDone && verifyAfterHistory {
            // History replay finished: verify by rescanning, in case stored history was incomplete.
            verifyAfterHistory = false
            let v = n.rescan(now: now)
            events += v.events
            if !v.events.isEmpty {
                gaps.append(MonitoringGap(folderID: folder.id, reason: .historyIncomplete, detectedAt: now,
                                          detail: "\(v.events.count) change(s) made while FileGuard was not running were missing from macOS's stored history and were found by a rescan. Their timing is unknown.",
                                          reconciledChanges: v.events.count))
            }
            gaps += v.gaps
        }
        normalizer = n
        dirty = true
        r.events = []
        rawEventsSinceRelief += batch.count
        await emit(events)
        await sinkGaps(gaps)
        if r.rootChanged { await checkRoot() }
    }

    /// The folder itself (or a parent) moved, was deleted or its volume was unmounted.
    private func checkRoot() async {
        if case .entry(let e) = probe.stat(root), e.kind == .directory {
            guard var n = normalizer else { return }
            normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
            let r = n.rescan(now: clock())
            normalizer = n
            await emit(r.events)
            return
        }
        await stopSource(fromConsumer: true)
        await saveCheckpoint()
        await becomeUnavailable("the folder was moved, deleted or its disk was disconnected")
    }

    private func becomeUnavailable(_ reason: String) async {
        let now = clock()
        if unavailableGap == nil {
            unavailableGap = MonitoringGap(folderID: folder.id, reason: .folderUnavailable, detectedAt: now, startedAt: now,
                                           detail: "FileGuard cannot observe this folder: \(reason). Nothing is assumed deleted; monitoring resumes automatically if it returns.")
            await sinkGaps([unavailableGap!])
        }
        await setState(.unavailable(reason: reason))
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard retry == nil else { return }
        let interval = options.retryInterval
        retry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                if await self.rootIsAvailable() {
                    await self.clearRetryAndStart()
                    return
                }
            }
        }
    }

    private func rootIsAvailable() -> Bool {
        if case .entry(let e) = probe.stat(root), e.kind == .directory { return true }
        return false
    }

    private func clearRetryAndStart() async {
        retry = nil
        await start()
    }

    // MARK: - Ticker, checkpoints, output

    private func startTicker() {
        ticker?.cancel()
        let interval = options.tickInterval
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.tick()
            }
        }
    }

    private func tick() async {
        guard var n = normalizer, state == .monitoring else { return }
        normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
        let now = clock()
        let removed = n.finalizePending(now: now)
        normalizer = n
        if !removed.isEmpty { dirty = true }
        await emit(removed)
        if now.timeIntervalSince(lastRootCheck) >= options.rootCheckInterval {
            lastRootCheck = now
            let ok: Bool
            if case .entry(let e) = probe.stat(root), e.kind == .directory, e.identity == rootIdentity { ok = true } else { ok = false }
            if !ok {
                Log.monitoring.notice("Folder root missing or replaced; checking it")
                await checkRoot()
                if case .entry(let e) = probe.stat(root), e.kind == .directory { rootIdentity = e.identity }
                return
            }
        }
        if dirty && now.timeIntervalSince(lastSave) >= options.checkpointInterval { await saveCheckpoint() }
        if rawEventsSinceRelief >= 2_000 && removed.isEmpty {   // after a burst has been handled
            rawEventsSinceRelief = 0
            MemoryRelief.releaseIfDue()
        }
    }

    /// Saves the resume point and snapshot changes in one transaction. Incremental after the first full save.
    /// On failure the checkpoint simply stays older (events are replayed rather than lost) and the next
    /// save is a full one, so no snapshot change can be skipped.
    private func saveCheckpoint() async {
        guard emitsInFlight == 0, var n = normalizer, lastEventID > 0 else { return }
        normalizer = nil   // sole owner while mutating: avoids copying the whole snapshot (copy-on-write)
        let change: SnapshotChange
        if needsFullSave {
            change = .full(n.snapshot.allEntries)
            n.clearSnapshotChanges()
        } else {
            let c = n.drainSnapshotChanges()
            change = .delta(upserts: c.upserts, deletes: c.deletes)
        }
        normalizer = n
        let update = CheckpointUpdate(folderID: folder.id, rootPath: root, volumeUUID: volumeUUID, lastEventID: lastEventID,
                                      savedAt: clock(), pending: n.pendingRemovals, snapshot: change)
        do {
            try await checkpoints.saveCheckpoint(update)
            if case .full = change { MemoryRelief.releaseIfDue() }
            needsFullSave = false
            dirty = false
            lastSave = clock()
        } catch {
            needsFullSave = true
            Log.monitoring.error("Checkpoint save failed: \(String(describing: error), privacy: .private)")
        }
    }

    private func makeNormalizer(snapshot: SnapshotStore, pending: [EventNormalizer.PendingRemoval]) -> EventNormalizer {
        EventNormalizer(folderID: folder.id, root: root, snapshot: snapshot, probe: probe, exclusions: exclusions,
                        grace: options.removalGrace, pending: pending)
    }

    private func emit(_ events: [FileEvent]) async {
        guard !events.isEmpty else { return }
        emitsInFlight += 1
        defer { emitsInFlight -= 1 }
        await sink(.events(events))
        await sink(.state(state, trackedItems: trackedItemCount))
    }

    private func sinkGaps(_ gaps: [MonitoringGap]) async {
        guard !gaps.isEmpty else { return }
        await sink(.gaps(gaps))
    }

    private func setState(_ s: FolderState) async {
        state = s
        await sink(.state(s, trackedItems: trackedItemCount))
    }

    /// Test hook: wait until no batch has arrived for `quiet` and nothing is pending (bounded by `timeout`).
    public func pendingAndQueueIdle() -> Bool { (normalizer?.pendingCount ?? 0) == 0 }
}
