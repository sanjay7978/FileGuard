import Foundation

/// The evidence behind one conclusion. Every step and finding of an investigation carries one;
/// a conclusion without stored evidence is never produced (ADR-0012).
public struct Evidence: Sendable, Hashable {
    /// FileGuard events (by id) the conclusion is based on.
    public var eventIDs: [UUID]
    /// Raw macOS FSEvents IDs behind those events.
    public var fsEventIDs: [UInt64]
    /// Plain-language reasoning (e.g. "same device and inode", "checked on disk just now").
    public var basis: [String]

    public init(eventIDs: [UUID] = [], fsEventIDs: [UInt64] = [], basis: [String] = []) {
        self.eventIDs = eventIDs
        self.fsEventIDs = fsEventIDs
        self.basis = basis
    }

    public static func event(_ e: FileEvent, _ basis: String...) -> Evidence {
        Evidence(eventIDs: [e.id], fsEventIDs: e.sourceEventIDs, basis: basis + e.notes)
    }
}

/// One reconstructed step in a file's story, in chronological order.
public struct InvestigationStep: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// A change FileGuard recorded for this file itself.
        case event(FileEventKind)
        /// The file's path changed because a folder containing it was renamed or moved.
        case movedWithFolder(folderFrom: String, folderTo: String)
    }

    public let id: String
    public let kind: Kind
    public let at: Date
    public let fromPath: String?
    public let toPath: String
    public let confidence: Confidence
    public let summary: String
    public let evidence: Evidence
}

/// Where the file was, and since when (derived from steps; times are observation times).
public struct LocationSegment: Sendable, Hashable, Identifiable {
    public let path: String
    public let since: Date
    public let until: Date?
    public var id: String { "\(path)@\(since.timeIntervalSince1970)" }
}

/// What FileGuard can say about the file's location right now.
public enum LocationVerdict: Sendable, Hashable {
    /// Checked on disk just now: same file identity at this path.
    case verifiedPresent(path: String)
    /// Recorded as present, but the folder isn't being monitored or is unavailable, so it can't be checked.
    case unverified(path: String, reason: String)
    /// Recorded as present, but nothing is at that path now (change not yet processed, or a gap).
    case notAtLastKnownPath(path: String)
    /// Something exists at the path, but it is a different file (different identity).
    case differentItemAtPath(path: String)
    /// Not at the recorded path, but the same identity is at another path (verified on disk).
    case foundElsewhere(path: String)
    /// Left the monitored folder by a rename/move — commonly the Trash or another folder. Destination unknown.
    case leftMonitoredFolder(lastPath: String, at: Date)
    /// Unlinked from the folder (e.g. rm). Not proof the data is unrecoverable.
    case unlinked(lastPath: String, at: Date)
    /// Removed, but the operation is unknown (e.g. found missing by a rescan).
    case removedUnknown(lastPath: String, at: Date)
    /// A temporary file that became another file's new version (atomic save).
    case mergedIntoAnother(recordID: Int64)
    /// A demo record: nothing on this Mac to check.
    case demo(path: String)

    /// Short headline for the UI. Never says "deleted" (ADR-0002).
    public var headline: String {
        switch self {
        case .verifiedPresent: "It's in the folder — verified just now"
        case .unverified: "Recorded as present — can't verify right now"
        case .notAtLastKnownPath: "Not at its last known location"
        case .differentItemAtPath: "A different file is at its last known location"
        case .foundElsewhere: "Found at a different location"
        case .leftMonitoredFolder: "Left the monitored folder"
        case .unlinked: "Removed from the folder"
        case .removedUnknown: "No longer in the folder"
        case .mergedIntoAnother: "Became part of another file"
        case .demo: "Demo file — not on this Mac"
        }
    }

    public var isVerifiedOnDisk: Bool {
        switch self {
        case .verifiedPresent, .foundElsewhere: true
        default: false
        }
    }

    /// Path that may be revealed in Finder (only when verified on disk).
    public var revealablePath: String? {
        switch self {
        case .verifiedPresent(let p), .foundElsewhere(let p): p
        default: nil
        }
    }
}

/// Something the user should know when judging the reconstruction.
public struct Finding: Identifiable, Sendable, Hashable {
    public enum Severity: Int, Sendable, Hashable, Comparable {
        case info = 0, uncertain = 1, warning = 2
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }
    public enum Topic: String, Sendable, Hashable {
        case historyStart, originUnknown, fateUnknown, gaps, sameName, identityReused, hardLink,
             atomicSave, copy, inferredSteps, crossFolder, locationCheck, retention
    }

    public let topic: Topic
    public let severity: Severity
    public let title: String
    public let detail: String
    public let evidence: Evidence
    public var id: String { "\(topic.rawValue)-\(title)" }
}

/// Another record that may be connected. Shown as a candidate; NEVER merged automatically.
public struct RelatedFile: Identifiable, Sendable, Hashable {
    public enum Relation: String, Sendable, Hashable {
        /// Same identity seen in another monitored folder shortly after this one left (move between folders).
        case continuedInAnotherFolder
        /// This one arrived shortly after a record with the same identity left another monitored folder.
        case cameFromAnotherFolder
        /// Same name and size appeared elsewhere shortly after — possibly a move across volumes or a copy.
        case possibleContinuation
        /// Same identity in the same folder at another time, arriving by a move (not a creation):
        /// probably the same file leaving and coming back (e.g. restored from the Trash). Not certain.
        case probablySameFileReturning
        /// Same identity, but at a different time: the filesystem reused the identifier.
        case reusedIdentity
        /// Another name for the same file (hard link).
        case hardLink
        /// Another file that has had the same name. NOT the same file.
        case sameName
        /// The temporary file of an atomic save that became this file's content.
        case mergedTemporary
    }

    public let record: FileRecord
    public let relation: Relation
    public let confidence: Confidence
    public let reason: String
    public var id: String { "\(record.id)-\(relation.rawValue)" }
}

/// A complete, evidence-cited reconstruction of what happened to one file.
public struct Investigation: Sendable {
    public let record: FileRecord
    public let steps: [InvestigationStep]
    public let locations: [LocationSegment]
    public let verdict: LocationVerdict
    public let findings: [Finding]
    public let related: [RelatedFile]
    public let gaps: [MonitoringGap]
    /// Every name the file has had, oldest first.
    public let names: [String]
    /// The weakest confidence among the steps (how much of the story is inferred).
    public let overallConfidence: Confidence
    /// One evidence-based paragraph. Built only from the facts above.
    public let summary: String
    public let investigatedAt: Date

    public var previousNames: [String] { names.filter { $0 != record.currentName } }
    public var isUncertain: Bool { overallConfidence >= .inferredLow || findings.contains { $0.severity >= .uncertain } }
}
