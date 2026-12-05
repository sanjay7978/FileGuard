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

/// What changed in a folder's snapshot since the last successful save.
public enum SnapshotChange: Sendable {
    /// Replace everything (first save, or after a failed save).
    case full([FileEntry])
    case delta(upserts: [FileEntry], deletes: [String])
}

/// A checkpoint to persist: resume point + snapshot changes, saved in ONE transaction (ADR-0007).
public struct CheckpointUpdate: Sendable {
    public let folderID: MonitoredFolder.ID
    public let rootPath: String
    public let volumeUUID: String?
    public let lastEventID: UInt64
    public let savedAt: Date
    public let pending: [EventNormalizer.PendingRemoval]
    public let snapshot: SnapshotChange

    public init(folderID: MonitoredFolder.ID, rootPath: String, volumeUUID: String?, lastEventID: UInt64, savedAt: Date,
                pending: [EventNormalizer.PendingRemoval], snapshot: SnapshotChange) {
        self.folderID = folderID
        self.rootPath = rootPath
        self.volumeUUID = volumeUUID
        self.lastEventID = lastEventID
        self.savedAt = savedAt
        self.pending = pending
        self.snapshot = snapshot
    }
}

/// Where checkpoints live (live: `FileGuardDatabase`).
public protocol CheckpointPersistence: Sendable {
    func loadCheckpoint(_ folderID: MonitoredFolder.ID) async -> FolderCheckpoint?
    /// Must not succeed while earlier events are still unsaved — the checkpoint may never be ahead of history.
    func saveCheckpoint(_ update: CheckpointUpdate) async throws
    func deleteCheckpoint(_ folderID: MonitoredFolder.ID) async
}

/// LEGACY (Phase 2 JSON file). Only read once to import folders into the database (Phase 3).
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
