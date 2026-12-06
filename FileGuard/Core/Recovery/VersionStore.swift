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
    private var worker: Task<Void, Never>?
    private var capturesSincePolicy = 0
    public private(set) var lastOutcomes: [CaptureOutcome] = []

    public init(database: FileGuardDatabase, dataDirectory: URL, probe: any FileSystemProbe = LocalFileSystemProbe(),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.probe = probe
        self.clock = clock
        self.objectsDirectory = dataDirectory.appendingPathComponent("Versions/objects", isDirectory: true)
    }

    public func loadSettings() async {
        if let s = try? await database.versioningSettings() { settings = s }
    }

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
            if pending[abs] == nil { order.append(abs) }
            pending[abs] = (e, folderRoot)
        }
        guard worker == nil, !order.isEmpty else { return }
        worker = Task { [weak self] in await self?.drain() }
    }

    private func drain() async {
        while !order.isEmpty {
            let abs = order.removeFirst()
            guard let (event, root) = pending.removeValue(forKey: abs) else { continue }
            let outcome = await capture(event, folderRoot: root)
            lastOutcomes.append(outcome)
            if lastOutcomes.count > 200 { lastOutcomes.removeFirst(lastOutcomes.count - 200) }
            capturesSincePolicy += 1
            if capturesSincePolicy >= 50 { capturesSincePolicy = 0; _ = await enforcePolicy() }
        }
        worker = nil
    }

    /// True when nothing is waiting (tests).
    public var isIdle: Bool { worker == nil && order.isEmpty }

    /// Copies the file's current content if allowed. Never modifies the source.
    public func capture(_ event: FileEvent, folderRoot: String) async -> CaptureOutcome {
        guard settings.isEnabled(event.folderID) else { return .skipped(reason: "versioning is off for this folder") }
        let rel = event.path
        if settings.isSensitive(rel) { return .skipped(reason: "matches a sensitive-file exclusion") }
        let abs = folderRoot + "/" + rel
        guard case .entry(let before) = probe.stat(abs) else { return .skipped(reason: "no longer exists or can't be read") }
        guard before.kind == .file else { return .skipped(reason: "not a regular file") }
        if before.isDataless { return .skipped(reason: "cloud placeholder: not downloaded (FileGuard never triggers downloads)") }
        if before.size > settings.maxFileBytes { return .skipped(reason: "larger than the \(settings.maxFileBytes / 1_048_576) MB limit") }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: objectsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .skipped(reason: "version storage unavailable")
        }
        let tmp = objectsDirectory.appendingPathComponent(".incoming-\(UUID().uuidString)").path
        let sha: String
        let n: Int64
        do { (sha, n) = try FileHashing.copyHashing(from: abs, to: tmp) } catch {
            return .skipped(reason: "couldn't read the file")
        }
        // The file must not have changed while it was copied; otherwise the copy may be torn.
        guard case .entry(let after) = probe.stat(abs), after.identity == before.identity,
              after.size == before.size, after.modifiedNs == before.modifiedNs, n == before.size else {
            unlink(tmp)
            return .skipped(reason: "changed while being copied (the next change will be captured)")
        }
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

    public nonisolated func objectURL(_ sha: String) -> URL {
        objectsDirectory.appendingPathComponent(String(sha.prefix(2)), isDirectory: true).appendingPathComponent(sha)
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
    }
}
