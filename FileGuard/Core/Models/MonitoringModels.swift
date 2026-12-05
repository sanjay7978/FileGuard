import Foundation

/// Why FileGuard's view of a folder may be incomplete for some period.
public enum GapReason: String, Codable, Sendable, Hashable, CaseIterable {
    /// FSEvents reported dropped events (kernel or client side) — a rescan reconciled state.
    case eventsDropped = "events-dropped"
    /// FileGuard's own bounded ingest queue overflowed — a rescan reconciled state.
    case queueOverflow = "queue-overflow"
    /// The user paused monitoring; changes during the pause were not recorded individually.
    case paused
    /// The monitored folder (or its volume) was missing or unreadable.
    case folderUnavailable = "folder-unavailable"
    /// The stored checkpoint could not be used (different volume database, IDs wrapped…); full re-baseline.
    case checkpointInvalid = "checkpoint-invalid"
    /// Changes made while FileGuard was not running were found by a rescan, not by FSEvents history.
    case historyIncomplete = "history-incomplete"
    /// Some items inside the folder could not be read.
    case inaccessibleItems = "inaccessible-items"
    /// Events could not be saved (e.g. disk full) and were lost after the retry buffer overflowed.
    case storageFailure = "storage-failure"

    public var displayName: String {
        switch self {
        case .eventsDropped: "Events dropped by macOS"
        case .queueOverflow: "Event queue overflow"
        case .paused: "Monitoring paused"
        case .folderUnavailable: "Folder unavailable"
        case .checkpointInvalid: "History checkpoint reset"
        case .historyIncomplete: "Changes while not running"
        case .inaccessibleItems: "Unreadable items"
        case .storageFailure: "History could not be saved"
        }
    }
}

/// A period or moment where monitoring coverage was reduced. Always shown to the user — never hidden.
public struct MonitoringGap: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let folderID: MonitoredFolder.ID
    public let reason: GapReason
    public let detectedAt: Date
    /// Start of the uncovered period, when known.
    public var startedAt: Date?
    /// End of the uncovered period, when known (nil = still open or instantaneous).
    public var endedAt: Date?
    public var detail: String
    /// Number of differences a reconciliation rescan found (nil if no rescan ran).
    public var reconciledChanges: Int?

    public init(id: UUID = UUID(), folderID: MonitoredFolder.ID, reason: GapReason, detectedAt: Date,
                startedAt: Date? = nil, endedAt: Date? = nil, detail: String, reconciledChanges: Int? = nil) {
        self.id = id
        self.folderID = folderID
        self.reason = reason
        self.detectedAt = detectedAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.detail = detail
        self.reconciledChanges = reconciledChanges
    }
}

/// Per-folder monitoring state.
public enum FolderState: Sendable, Hashable {
    case starting
    case scanning
    case monitoring
    case paused
    case unavailable(reason: String)

    public var title: String {
        switch self {
        case .starting: "Starting"
        case .scanning: "Scanning"
        case .monitoring: "Monitoring"
        case .paused: "Paused"
        case .unavailable(let r): "Unavailable — \(r)"
        }
    }
}

public struct FolderStatus: Identifiable, Sendable, Hashable {
    public var folder: MonitoredFolder
    public var state: FolderState
    public var trackedItemCount: Int
    public var lastEventAt: Date?
    public var id: MonitoredFolder.ID { folder.id }

    public init(folder: MonitoredFolder, state: FolderState, trackedItemCount: Int = 0, lastEventAt: Date? = nil) {
        self.folder = folder
        self.state = state
        self.trackedItemCount = trackedItemCount
        self.lastEventAt = lastEventAt
    }
}
