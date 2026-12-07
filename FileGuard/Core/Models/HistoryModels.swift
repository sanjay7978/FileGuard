import Foundation

/// Lifecycle of a file record (one file identity followed across renames and moves).
public enum RecordStatus: String, Codable, Sendable, Hashable {
    /// Last known to exist at `currentPath`.
    case present
    /// Left the monitored folder or was unlinked. Not proof the data is gone (ADR-0002).
    case removed
    /// A temporary item that became another record's content (e.g. the temp file of an atomic save).
    case merged
}

/// One file identity as FileGuard knows it.
public struct FileRecord: Identifiable, Sendable, Hashable {
    public let id: Int64
    public let folderID: MonitoredFolder.ID
    public let identity: FileIdentity?
    public let itemKind: ItemKind?
    /// Last known path, relative to the monitored folder.
    public let currentPath: String
    public let currentName: String
    public let status: RecordStatus
    public let firstSeenAt: Date
    public let lastSeenAt: Date
    public let removedAt: Date?
    public let size: Int64?
    public let modifiedAt: Date?
}

/// Search for files by current OR any previous name (case-insensitive substring).
public struct FileSearchQuery: Sendable, Hashable {
    public var text: String
    public var folderID: MonitoredFolder.ID?
    public var includeRemoved: Bool
    /// Part of a path the file has had (current or former), e.g. "Documents/College".
    public var pathContains: String?
    /// Extension without the dot, matched against any name the file has had.
    public var fileExtension: String?
    /// The file was known to FileGuard at some time within [seenFrom, seenTo].
    public var seenFrom: Date?
    public var seenTo: Date?
    public var limit: Int
    public var offset: Int

    public var hasNonTextFilters: Bool {
        !(pathContains ?? "").trimmingCharacters(in: .whitespaces).isEmpty
            || !(fileExtension ?? "").trimmingCharacters(in: .whitespaces).isEmpty || seenFrom != nil || seenTo != nil
    }

    public init(text: String, folderID: MonitoredFolder.ID? = nil, includeRemoved: Bool = true, pathContains: String? = nil,
                fileExtension: String? = nil, seenFrom: Date? = nil, seenTo: Date? = nil, limit: Int = 50, offset: Int = 0) {
        self.pathContains = pathContains
        self.fileExtension = fileExtension
        self.seenFrom = seenFrom
        self.seenTo = seenTo
        self.text = text
        self.folderID = folderID
        self.includeRemoved = includeRemoved
        self.limit = limit
        self.offset = offset
    }
}

public struct FileSearchResult: Identifiable, Sendable, Hashable {
    public let record: FileRecord
    /// Every name of this record that matched (may differ from the current name).
    public let matchedNames: [String]
    public var id: Int64 { record.id }

    /// True if the match was only on a former name.
    public var matchedPreviousNameOnly: Bool { !matchedNames.contains(record.currentName) }
}

/// Filtered, paginated event listing (newest first).
public struct EventQuery: Sendable, Hashable {
    public var text: String?
    public var folderID: MonitoredFolder.ID?
    public var kinds: Set<FileEventKind>?
    public var from: Date?
    public var to: Date?
    /// File extension without the dot, e.g. "pdf".
    public var fileExtension: String?
    public var recordID: Int64?
    public var confidences: Set<Confidence>?
    public var limit: Int
    public var offset: Int

    public init(text: String? = nil, folderID: MonitoredFolder.ID? = nil, kinds: Set<FileEventKind>? = nil,
                from: Date? = nil, to: Date? = nil, fileExtension: String? = nil, recordID: Int64? = nil,
                confidences: Set<Confidence>? = nil, limit: Int = 100, offset: Int = 0) {
        self.confidences = confidences
        self.text = text
        self.folderID = folderID
        self.kinds = kinds
        self.from = from
        self.to = to
        self.fileExtension = fileExtension
        self.recordID = recordID
        self.limit = limit
        self.offset = offset
    }
}

/// How much history to keep.
/// Events per time bucket and kind (dashboard chart).
public struct ActivityBucket: Sendable, Hashable, Identifiable {
    public let start: Date
    public let kind: FileEventKind
    public let count: Int
    public var id: String { "\(start.timeIntervalSince1970)-\(kind.rawValue)" }
}

/// Headline numbers for the dashboard.
public struct ActivitySummary: Sendable, Hashable {
    public let eventsInWindow: Int
    public let removalsInWindow: Int
    public let presentFiles: Int
    public let openGaps: Int
}

public struct RetentionPolicy: Sendable, Hashable {
    public var maxAgeDays: Int
    /// Approximate upper bound for the database file, in bytes.
    public var maxDatabaseBytes: Int64

    public init(maxAgeDays: Int, maxDatabaseBytes: Int64) {
        self.maxAgeDays = maxAgeDays
        self.maxDatabaseBytes = maxDatabaseBytes
    }
}

public struct RetentionReport: Sendable, Hashable {
    /// False when the call stopped at its work budget and more remains (call again).
    public var complete = true
    public var eventsDeleted = 0
    public var recordsDeleted = 0
    public var gapsDeleted = 0
    public var bytesBefore: Int64 = 0
    public var bytesAfter: Int64 = 0
    /// Events deleted only because of the size limit (oldest first).
    public var eventsDeletedForSize = 0
    public init() {}
}

public struct DatabaseStatistics: Sendable, Hashable {
    public let events: Int
    public let records: Int
    public let presentRecords: Int
    public let gaps: Int
    public let bytes: Int64
    public let pendingWrites: Int
}

/// Set when the database was found damaged at launch and replaced (the damaged file is kept).
public struct DatabaseRecovery: Sendable, Hashable {
    public let backupURL: URL
    public let reason: String
}

public extension String {
    /// Name used for search: NFC-normalized, so "é" typed (NFC) matches names stored decomposed (NFD).
    var searchNormalized: String { precomposedStringWithCanonicalMapping }
}
