import Foundation

/// In-memory, indexed snapshot of one monitored folder: path → metadata.
///
/// Indexes (rebuilt on decode, never persisted):
/// - `children`: parent path → child paths, so subtree operations are O(subtree), not O(all items).
/// - `byIdentity`: (device, inode) → paths, for rename/move/hard-link correlation.
/// Phase 3 moves persistence to SQLite; this type remains the working set.
public struct SnapshotStore: Sendable {
    public private(set) var entries: [String: FileEntry] = [:]
    private var children: [String: Set<String>] = [:]
    private var byIdentity: [FileIdentity: Set<String>] = [:]
    /// Paths inserted, replaced or removed since the last `drainChanges()` (for incremental persistence).
    private var changed: Set<String> = []

    public init() {}

    /// Builds a store from existing entries (journal starts empty: these are the persisted/baseline state).
    public init<S: Sequence>(_ items: S) where S.Element == FileEntry {
        for e in items { insert(e) }
        changed.removeAll()
    }

    public var count: Int { entries.count }
    public subscript(path: String) -> FileEntry? { entries[path] }

    public mutating func insert(_ e: FileEntry) {
        if let old = entries[e.path] { unindexIdentity(old) }
        entries[e.path] = e
        children[parent(of: e.path), default: []].insert(e.path)
        byIdentity[e.identity, default: []].insert(e.path)
        changed.insert(e.path)
    }

    /// Removes one path (not its descendants).
    @discardableResult
    public mutating func remove(_ path: String) -> FileEntry? {
        guard let old = entries.removeValue(forKey: path) else { return nil }
        changed.insert(path)
        let p = parent(of: path)
        children[p]?.remove(path)
        if children[p]?.isEmpty == true { children[p] = nil }
        unindexIdentity(old)
        return old
    }

    /// The entry at `path` and, if it is a directory, all its descendants (depth-first).
    public func subtree(_ path: String) -> [FileEntry] {
        guard let top = entries[path] else { return [] }
        var out = [top]
        var stack = Array(children[path] ?? [])
        while let p = stack.popLast() {
            guard let e = entries[p] else { continue }
            out.append(e)
            if let c = children[p] { stack.append(contentsOf: c) }
        }
        return out
    }

    @discardableResult
    public mutating func removeSubtree(_ path: String) -> [FileEntry] {
        let items = subtree(path)
        for e in items { remove(e.path) }
        return items
    }

    public func paths(withIdentity id: FileIdentity) -> Set<String> { byIdentity[id] ?? [] }

    public var hasChanges: Bool { !changed.isEmpty }

    /// Returns and clears the change journal: current entries for changed paths, and paths now absent.
    public mutating func drainChanges() -> (upserts: [FileEntry], deletes: [String]) {
        var ups: [FileEntry] = []
        var dels: [String] = []
        for p in changed {
            if let e = entries[p] { ups.append(e) } else { dels.append(p) }
        }
        changed.removeAll(keepingCapacity: true)
        return (ups, dels)
    }

    /// Clears the journal without reporting (e.g. right after a full save).
    public mutating func clearChanges() { changed.removeAll(keepingCapacity: true) }

    private mutating func unindexIdentity(_ e: FileEntry) {
        byIdentity[e.identity]?.remove(e.path)
        if byIdentity[e.identity]?.isEmpty == true { byIdentity[e.identity] = nil }
    }

    private func parent(of path: String) -> String { (path as NSString).deletingLastPathComponent }
}

extension SnapshotStore: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self.init(try c.decode([FileEntry].self))
        clearChanges()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Array(entries.values))
    }
}

/// Recursively lstat()s a folder. Symlinks are recorded but never followed, so a scan cannot leave
/// the monitored folder. Excluded items are skipped and not descended into.
public struct SnapshotScanner: Sendable {
    public let probe: any FileSystemProbe
    public let exclusions: ExclusionRules

    public init(probe: any FileSystemProbe, exclusions: ExclusionRules) {
        self.probe = probe
        self.exclusions = exclusions
    }

    public struct Result: Sendable {
        public var entries: [FileEntry] = []
        /// Absolute paths that exist but could not be read.
        public var inaccessible: [String] = []
    }

    /// Scans `path` (inclusive) inside the monitored folder `root`.
    public func scan(_ path: String, root: String) -> Result {
        var result = Result()
        var stack = [path]
        while let p = stack.popLast() {
            if p != root && exclusions.isExcluded(relativePath: Self.relative(p, to: root)) { continue }
            switch probe.stat(p) {
            case .missing:
                continue
            case .inaccessible:
                result.inaccessible.append(p)
            case .entry(let e):
                result.entries.append(e)
                guard e.kind == .directory else { continue }   // symlink-to-dir is .symlink: never descended
                do {
                    for name in try probe.contentsOfDirectory(p) { stack.append(p + "/" + name) }
                } catch {
                    result.inaccessible.append(p)
                }
            }
        }
        return result
    }

    public static func relative(_ path: String, to root: String) -> String {
        if path == root { return "." }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }
}
