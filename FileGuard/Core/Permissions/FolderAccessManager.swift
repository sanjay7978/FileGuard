import Foundation

/// PermissionManager boundary: remembers user-granted folder access with security-scoped bookmarks
/// (see ADR-0003). FileGuard never asks for Full Disk Access; access comes only from the folder picker.
public struct FolderAccessManager: Sendable {
    /// Security scope is required in the sandboxed app; unit tests may run without it.
    public let securityScoped: Bool

    public init(securityScoped: Bool = true) {
        self.securityScoped = securityScoped
    }

    /// Creates a read-only bookmark for a folder the user selected.
    public func makeBookmark(for folder: URL) throws -> Data {
        var options: URL.BookmarkCreationOptions = []
        if securityScoped { options.formUnion([.withSecurityScope, .securityScopeAllowOnlyReadAccess]) }
        do {
            return try folder.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            Log.permissions.error("Bookmark creation failed: \(String(describing: error), privacy: .private)")
            throw FileGuardError.bookmarkCreationFailed(underlying: String(describing: error))
        }
    }

    public struct Resolved: Sendable {
        public let url: URL
        /// The bookmark still works but should be re-created and saved.
        public let isStale: Bool
    }

    public func resolve(_ bookmark: Data, displayName: String) throws -> Resolved {
        var stale = false
        var options: URL.BookmarkResolutionOptions = [.withoutUI, .withoutMounting]
        if securityScoped { options.insert(.withSecurityScope) }
        do {
            let url = try URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
            return Resolved(url: url, isStale: stale)
        } catch {
            throw FileGuardError.folderInaccessible(displayName: displayName)
        }
    }

    /// Begins long-lived security-scoped access (for as long as a folder is monitored). Balance with `stopAccessing`.
    @discardableResult
    public func startAccessing(_ url: URL) -> Bool {
        securityScoped && url.startAccessingSecurityScopedResource()
    }

    public func stopAccessing(_ url: URL) {
        if securityScoped { url.stopAccessingSecurityScopedResource() }
    }

    /// Runs `body` while holding security-scoped access to `url`, always releasing it afterwards.
    public func withAccess<T>(to url: URL, _ body: (URL) throws -> T) rethrows -> T {
        let started = securityScoped && url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }
}
