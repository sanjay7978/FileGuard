import Foundation

/// Typed errors surfaced to the user. Each case carries enough context for a helpful message
/// without exposing private paths in logs (callers log the case, not the message).
public enum FileGuardError: Error, Sendable, Equatable, LocalizedError {
    case applicationSupportUnavailable(underlying: String)
    case folderInaccessible(displayName: String)
    case bookmarkStale(displayName: String)
    case bookmarkCreationFailed(underlying: String)
    case monitoringUnavailable(reason: String)
    case storageFailure(underlying: String)
    case invalidConfiguration(String)
    case folderNotAllowed(displayName: String, reason: String)
    case folderAlreadyMonitored(displayName: String)
    case unsupportedInDemoMode
    case databaseRecovered(backupName: String)

    public var errorDescription: String? {
        switch self {
        case .applicationSupportUnavailable:
            "FileGuard couldn't create its data folder."
        case .folderInaccessible(let name):
            "FileGuard no longer has access to “\(name)”."
        case .bookmarkStale(let name):
            "Access to “\(name)” needs to be confirmed again."
        case .bookmarkCreationFailed:
            "FileGuard couldn't remember access to the selected folder."
        case .monitoringUnavailable(let reason):
            "Monitoring is unavailable: \(reason)"
        case .storageFailure:
            "FileGuard couldn't save its history."
        case .invalidConfiguration(let detail):
            "Invalid configuration: \(detail)"
        case .folderNotAllowed(let name, let reason):
            "“\(name)” can't be monitored: \(reason)"
        case .folderAlreadyMonitored(let name):
            "“\(name)” is already monitored, or overlaps a monitored folder."
        case .unsupportedInDemoMode:
            "This isn't available in demo mode."
        case .databaseRecovered(let name):
            "FileGuard's history file was damaged and has been replaced. The damaged copy was kept as “\(name)”."
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .folderInaccessible, .bookmarkStale:
            "Open Settings → Monitored Folders and select the folder again."
        case .applicationSupportUnavailable, .storageFailure:
            "Check that your disk has free space, then restart FileGuard."
        default:
            nil
        }
    }
}
