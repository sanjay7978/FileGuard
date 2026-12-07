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

/// Like `canonicalPath`, but also for a path that doesn't exist yet: the nearest existing ancestor is resolved
/// and the missing components are appended (so the result has no symlink components where the disk has them).
public func canonicalPathAllowingMissing(_ path: String) -> String {
    var existing = (path as NSString).standardizingPath
    var missing: [String] = []
    func exists(_ p: String) -> Bool {
        guard let r = realpath(p, nil) else { return false }
        free(r)
        return true
    }
    while !exists(existing), existing != "/", !existing.isEmpty {
        missing.insert((existing as NSString).lastPathComponent, at: 0)
        existing = (existing as NSString).deletingLastPathComponent
    }
    return missing.reduce(canonicalPath(existing)) { ($0 as NSString).appendingPathComponent($1) }
}
