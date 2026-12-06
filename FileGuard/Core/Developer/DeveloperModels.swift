import Foundation

// Developer sessions (Phase 8, ADR-0015). A session is a named time window over one or more monitored folders.
// Its report is built only from events FileGuard stored — it never claims which app or process made a change.

/// One developer monitoring session.
public struct DeveloperSession: Identifiable, Codable, Sendable, Hashable {
    public let id: Int64
    public var name: String
    public var folderIDs: [MonitoredFolder.ID]
    public let startedAt: Date
    public var endedAt: Date?
    /// The user asked for a read-only Git comparison when starting the session.
    public var gitEnabled: Bool
    /// Git status taken when the session started (one per repository found).
    public var gitBaseline: [GitSnapshot]
    /// Git status taken when the session stopped.
    public var gitFinal: [GitSnapshot]
    public var note: String?

    public init(id: Int64, name: String, folderIDs: [MonitoredFolder.ID], startedAt: Date, endedAt: Date? = nil,
                gitEnabled: Bool = false, gitBaseline: [GitSnapshot] = [], gitFinal: [GitSnapshot] = [], note: String? = nil) {
        self.id = id
        self.name = name
        self.folderIDs = folderIDs
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.gitEnabled = gitEnabled
        self.gitBaseline = gitBaseline
        self.gitFinal = gitFinal
        self.note = note
    }

    public var isActive: Bool { endedAt == nil }
}

// MARK: - Git

/// What Git reports for one path (porcelain v2). Read-only observation; FileGuard never runs commands that change a repository.
public enum GitChange: String, Codable, Sendable, Hashable, CaseIterable {
    case modified, added, deleted, renamed, copied, typeChanged = "type-changed", untracked, conflicted

    public var displayName: String {
        switch self {
        case .modified: "Modified (tracked)"
        case .added: "Added to the index"
        case .deleted: "Deleted (tracked)"
        case .renamed: "Renamed (tracked)"
        case .copied: "Copied (tracked)"
        case .typeChanged: "Type changed"
        case .untracked: "Untracked"
        case .conflicted: "Merge conflict"
        }
    }
}

public struct GitFileState: Codable, Sendable, Hashable {
    /// Path relative to the repository root, as Git prints it.
    public let path: String
    public let originalPath: String?
    public let change: GitChange
    /// The two-letter XY status (index, worktree), e.g. ".M", "A.", "??".
    public let code: String

    public init(path: String, originalPath: String? = nil, change: GitChange, code: String) {
        self.path = path
        self.originalPath = originalPath
        self.change = change
        self.code = code
    }
}

/// `git status` of one repository at one moment.
public struct GitSnapshot: Codable, Sendable, Hashable {
    public let folderID: MonitoredFolder.ID
    /// The repository root relative to the monitored folder ("" when the folder itself is the repository).
    public let repoPath: String
    public let takenAt: Date
    /// HEAD commit (nil for a repository without commits, or when unknown).
    public let head: String?
    public let branch: String?
    public let entries: [GitFileState]
    /// Commits between the baseline HEAD and this HEAD (only on the final snapshot; nil when unknown).
    public var commitsSinceBaseline: Int?
    /// Why Git status could not be taken (nil when it was taken). Never a guess.
    public let unavailableReason: String?
    public let truncated: Bool

    public init(folderID: MonitoredFolder.ID, repoPath: String, takenAt: Date, head: String? = nil, branch: String? = nil,
                entries: [GitFileState] = [], commitsSinceBaseline: Int? = nil, unavailableReason: String? = nil,
                truncated: Bool = false) {
        self.folderID = folderID
        self.repoPath = repoPath
        self.takenAt = takenAt
        self.head = head
        self.branch = branch
        self.entries = entries
        self.commitsSinceBaseline = commitsSinceBaseline
        self.unavailableReason = unavailableReason
        self.truncated = truncated
    }

    public var isAvailable: Bool { unavailableReason == nil }

    /// Folder-relative path of a repository-relative path.
    public func folderPath(_ repoRelative: String) -> String {
        repoPath.isEmpty ? repoRelative : repoPath + "/" + repoRelative
    }
}

/// Start-versus-stop Git comparison of one repository.
public struct GitRepoComparison: Codable, Sendable, Hashable {
    public let folderID: MonitoredFolder.ID
    public let repoPath: String
    public let branchAtStart: String?
    public let branchAtEnd: String?
    public let headAtStart: String?
    public let headAtEnd: String?
    public let commitsDuringSession: Int?
    /// Changed at stop but not at start (folder-relative paths).
    public let newlyChanged: [GitFileState]
    /// Already changed at start and still changed at stop — not necessarily touched during the session.
    public let preExisting: [GitFileState]
    /// Changed at start, clean at stop (committed, reverted or removed).
    public let noLongerChanged: [GitFileState]
    /// Reported by Git as newly changed, but FileGuard stored no event for the path during the session.
    public let notObserved: [String]
    public let unavailableReason: String?

    public var headChanged: Bool { headAtStart != nil && headAtEnd != nil && headAtStart != headAtEnd }
}

// MARK: - Report

/// The net effect of a session on one item, built from its stored events in order.
public struct SessionFileChange: Identifiable, Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable, CaseIterable {
        case created, modified, moved, removed
        case temporary          // created and removed again during the session
        case attributesOnly = "attributes-only"
        case cloudState = "cloud-state"

        public var displayName: String {
            switch self {
            case .created: "Created"
            case .modified: "Modified"
            case .moved: "Moved or renamed"
            case .removed: "Removed"
            case .temporary: "Created and removed"
            case .attributesOnly: "Attributes changed"
            case .cloudState: "Cloud download state changed"
            }
        }
    }

    public var id: UUID { firstEventID }
    public let folderID: MonitoredFolder.ID
    public let firstEventID: UUID
    /// The latest stored event for the item (opens its history in the inspector).
    public let lastEventID: UUID
    /// Path at the end of the session (or when removed), relative to the folder.
    public let path: String
    /// Path at the start, when it differs (moved or renamed during the session).
    public let originalPath: String?
    public let outcome: Outcome
    /// Contents changed at least once (also true for a moved file that was edited).
    public let contentChanged: Bool
    public let isDirectory: Bool
    public let eventCount: Int
    public let firstObservedAt: Date
    public let lastObservedAt: Date
    /// The weakest confidence among its events.
    public let weakestConfidence: Confidence
    /// What Git reported for the path at the end of the session (nil: no Git comparison covers it).
    public var gitState: GitChange?
    /// A Git comparison covered the path and Git reported nothing for it.
    public var gitReportedNothing: Bool

    public init(folderID: MonitoredFolder.ID, firstEventID: UUID, lastEventID: UUID, path: String, originalPath: String?, outcome: Outcome,
                contentChanged: Bool, isDirectory: Bool, eventCount: Int, firstObservedAt: Date, lastObservedAt: Date,
                weakestConfidence: Confidence, gitState: GitChange? = nil, gitReportedNothing: Bool = false) {
        self.folderID = folderID
        self.firstEventID = firstEventID
        self.lastEventID = lastEventID
        self.path = path
        self.originalPath = originalPath
        self.outcome = outcome
        self.contentChanged = contentChanged
        self.isDirectory = isDirectory
        self.eventCount = eventCount
        self.firstObservedAt = firstObservedAt
        self.lastObservedAt = lastObservedAt
        self.weakestConfidence = weakestConfidence
        self.gitState = gitState
        self.gitReportedNothing = gitReportedNothing
    }
}

public struct SessionTimelineBucket: Codable, Sendable, Hashable {
    public let start: Date
    public let count: Int
}

/// Everything shown in (and exported from) a session report.
public struct SessionReport: Codable, Sendable {
    public let session: DeveloperSession
    public let generatedAt: Date
    /// End of the reported window: the session's end, or `generatedAt` while it is still running.
    public let windowEnd: Date
    public let folderNames: [String: String]   // folder UUID string → display name
    public let changes: [SessionFileChange]
    /// Files (not folders) per outcome.
    public let fileCounts: [String: Int]
    public let folderChangeCount: Int
    public let timeline: [SessionTimelineBucket]
    public let bucketSeconds: Double
    /// Stored events in the window, oldest first (capped; see `eventsTruncated`).
    public let events: [FileEvent]
    public let eventsTruncated: Bool
    public let gaps: [MonitoringGap]
    public let git: [GitRepoComparison]
    /// Untracked files (per Git at stop) that FileGuard observed changing during the session.
    public let untrackedChanged: [String]
    public let statements: [String]

    public func count(_ o: SessionFileChange.Outcome) -> Int { fileCounts[o.rawValue] ?? 0 }
    public var totalFileChanges: Int { fileCounts.values.reduce(0, +) }
}

/// Fixed wording used in every report (and checked by tests).
public enum SessionWording {
    public static let attribution = "FileGuard records what changed, not who changed it. It has no process-level evidence, so these changes are not attributed to any app, tool or AI coding agent — anything running in these folders during the session (editors, build tools, sync clients, agents) could have made them."
    public static let observedOnly = "Only changes FileGuard observed and stored are listed. Times are when FileGuard observed a change, which can be a moment after it happened."
    public static let gitReadOnly = "Git status was read with read-only options (no optional locks, file-system monitor and content filters disabled). FileGuard never runs commands that change a repository."
}
