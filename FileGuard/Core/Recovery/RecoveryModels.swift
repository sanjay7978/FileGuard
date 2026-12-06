import Darwin
import Foundation

/// One stored copy of a file's content (opt-in versioning, ADR-0014).
public struct FileVersion: Identifiable, Sendable, Hashable {
    public let id: Int64
    public let folderID: MonitoredFolder.ID
    public let recordID: Int64?
    /// Relative path when it was captured.
    public let path: String
    public let name: String
    public let sha256: String
    public let size: Int64
    public let modifiedAt: Date?
    /// When FileGuard copied it — AFTER the change that produced this content.
    public let capturedAt: Date
}

/// Opt-in versioning settings (stored in the database). Nothing is copied unless a folder is in `enabledFolders`.
public struct VersioningSettings: Codable, Sendable, Equatable {
    /// Folder ids (uuidString) the user explicitly enabled versioning for.
    public var enabledFolders: Set<String> = []
    public var quotaBytes: Int64 = 2 * 1_073_741_824
    public var retentionDays: Int = 30
    public var maxFileBytes: Int64 = 100 * 1_048_576
    /// Never copied (fnmatch names or relative paths): secrets and key material by default.
    public var sensitivePatterns: [String] = [
        ".env", ".env.*", "*.pem", "*.key", "*.p12", "*.pfx", "*.kdbx", "*.keychain", "*.keychain-db",
        "id_rsa*", "id_ed25519*", "id_ecdsa*", "*.gpg", "*.asc", ".netrc", ".npmrc", ".pypirc", "credentials*",
    ]

    public init() {}
    public static let `default` = VersioningSettings()

    public func isEnabled(_ folder: MonitoredFolder.ID) -> Bool { enabledFolders.contains(folder.uuidString) }

    public func isSensitive(_ relativePath: String) -> Bool {
        var names: [String] = []
        var folders: [String] = []
        for p in sensitivePatterns.map({ $0.trimmingCharacters(in: .whitespaces) }) where !p.isEmpty {
            guard p.contains("/") else { names.append(p); continue }
            // A path entry is a glob on the relative path ("Private/*.txt") or a folder ("Private/").
            if fnmatch(p, relativePath, 0) == 0 { return true }
            var folder = p
            while folder.hasSuffix("/") || folder.hasSuffix("/*") { folder = String(folder.dropLast(folder.hasSuffix("/*") ? 2 : 1)) }
            if !folder.isEmpty { folders.append(folder) }
        }
        return ExclusionRules(namePatterns: names, relativePaths: folders).isExcluded(relativePath: relativePath)
    }
}

public enum CaptureOutcome: Sendable, Equatable {
    case stored(FileVersion)
    /// Same content as an existing object: only a new version row was added (no extra disk space).
    case deduplicated(FileVersion)
    case unchanged                       // identical to the latest version of this file
    case skipped(reason: String)
}

/// Where a lost or removed file might be recovered from (spec Phase 7 availability model).
public enum RecoveryAvailability: String, Sendable, Hashable, CaseIterable {
    /// The file exists at a verified location (no recovery needed — just open it).
    case existingElsewhere = "existing"
    /// FileGuard has stored copies (opt-in versioning).
    case fileguardVersion = "version"
    /// It was moved out of the folder — often to the Trash. FileGuard can't look inside the Trash.
    case possiblyInTrash = "trash"
    /// A copy was found in a backup folder the user chose.
    case backupCopy = "backup"
    /// FileGuard can't tell (e.g. how it disappeared is unknown).
    case unknown
    /// No copy FileGuard knows of: no versions, not moved to the Trash, nothing found. Only an external backup can help.
    case noKnownCopy = "none"

    public var title: String {
        switch self {
        case .existingElsewhere: "The file still exists"
        case .fileguardVersion: "FileGuard has saved copies"
        case .possiblyInTrash: "It may be in the Trash"
        case .backupCopy: "Found in your backup"
        case .unknown: "Recovery availability is unknown"
        case .noKnownCopy: "No known recoverable copy"
        }
    }
}

/// One concrete way to get the file back, with honest confidence.
public struct RecoveryOption: Identifiable, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// Open Finder at a location verified on disk just now.
        case revealExisting(absolutePath: String)
        /// Restore a FileGuard-managed version.
        case version(FileVersion)
        /// Look in the Trash (guided — FileGuard has no access to it).
        case checkTrash
        /// A candidate file in a user-selected backup folder.
        case backupFile(url: URL, size: Int64, modifiedAt: Date?, match: String)
        /// Guided: Time Machine (no unsupported APIs are used).
        case timeMachineGuide
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let confidence: Confidence
    public var canRestore: Bool {
        switch kind {
        case .version, .backupFile: true
        default: false
        }
    }
}

public struct RecoveryAssessment: Sendable {
    public let record: FileRecord
    /// Best availability (first in priority order) and all that apply.
    public let primary: RecoveryAvailability
    public let availabilities: [RecoveryAvailability]
    public let options: [RecoveryOption]
    /// Plain explanation, never promising more than the evidence supports.
    public let explanation: String
    public let versions: [FileVersion]
}

/// A restore the user is about to approve: what, from where, to where, and conflict handling.
public struct RestorePlan: Sendable, Hashable {
    public enum Source: Sendable, Hashable {
        case version(FileVersion, objectURL: URL)
        case backup(URL)
    }
    public let source: Source
    public let sourceURL: URL
    public let expectedSHA256: String
    public let size: Int64
    public let destinationDirectory: URL
    public let requestedName: String
    /// The name that will be used — never an existing file's name.
    public let finalName: String
    public var hasConflict: Bool { finalName != requestedName }
    public let recordID: Int64?
}

public enum RestoreResult: Sendable, Equatable {
    case restored(url: URL, sha256: String)
    case failed(reason: String)
}

/// A recorded recovery operation (completed or failed).
public struct RecoveryRecord: Identifiable, Sendable, Hashable {
    public let id: Int64
    public let recordID: Int64?
    public let source: String
    public let destination: String?
    public let status: String
    public let createdAt: Date
    public let completedAt: Date?
    public let detail: String?
    public let sha256: String?
    public let verified: Bool
}
