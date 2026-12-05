import Darwin
import Foundation

/// Canonical absolute path as the kernel (and therefore FSEvents) reports it, via realpath(3).
///
/// Do NOT use `URL.resolvingSymlinksInPath()` for this: Foundation strips the "/private" prefix
/// (e.g. "/private/var/…" → "/var/…"), so paths would no longer match FSEvents' paths and every
/// event would be discarded as out of scope. Falls back to the standardized path if the item is missing.
public func canonicalPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return (path as NSString).standardizingPath }
    defer { free(resolved) }
    return String(cString: resolved)
}

public func canonicalPath(_ url: URL) -> String { canonicalPath(url.path) }
