import Darwin
import Foundation

/// Opt-in versioning (ADR-0014). Copies file content into FileGuard's own data folder ONLY for folders the
/// user explicitly enabled, deduplicated by SHA-256, bounded by quota and retention.
///
/// Coverage, stated honestly: FSEvents reports a change AFTER it happened, so FileGuard captures the content a
/// file has *after* each change it sees. The content that existed right before an overwrite is available
/// only if FileGuard captured it earlier. Rapid successive saves may coalesce into one capture.
public actor VersionStore {
    private let database: FileGuardDatabase
    private let probe: any FileSystemProbe
    private let clock: @Sendable () -> Date
    public nonisolated let objectsDirectory: URL
    public private(set) var settings: VersioningSettings = .default

    private var pending: [String: (FileEvent, String)] = [:]   // absolute path → (latest event, folder root)
    private var order: [String] = []
    private var orderHead = 0
    private var bytesSincePolicy: Int64 = 0
    /// Distinct files waiting for capture. Beyond it, new paths are dropped (and reported), never buffered without limit.
    public static let maxPending = 10_000
    public private(set) var droppedForBackpressure = 0
    private var worker: Task<Void, Never>?
    private var capturesSincePolicy = 0
    public private(set) var lastOutcomes: [CaptureOutcome] = []

    public init(database: FileGuardDatabase, dataDirectory: URL, probe: any FileSystemProbe = LocalFileSystemProbe(),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.probe = probe
        self.clock = clock
        // Canonical (no symlink components), because copies are created with O_NOFOLLOW_ANY.
        self.objectsDirectory = URL(fileURLWithPath: canonicalPathAllowingMissing(dataDirectory.path), isDirectory: true)
            .appendingPathComponent("Versions/objects", isDirectory: true)
    }

    public func loadSettings() async {
        if let s = try? await database.versioningSettings() { settings = s }
        removeIncomingLeftovers()
    }

    /// Removes partial copies (`.incoming-*`) left by a crash between copying and storing.
    @discardableResult
    nonisolated func removeIncomingLeftovers() -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: objectsDirectory.path) else { return 0 }
        var n = 0
        for name in names where name.hasPrefix(".incoming-") {
            if unlink(objectsDirectory.appendingPathComponent(name).path) == 0 { n += 1 }
        }
        return n
    }

    static func isSHA256(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    public func updateSettings(_ s: VersioningSettings) async throws {
        settings = s
        try await database.saveVersioningSettings(s)
        _ = await enforcePolicy()
    }

    // MARK: - Capture

    /// Queues stored events of a monitored folder for capture (non-blocking for the monitor).
    public func enqueue(_ events: [FileEvent], folderRoot: String) {
        for e in events where e.origin == .live && settings.isEnabled(e.folderID)
            && [.created, .modified, .replaced, .movedIntoScope].contains(e.kind) && e.itemKind != .directory {
            let abs = folderRoot + "/" + e.path
            if pending[abs] == nil {
                guard pending.count < Self.maxPending else { droppedForBackpressure += 1; continue }
                order.append(abs)
            }
            pending[abs] = (e, folderRoot)
        }
        guard worker == nil, orderHead < order.count else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        while orderHead < order.count {
            let abs = order[orderHead]
            orderHead += 1
            if orderHead > 1024 && orderHead * 2 > order.count { order.removeFirst(orderHead); orderHead = 0 }
            guard let (event, root) = pending.removeValue(forKey: abs) else { continue }
            let outcome = await capture(event, folderRoot: root)
            lastOutcomes.append(outcome)
            if lastOutcomes.count > 200 { lastOutcomes.removeFirst(lastOutcomes.count - 200) }
            capturesSincePolicy += 1
            if case .stored(let v) = outcome { bytesSincePolicy += v.size }
            // Enforce every 50 captures, or sooner when 5 % of the quota was added, so the quota isn't overshot by much.
            if capturesSincePolicy >= 50 || bytesSincePolicy >= settings.quotaBytes / 20 {
                capturesSincePolicy = 0; bytesSincePolicy = 0
                _ = await enforcePolicy()
            }
        }
        order.removeAll(); orderHead = 0
        worker = nil
    }

    /// True when nothing is waiting (tests).
    public var isIdle: Bool { worker == nil && orderHead >= order.count }

    /// Copies the file's current content if allowed. Never modifies the source.
    public func capture(_ event: FileEvent, folderRoot: String) async -> CaptureOutcome {
        guard settings.isEnabled(event.folderID) else { return .skipped(reason: "versioning is off for this folder") }
        let rel = event.path
        if settings.isSensitive(rel) { return .skipped(reason: "matches a sensitive-file exclusion") }
        // The root is resolved (it is the user-authorised folder); nothing below it may be a symlink (O_NOFOLLOW_ANY).
        let abs = canonicalPath(folderRoot) + "/" + rel
        // The copy runs OFF this actor, so the monitor's enqueue() is never blocked by a large file.
        let copied = await Task.detached(priority: .utility) { [probe, objectsDirectory, maxBytes = settings.maxFileBytes] in
            Self.copyIfStable(abs, objects: objectsDirectory, probe: probe, maxBytes: maxBytes)
        }.value
        let tmp: String, sha: String, n: Int64, before: FileEntry
        switch copied {
        case .skipped(let reason): return .skipped(reason: reason)
        case .copied(let t, let s, let size, let b): (tmp, sha, n, before) = (t, s, size, b)
        }
        let fm = FileManager.default
        if let latest = try? await database.latestVersion(folderID: event.folderID, path: rel), latest.sha256 == sha {
            unlink(tmp)
            return .unchanged
        }
        let objectPath = objectURL(sha).path
        var deduplicated = false
        if fm.fileExists(atPath: objectPath) {
            unlink(tmp)
            deduplicated = true
        } else {
            try? fm.createDirectory(atPath: (objectPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
            guard rename(tmp, objectPath) == 0 else { unlink(tmp); return .skipped(reason: "couldn't store the copy") }
        }
        let recordID = (try? await database.recordID(forEvent: event.id)) ?? nil
        do {
            let v = try await database.insertVersion(folderID: event.folderID, recordID: recordID, path: rel, sha: sha, size: n,
                                                     modifiedAt: before.modifiedAt, capturedAt: clock(), eventID: event.id)
            return deduplicated ? .deduplicated(v) : .stored(v)
        } catch {
            if !deduplicated { unlink(objectPath) }
            return .skipped(reason: "couldn't record the version")
        }
    }

    enum CopyResult: Sendable { case skipped(String), copied(tmp: String, sha: String, size: Int64, before: FileEntry) }

    /// Stat, copy while hashing, and re-stat (the file must not change during the copy). Runs off the actor.
    nonisolated static func copyIfStable(_ abs: String, objects: URL, probe: any FileSystemProbe, maxBytes: Int64) -> CopyResult {
        guard case .entry(let before) = probe.stat(abs) else { return .skipped("no longer exists or can't be read") }
        guard before.kind == .file else { return .skipped("not a regular file") }
        if before.isDataless { return .skipped("cloud placeholder: not downloaded (FileGuard never triggers downloads)") }
        if before.size > maxBytes { return .skipped("larger than the \(maxBytes / 1_048_576) MB limit") }
        do {
            try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .skipped("version storage unavailable")
        }
        let tmp = objects.appendingPathComponent(".incoming-\(UUID().uuidString)").path
        let sha: String, n: Int64
        do { (sha, n) = try FileHashing.copyHashing(from: abs, to: tmp, sourceNoFollowAny: true) } catch {
            return .skipped("couldn't read the file")
        }
        guard case .entry(let after) = probe.stat(abs), after.identity == before.identity,
              after.size == before.size, after.modifiedNs == before.modifiedNs, n == before.size else {
            unlink(tmp)
            return .skipped("changed while being copied (the next change will be captured)")
        }
        return .copied(tmp: tmp, sha: sha, size: n, before: before)
    }

    /// Path of a stored object. A value that isn't a SHA-256 hex digest (e.g. a damaged database row) maps to a
    /// path that never exists, so it can't escape the Versions folder.
    public nonisolated func objectURL(_ sha: String) -> URL {
        guard Self.isSHA256(sha) else { return objectsDirectory.appendingPathComponent("invalid", isDirectory: true).appendingPathComponent("invalid") }
        return objectsDirectory.appendingPathComponent(String(sha.prefix(2)), isDirectory: true).appendingPathComponent(sha)
    }

    // MARK: - Policy, integrity, queries

    /// Applies retention then quota (oldest first) and removes unreferenced copies from disk.
    @discardableResult
    public func enforcePolicy() async -> Int {
        let cutoff = clock().addingTimeInterval(-Double(max(1, settings.retentionDays)) * 86_400)
        guard let (deleted, orphans) = try? await database.enforceVersionPolicy(retentionCutoff: cutoff, quotaBytes: settings.quotaBytes) else { return 0 }
        for sha in orphans { unlink(objectURL(sha).path) }
        return deleted
    }

    /// Re-hashes the stored copy and compares it with the recorded checksum.
    public func verify(_ v: FileVersion) -> Bool {
        (try? FileHashing.sha256(of: objectURL(v.sha256).path)) == v.sha256
    }

    public func versions(ofRecord id: Int64) async -> [FileVersion] {
        (try? await database.versions(ofRecord: id)) ?? []
    }

    public func usage() async -> (bytes: Int64, versions: Int) {
        ((try? await database.versionStorageBytes()) ?? 0, (try? await database.versionCount()) ?? 0)
    }

    public func deleteAll(folderID: MonitoredFolder.ID? = nil) async {
        let orphans = (try? await database.deleteVersions(folderID: folderID)) ?? []
        for sha in orphans { unlink(objectURL(sha).path) }
        if folderID == nil {
            // Everything is gone from the database: remove the whole object tree, including any stray files.
            try? FileManager.default.removeItem(at: objectsDirectory)
        } else {
            removeIncomingLeftovers()
        }
    }
}
