import Foundation

/// Resume point for one monitored folder (per-stream checkpoint, ADR-0007).
///
/// FSEvents event IDs are only meaningful together with the FSEvents database UUID of the volume
/// they came from. If the UUID differs (volume reformatted, database reset, different volume now at
/// this path), the ID is discarded and the folder is re-baselined with a recorded gap.
/// The snapshot and `lastEventID` are saved together, so the checkpoint can never be ahead of the data.
public struct FolderCheckpoint: Codable, Sendable {
    public static let currentVersion = 1
    public let version: Int
    public let folderID: MonitoredFolder.ID
    public let rootPath: String
    public let volumeUUID: String?
    public let lastEventID: UInt64
    public let savedAt: Date
    public let snapshot: SnapshotStore
    public let pending: [EventNormalizer.PendingRemoval]

    public init(folderID: MonitoredFolder.ID, rootPath: String, volumeUUID: String?, lastEventID: UInt64,
                savedAt: Date, snapshot: SnapshotStore, pending: [EventNormalizer.PendingRemoval]) {
        self.version = Self.currentVersion
        self.folderID = folderID
        self.rootPath = rootPath
        self.volumeUUID = volumeUUID
        self.lastEventID = lastEventID
        self.savedAt = savedAt
        self.snapshot = snapshot
        self.pending = pending
    }

    /// Whether this checkpoint can be used to resume `rootPath` on a volume whose FSEvents UUID is `uuid`.
    public func isUsable(rootPath: String, volumeUUID uuid: String?) -> Bool {
        version == Self.currentVersion && self.rootPath == rootPath && volumeUUID != nil
            && volumeUUID == uuid && lastEventID > 0
    }
}

/// Files under FileGuard's data directory (never inside a monitored folder). Interim format until
/// Phase 3 moves checkpoints into SQLite. Writes are atomic and owner-only (0600).
public struct CheckpointStore: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).checkpoint") }

    public func load(_ id: MonitoredFolder.ID) -> FolderCheckpoint? {
        guard let data = try? Data(contentsOf: url(id)) else { return nil }
        do {
            return try PropertyListDecoder().decode(FolderCheckpoint.self, from: data)
        } catch {
            Log.monitoring.error("Discarding unreadable checkpoint: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    public func save(_ cp: FolderCheckpoint) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let enc = PropertyListEncoder()
            enc.outputFormat = .binary
            try enc.encode(cp).write(to: url(cp.folderID), options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url(cp.folderID).path)
        } catch {
            throw FileGuardError.storageFailure(underlying: String(describing: error))
        }
    }

    public func delete(_ id: MonitoredFolder.ID) {
        try? FileManager.default.removeItem(at: url(id))
    }
}

/// The user's monitored-folder list and global pause flag (interim JSON file until Phase 3).
public struct MonitoredFolderStore: Sendable {
    public struct State: Codable, Sendable, Equatable {
        public var folders: [MonitoredFolder] = []
        public var paused = false
        public init(folders: [MonitoredFolder] = [], paused: Bool = false) {
            self.folders = folders
            self.paused = paused
        }
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> State {
        guard let data = try? Data(contentsOf: url) else { return State() }
        return (try? JSONDecoder().decode(State.self, from: data)) ?? State()
    }

    public func save(_ state: State) throws {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(state).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw FileGuardError.storageFailure(underlying: String(describing: error))
        }
    }
}
