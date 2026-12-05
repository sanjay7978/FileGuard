import CoreServices
import Foundation

/// Persisted resume point. Event IDs are only meaningful together with the FSEvents database UUID
/// of the volume they came from — if the UUID changes (volume reformatted / fseventsd db reset),
/// the stored ID must be discarded and a full rescan performed.
struct Checkpoint: Codable {
    let root: String
    let deviceUUID: String?
    let lastEventID: UInt64
    let snapshot: Snapshot
    let savedAt: Date
}

enum WatcherError: Error, CustomStringConvertible {
    case streamFailed
    var description: String { "FSEventStreamCreate/Start failed" }
}

/// Orchestrates: baseline scan -> FSEvents stream -> Normalizer. All mutable state lives on `queue`.
final class Watcher: @unchecked Sendable {
    let root: String
    let queue = DispatchQueue(label: "fileguard.poc.events", qos: .utility)
    private let latency: Double
    private let grace: Double
    private let emit: @Sendable (NormalizedEvent) -> Void
    var onRawBatch: (@Sendable ([RawEvent]) -> Void)?
    /// Experiment switch: skip normalization to measure whether drops come from our processing cost.
    var normalize = true

    // queue-confined
    private var normalizer: Normalizer?
    private var stream: EventStream?
    private var timer: DispatchSourceTimer?
    private var lastBatchAt = Date.distantPast
    private var lastEventID: UInt64 = 0
    private(set) var rawEventCount = 0

    init(root: String, latency: Double = 0.1, grace: Double = 1.0, emit: @escaping @Sendable (NormalizedEvent) -> Void) {
        self.root = root
        self.latency = latency
        self.grace = grace
        self.emit = emit
    }

    private var rootDevice: UInt64? {
        if case .entry(let e) = lstatEntry(root) { return e.key.dev }
        return nil
    }

    /// Start monitoring. With a valid checkpoint, FSEvents replays what happened while we were stopped.
    func start(checkpoint: Checkpoint? = nil) throws {
        let uuid = rootDevice.flatMap(fseventsUUID(forDevice:))
        var since: UInt64 = 0
        queue.sync {
            if normalizer == nil {
                if let cp = checkpoint, cp.root == root, cp.deviceUUID != nil, cp.deviceUUID == uuid {
                    since = cp.lastEventID
                    normalizer = Normalizer(root: root, snapshot: cp.snapshot, grace: grace, emit: emit)
                } else {
                    // Capture the ID *before* scanning: anything that changes during the scan is replayed
                    // afterwards, and reconciliation is idempotent, so the startup race is closed.
                    since = currentEventID()
                    if checkpoint != nil {
                        emit(NormalizedEvent(kind: .monitoringGap, confidence: .observed, path: ".", previousPath: nil,
                                             itemKind: nil, key: nil, evidenceIDs: [],
                                             notes: ["checkpoint unusable (different root or FSEvents database UUID); full baseline rescan"]))
                    }
                    normalizer = Normalizer(root: root, snapshot: .scan(root), grace: grace, emit: emit)
                }
            } else {
                since = lastEventID == 0 ? currentEventID() : lastEventID
            }
        }
        try startStream(since: since)
    }

    private func startStream(since: UInt64) throws {
        let s = EventStream(paths: [root], queue: queue, latency: latency) { [weak self] batch in
            self?.handle(batch)
        }
        guard s.start(since: since) else { throw WatcherError.streamFailed }
        stream = s
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.normalizer?.finalizePending() }
        t.resume()
        timer = t
    }

    private func handle(_ batch: [RawEvent]) {
        lastBatchAt = Date()
        rawEventCount += batch.count
        if let m = batch.map(\.id).max(), m > lastEventID { lastEventID = m }
        onRawBatch?(batch)
        if normalize { normalizer?.process(batch) }
    }

    /// Stop the stream only; keep the in-memory state (used to simulate a gap).
    func pauseStream() {
        stream?.stop(); stream = nil
        timer?.cancel(); timer = nil
    }

    /// Resume live events from "now" (events during the pause are NOT replayed).
    func resumeLive() throws {
        try startStream(since: UInt64(kFSEventStreamEventIdSinceNow))
    }

    /// Feed a hand-made batch (test hook for simulating dropped events).
    func inject(_ batch: [RawEvent]) {
        queue.sync { normalizer?.process(batch) }
    }

    /// Stop and return a checkpoint. Pending removals are finalized first.
    func stop() -> Checkpoint? {
        pauseStream()
        let uuid = rootDevice.flatMap(fseventsUUID(forDevice:))
        return queue.sync {
            normalizer?.finalizePending(force: true)
            defer { normalizer = nil }
            guard let n = normalizer else { return nil }
            return Checkpoint(root: root, deviceUUID: uuid, lastEventID: lastEventID, snapshot: n.snapshot, savedAt: Date())
        }
    }

    func isQuiet(for seconds: Double) -> Bool {
        queue.sync { Date().timeIntervalSince(lastBatchAt) >= seconds && (normalizer?.pendingCount ?? 0) == 0 }
    }

    func snapshotPaths() -> [String] {
        queue.sync { normalizer.map { Array($0.snapshot.entries.keys) } ?? [] }
    }

    func trackedCount() -> Int { queue.sync { normalizer?.snapshot.entries.count ?? 0 } }
}
