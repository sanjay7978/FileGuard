import Darwin
import Foundation

// Cloud diagnostics (Phase 8, ADR-0015). Uses only supported, metadata-only sources:
// - the folder's location (iCloud Drive and File Provider folders live in known places),
// - URL resource values macOS reports (ubiquitous item keys, volume keys),
// - the SF_DATALESS flag the monitor already reads with lstat().
// It never opens, hashes or downloads a cloud file, and never contacts a provider.

/// How sure a diagnostic statement is.
public enum DiagnosticBasis: String, Codable, Sendable, Hashable {
    /// Read directly from the file system / macOS.
    case fact
    /// Concluded from facts; may be wrong.
    case inference
    /// FileGuard cannot tell.
    case unknown

    public var label: String {
        switch self {
        case .fact: "Confirmed"
        case .inference: "Likely"
        case .unknown: "Unknown"
        }
    }
}

public struct DiagnosticStatement: Codable, Sendable, Hashable, Identifiable {
    public var id: String { text }
    public let basis: DiagnosticBasis
    public let text: String
    public init(_ basis: DiagnosticBasis, _ text: String) { self.basis = basis; self.text = text }
}

/// Where a monitored folder's files live.
public struct StorageLocation: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, Hashable {
        case local
        case iCloudDrive = "icloud-drive"
        case fileProvider = "file-provider"     // ~/Library/CloudStorage (Dropbox, Google Drive, OneDrive, Box…)
        case externalVolume = "external-volume"
        case networkVolume = "network-volume"
    }
    public let kind: Kind
    /// Provider display name, when identifiable (never includes the account part of the folder name).
    public let provider: String?
    public let basis: DiagnosticStatement

    public var isCloud: Bool { kind == .iCloudDrive || kind == .fileProvider }

    public var title: String {
        switch kind {
        case .local: "On this Mac"
        case .iCloudDrive: "iCloud Drive"
        case .fileProvider: provider ?? "Cloud storage provider"
        case .externalVolume: "External drive"
        case .networkVolume: "Network volume"
        }
    }
}

/// Facts about one file's cloud state, as macOS reports them. Nil fields: not reported.
public struct FileCloudStatus: Sendable, Hashable {
    public let isPlaceholder: Bool
    public let isCloudItem: Bool?
    public let downloaded: Bool?
    public let uploaded: Bool?
    public let uploading: Bool?
    public let downloading: Bool?
    public let hasConflicts: Bool?
    public let excludedFromSync: Bool?
}

public struct CloudFolderDiagnosis: Sendable, Hashable {
    public let location: StorageLocation
    public let files: Int
    public let placeholders: Int
    public let placeholderBytes: Int64
    public let recentEvictions: Int
    public let recentDownloads: Int
    public let statements: [DiagnosticStatement]
}

public enum CloudDiagnostics {
    /// The user's real home folder (inside the sandbox, `NSHomeDirectory()` is the container).
    public static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    static let knownProviders = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox", "Box": "Box",
                                 "pCloudDrive": "pCloud", "SynologyDrive": "Synology Drive", "ProtonDrive": "Proton Drive"]

    /// Classifies a folder by its path (pure; tested). `volume` carries what macOS reports about its volume, if known.
    public static func classify(path: String, home: String = realHome, isUbiquitous: Bool? = nil,
                                volumeIsLocal: Bool? = nil, volumeIsRemovable: Bool? = nil) -> StorageLocation {
        let mobile = home + "/Library/Mobile Documents"
        let storage = home + "/Library/CloudStorage/"
        if path == mobile || path.hasPrefix(mobile + "/") {
            return StorageLocation(kind: .iCloudDrive, provider: "iCloud Drive",
                                   basis: DiagnosticStatement(.fact, "The folder is inside iCloud Drive's storage location (~/Library/Mobile Documents)."))
        }
        if path.hasPrefix(storage) {
            let dir = path.dropFirst(storage.count).split(separator: "/").first.map(String.init) ?? ""
            let vendor = String(dir.split(separator: "-", maxSplits: 1).first ?? "")   // "GoogleDrive-<account>" → "GoogleDrive"
            let name = knownProviders[vendor] ?? (vendor.isEmpty ? nil : vendor)
            return StorageLocation(kind: .fileProvider, provider: name,
                                   basis: DiagnosticStatement(.fact, "The folder is inside ~/Library/CloudStorage, where macOS keeps folders of cloud storage apps (File Provider)."))
        }
        if isUbiquitous == true {
            return StorageLocation(kind: .iCloudDrive, provider: "iCloud Drive",
                                   basis: DiagnosticStatement(.fact, "macOS reports this folder as an iCloud item (for example, Desktop & Documents synced with iCloud)."))
        }
        if volumeIsLocal == false {
            return StorageLocation(kind: .networkVolume, provider: nil,
                                   basis: DiagnosticStatement(.fact, "macOS reports the folder's volume as a network volume."))
        }
        if volumeIsRemovable == true {
            return StorageLocation(kind: .externalVolume, provider: nil,
                                   basis: DiagnosticStatement(.fact, "macOS reports the folder's volume as removable or ejectable."))
        }
        let known = isUbiquitous != nil || volumeIsLocal != nil
        return StorageLocation(kind: .local, provider: nil,
                               basis: DiagnosticStatement(known ? .fact : .inference,
                                                          known ? "Not in a cloud storage location, and macOS doesn't report it as a cloud item."
                                                                : "Not in a known cloud storage location (macOS couldn't be asked about this folder)."))
    }

    /// Classifies a real folder, asking macOS for metadata only (requires access to the folder).
    public static func location(of path: String) -> StorageLocation {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let v = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsEjectableKey])
        let removable = v.map { ($0.volumeIsRemovable ?? false) || ($0.volumeIsEjectable ?? false) }
        return classify(path: path, isUbiquitous: v?.isUbiquitousItem, volumeIsLocal: v?.volumeIsLocal, volumeIsRemovable: removable)
    }

    /// One file's cloud state. Reads lstat flags and resource values only; never opens the file.
    public static func status(ofFile path: String, probe: FileSystemProbe = LocalFileSystemProbe()) -> FileCloudStatus? {
        guard case .entry(let e) = probe.stat(path) else { return nil }
        let url = URL(fileURLWithPath: path)
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsUploadedKey,
                                         .ubiquitousItemIsUploadingKey, .ubiquitousItemIsDownloadingKey,
                                         .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemIsExcludedFromSyncKey]
        let v = try? url.resourceValues(forKeys: keys)
        let ds = v?.ubiquitousItemDownloadingStatus
        return FileCloudStatus(isPlaceholder: e.isDataless, isCloudItem: v?.isUbiquitousItem,
                               downloaded: ds.map { $0 == .current || $0 == .downloaded },
                               uploaded: v?.ubiquitousItemIsUploaded, uploading: v?.ubiquitousItemIsUploading,
                               downloading: v?.ubiquitousItemIsDownloading, hasConflicts: v?.ubiquitousItemHasUnresolvedConflicts,
                               excludedFromSync: v?.ubiquitousItemIsExcludedFromSync)
    }

    /// Plain-language statements about a file's state, each labelled fact / inference / unknown (pure; tested).
    public static func statements(for s: FileCloudStatus, location: StorageLocation) -> [DiagnosticStatement] {
        var out: [DiagnosticStatement] = []
        out.append(s.isPlaceholder
            ? DiagnosticStatement(.fact, "Its contents are not stored on this Mac (cloud placeholder). FileGuard does not open it, so it is not downloaded.")
            : DiagnosticStatement(.fact, "Its contents are stored on this Mac."))
        if let c = s.hasConflicts, c { out.append(DiagnosticStatement(.fact, "macOS reports unresolved sync conflicts for this file.")) }
        if let u = s.uploading, u { out.append(DiagnosticStatement(.fact, "macOS reports it is uploading.")) }
        if let d = s.downloading, d { out.append(DiagnosticStatement(.fact, "macOS reports it is downloading.")) }
        if let x = s.excludedFromSync, x { out.append(DiagnosticStatement(.fact, "macOS reports it is excluded from sync.")) }
        if let up = s.uploaded {
            out.append(up ? DiagnosticStatement(.fact, "macOS reports it has been uploaded.")
                          : DiagnosticStatement(.fact, "macOS reports it has not finished uploading."))
        } else if location.isCloud {
            out.append(DiagnosticStatement(.unknown, "\(location.title) doesn't report upload state to macOS for this file, so FileGuard can't tell whether the cloud copy is current."))
        }
        return out
    }

    /// Folder-level diagnosis from stored data (snapshot + events) and the folder's monitoring state (pure; tested).
    public static func diagnose(location: StorageLocation, files: Int, placeholders: Int, placeholderBytes: Int64,
                                recentEvictions: Int, recentDownloads: Int, isUnavailable: Bool) -> CloudFolderDiagnosis {
        var s: [DiagnosticStatement] = [location.basis]
        if placeholders > 0 {
            s.append(DiagnosticStatement(.fact, "\(placeholders) of \(files) files are cloud placeholders: their contents aren't on this Mac. FileGuard records their names and changes but never downloads them; versions and Git comparison skip them."))
        } else if files > 0 {
            s.append(DiagnosticStatement(.fact, "All \(files) files FileGuard knows in this folder have their contents on this Mac."))
        }
        if recentEvictions > 0 {
            s.append(DiagnosticStatement(.fact, "In the last 7 days, \(recentEvictions) file\(recentEvictions == 1 ? "" : "s") had only the local copy removed (they stayed in the folder). That is different from a removal: the file still exists."))
        }
        if recentDownloads > 0 {
            s.append(DiagnosticStatement(.fact, "In the last 7 days, \(recentDownloads) placeholder\(recentDownloads == 1 ? " was" : "s were") downloaded to this Mac."))
        }
        if location.isCloud {
            s.append(DiagnosticStatement(.inference, "When a file is removed from this folder, the provider usually removes it from the cloud too, and may keep it in its own Recently Deleted area. FileGuard can't see the provider's side."))
            s.append(DiagnosticStatement(.unknown, "FileGuard can't see whether the provider has finished syncing, or changes made on other devices before they arrive here."))
        }
        if isUnavailable {
            s.append(location.isCloud
                ? DiagnosticStatement(.inference, "The folder is unavailable. For a cloud folder this often means the provider app was quit, signed out or removed this folder — not necessarily that files were deleted.")
                : location.kind == .externalVolume || location.kind == .networkVolume
                ? DiagnosticStatement(.inference, "The folder is unavailable, most likely because its volume was ejected or disconnected.")
                : DiagnosticStatement(.fact, "The folder is unavailable: it was moved, renamed, removed, or access was lost."))
        }
        return CloudFolderDiagnosis(location: location, files: files, placeholders: placeholders, placeholderBytes: placeholderBytes,
                                    recentEvictions: recentEvictions, recentDownloads: recentDownloads, statements: s)
    }

    /// What can be said about a removed file in a cloud folder (the "local removal vs deletion" distinction).
    public static func removalStatements(location: StorageLocation, hadEvictionBefore: Bool) -> [DiagnosticStatement] {
        guard location.isCloud else { return [] }
        var s = [DiagnosticStatement(.fact, "The file left the folder on this Mac — it was not only made online-only (that would show as “Local copy removed”).")]
        if hadEvictionBefore { s.append(DiagnosticStatement(.fact, "Earlier, its local copy had been removed while it stayed in the folder.")) }
        s.append(DiagnosticStatement(.inference, "\(location.title) usually syncs a removal as a deletion; check the provider's website or Recently Deleted."))
        return s
    }
}
