import Foundation

/// Static configuration and app-controlled locations.
/// FileGuard's own data always lives here and is excluded from monitoring (never inside a monitored folder).
public struct AppConfiguration: Sendable, Equatable {
    /// Root of FileGuard's own data (database, checkpoints). In the sandbox this resolves inside the container.
    public let dataDirectory: URL
    /// Whether demo (mock) data is shown. Demo data is always labelled in the UI.
    public let demoMode: Bool

    public init(dataDirectory: URL, demoMode: Bool) {
        self.dataDirectory = dataDirectory
        self.demoMode = demoMode
    }

    public var databaseURL: URL { dataDirectory.appendingPathComponent("history.sqlite") }

    /// Default configuration. `arguments` lets `--demo` switch to demo services.
    public static func standard(arguments: [String] = ProcessInfo.processInfo.arguments,
                                fileManager: FileManager = .default) throws -> AppConfiguration {
        guard let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw FileGuardError.applicationSupportUnavailable(underlying: "no Application Support directory")
        }
        return AppConfiguration(dataDirectory: base.appendingPathComponent("FileGuard", isDirectory: true),
                                demoMode: arguments.contains("--demo"))
    }

    /// Creates the data directory if needed. Owner-only permissions (0700): history contains private paths.
    public func prepareDataDirectory(fileManager: FileManager = .default) throws {
        do {
            try fileManager.createDirectory(at: dataDirectory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
        } catch {
            throw FileGuardError.applicationSupportUnavailable(underlying: String(describing: error))
        }
    }

    /// True when `url` is FileGuard's data directory or inside it — such paths must never be monitored.
    public func isInsideDataDirectory(_ url: URL) -> Bool {
        let data = dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath().path
        return candidate == data || candidate.hasPrefix(data + "/")
    }

    /// True when monitoring `folder` would include FileGuard's own data directory.
    public func folderContainsDataDirectory(_ folder: URL) -> Bool {
        let data = dataDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let f = folder.standardizedFileURL.resolvingSymlinksInPath().path
        return data == f || data.hasPrefix(f == "/" ? "/" : f + "/")
    }
}
