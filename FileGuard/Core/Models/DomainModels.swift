import Foundation

// Core domain vocabulary shared by every module. Value types only; all Sendable.

/// Where a piece of data came from. Demo data must never be shown as real activity.
public enum DataOrigin: String, Codable, Sendable, Hashable {
    case live
    case demo
}

/// Identity of a filesystem item while it exists: (device, inode). See ADR-0002.
public struct FileIdentity: Hashable, Codable, Sendable, CustomStringConvertible {
    public let device: UInt64
    public let inode: UInt64

    public init(device: UInt64, inode: UInt64) {
        self.device = device
        self.inode = inode
    }

    public var description: String { "\(device):\(inode)" }
}

public enum ItemKind: String, Codable, Sendable, Hashable {
    case file, directory, symlink, other
}

/// What FileGuard concluded happened. Mirrors the PoC vocabulary (docs/TECHNICAL_FEASIBILITY.md).
public enum FileEventKind: String, Codable, Sendable, Hashable, CaseIterable {
    case created
    case modified
    case metadataChanged = "metadata-changed"
    case renamed
    case moved
    case replaced
    case hardLinkCreated = "hardlink-created"
    case removed
    case movedIntoScope = "moved-into-scope"
    case transient
    /// A cloud file's contents were removed from this Mac; the file itself is still in the folder as a placeholder
    /// (observed: the item gained the SF_DATALESS flag with the same identity, size and modification time).
    case contentEvicted = "content-evicted"
    /// A cloud placeholder's contents were downloaded to this Mac (observed: SF_DATALESS cleared).
    case contentDownloaded = "content-downloaded"

    /// Short user-facing label.
    public var displayName: String {
        switch self {
        case .created: "Created"
        case .modified: "Modified"
        case .metadataChanged: "Attributes changed"
        case .renamed: "Renamed"
        case .moved: "Moved"
        case .replaced: "Replaced"
        case .hardLinkCreated: "Hard link created"
        case .removed: "Removed from folder"   // never "deleted": see ADR-0002
        case .movedIntoScope: "Moved in"
        case .transient: "Briefly existed"
        case .contentEvicted: "Local copy removed (still in folder)"
        case .contentDownloaded: "Downloaded to this Mac"
        }
    }
}

/// How sure FileGuard is about a conclusion. Ordered from strongest to weakest.
public enum Confidence: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case observed
    case inferredHigh = "inferred-high"
    case inferredLow = "inferred-low"
    case unknown

    private var rank: Int {
        switch self {
        case .observed: 0
        case .inferredHigh: 1
        case .inferredLow: 2
        case .unknown: 3
        }
    }

    /// `a < b` means `a` is *more* certain than `b`.
    public static func < (lhs: Confidence, rhs: Confidence) -> Bool { lhs.rank < rhs.rank }

    public var displayName: String {
        switch self {
        case .observed: "Observed"
        case .inferredHigh: "Inferred (high confidence)"
        case .inferredLow: "Inferred (low confidence)"
        case .unknown: "Unknown"
        }
    }
}

/// A normalized file event as stored and displayed. Optional fields are nil when genuinely unknown.
public struct FileEvent: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let folderID: MonitoredFolder.ID
    public let kind: FileEventKind
    public let confidence: Confidence
    /// Path relative to the monitored folder.
    public let path: String
    public let previousPath: String?
    public let itemKind: ItemKind?
    public let identity: FileIdentity?
    /// When FileGuard observed the change — NOT necessarily when it happened.
    public let observedAt: Date
    /// Raw FSEvents IDs this conclusion is based on.
    public let sourceEventIDs: [UInt64]
    public let notes: [String]
    public let origin: DataOrigin
    /// Union of raw FSEvents flags seen for this path in the batch (nil when not from FSEvents, e.g. rescans).
    public let rawFlags: UInt32?
    /// Item size in bytes after the change (before it, for removals). Nil when unknown.
    public let size: Int64?
    /// Filesystem modification time of the item — NOT when the event was observed.
    public let modifiedAt: Date?

    public init(id: UUID = UUID(), folderID: MonitoredFolder.ID, kind: FileEventKind, confidence: Confidence,
                path: String, previousPath: String? = nil, itemKind: ItemKind? = nil, identity: FileIdentity? = nil,
                observedAt: Date, sourceEventIDs: [UInt64] = [], notes: [String] = [], origin: DataOrigin,
                rawFlags: UInt32? = nil, size: Int64? = nil, modifiedAt: Date? = nil) {
        self.id = id
        self.folderID = folderID
        self.kind = kind
        self.confidence = confidence
        self.path = path
        self.previousPath = previousPath
        self.itemKind = itemKind
        self.identity = identity
        self.observedAt = observedAt
        self.sourceEventIDs = sourceEventIDs
        self.notes = notes
        self.origin = origin
        self.rawFlags = rawFlags
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

/// A folder the user explicitly authorized.
public struct MonitoredFolder: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public var displayName: String
    public var path: String
    /// Security-scoped bookmark (sandbox). Nil for demo folders.
    public var bookmark: Data?
    public let addedAt: Date
    public var isPaused: Bool
    public let origin: DataOrigin

    public init(id: UUID = UUID(), displayName: String, path: String, bookmark: Data? = nil,
                addedAt: Date, isPaused: Bool = false, origin: DataOrigin) {
        self.id = id
        self.displayName = displayName
        self.path = path
        self.bookmark = bookmark
        self.addedAt = addedAt
        self.isPaused = isPaused
        self.origin = origin
    }
}

/// Overall monitoring state shown in the menu bar and dashboard.
public enum MonitoringStatus: Sendable, Hashable {
    /// No folders selected yet.
    case notConfigured
    case starting
    case monitoring(folderCount: Int)
    case paused
    /// Running, but something reduces coverage (gap, inaccessible folder…).
    case degraded(reason: String)
    case stopped

    public var title: String {
        switch self {
        case .notConfigured: "Not monitoring — no folders selected"
        case .starting: "Starting…"
        case .monitoring(let n): "Monitoring \(n) folder\(n == 1 ? "" : "s")"
        case .paused: "Monitoring paused"
        case .degraded(let reason): "Limited monitoring: \(reason)"
        case .stopped: "Monitoring stopped"
        }
    }

    public var symbolName: String {
        switch self {
        case .notConfigured: "shield.slash"
        case .starting: "shield"
        case .monitoring: "checkmark.shield"
        case .paused: "pause.circle"
        case .degraded: "exclamationmark.shield"
        case .stopped: "shield.slash"
        }
    }

    public var isPaused: Bool { self == .paused }
}
