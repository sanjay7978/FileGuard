import Foundation

/// In-memory, indexed snapshot of one monitored folder: path → metadata.
///
/// Indexes (rebuilt on decode, never persisted):
/// - `children`: parent path → child paths, so subtree operations are O(subtree), not O(all items).
/// - `byIdentity`: (device, inode) → paths, for rename/move/hard-link correlation.
/// Phase 3 moves persistence to SQLite; this type remains the working set.
public struct SnapshotStore: Sendable {
    /// An entry's metadata without its path (the path is the dictionary key): 64 instead of 80 bytes per slot.
    struct Meta: Sendable {
        let identity: FileIdentity
        let kind: ItemKind
        let size: Int64
        let modifiedNs: Int64
        let changedNs: Int64
        let linkCount: UInt64
        let mode: UInt32
        let fileFlags: UInt32

        init(_ e: FileEntry) {
            identity = e.identity; kind = e.kind; size = e.size; modifiedNs = e.modifiedNs; changedNs = e.changedNs
            linkCount = e.linkCount; mode = e.mode; fileFlags = e.fileFlags
        }

        func entry(_ path: String) -> FileEntry {
            FileEntry(path: path, identity: identity, kind: kind, size: size, modifiedNs: modifiedNs, changedNs: changedNs,
                      linkCount: linkCount, mode: mode, fileFlags: fileFlags)
        }
    }

    private var meta: [String: Meta] = [:]
    private var children: [String: Set<String>] = [:]
    /// One path per identity (the common case) without a per-item Set allocation; additional paths of the same
    /// identity (hard links) live in `extraLinks`. Phase 10 memory follow-up: the old `[FileIdentity: Set<String>]`
    /// allocated a Set for every item.
    private var byIdentity: [FileIdentity: String] = [:]
    private var extraLinks: [FileIdentity: Set<String>] = [:]
    /// Paths inserted, replaced or removed since the last `drainChanges()` (for incremental persistence).
    private var changed: Set<String> = []

    public init() {}

    /// Builds a store from existing entries (journal starts empty: these are the persisted/baseline state).
    public init<S: Sequence>(_ items: S) where S.Element == FileEntry {
        // Reserve once: growing a large dictionary doubles and copies it repeatedly, and the freed copies stay in the
        // process footprint (measured in Phase 10: ~40 % of the snapshot's memory at 100,000 items).
        let n = items.underestimatedCount
        if n > 0 {
            meta.reserveCapacity(n)
            byIdentity.reserveCapacity(n)
        }
        for e in items { insert(e) }
        changed = []
    }

    public var count: Int { meta.count }
    public subscript(path: String) -> FileEntry? { meta[path]?.entry(path) }
    /// Every entry (built on demand; used for a full checkpoint save).
    public var allEntries: [FileEntry] { meta.map { $0.value.entry($0.key) } }
    public var allPaths: Set<String> { Set(meta.keys) }

    public mutating func insert(_ e: FileEntry) {
        if let old = meta[e.path] { unindexIdentity(old.entry(e.path)) }
        meta[e.path] = Meta(e)
        children[parent(of: e.path), default: []].insert(e.path)
        if let first = byIdentity[e.identity], first != e.path {
            extraLinks[e.identity, default: []].insert(e.path)
        } else {
            byIdentity[e.identity] = e.path
        }
        changed.insert(e.path)
    }

    /// Removes one path (not its descendants).
    @discardableResult
    public mutating func remove(_ path: String) -> FileEntry? {
        guard let oldMeta = meta.removeValue(forKey: path) else { return nil }
        let old = oldMeta.entry(path)
        changed.insert(path)
        let p = parent(of: path)
        children[p]?.remove(path)
        if children[p]?.isEmpty == true { children[p] = nil }
        unindexIdentity(old)
        return old
    }

    /// The entry at `path` and, if it is a directory, all its descendants (depth-first).
    public func subtree(_ path: String) -> [FileEntry] {
        guard let top = self[path] else { return [] }
        var out = [top]
        var stack = Array(children[path] ?? [])
        while let p = stack.popLast() {
            guard let e = self[p] else { continue }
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

    public func paths(withIdentity id: FileIdentity) -> Set<String> {
        guard let first = byIdentity[id] else { return [] }
        guard let more = extraLinks[id] else { return [first] }
        return more.union([first])
    }

    public var hasChanges: Bool { !changed.isEmpty }

    /// Returns and clears the change journal: current entries for changed paths, and paths now absent.
    public mutating func drainChanges() -> (upserts: [FileEntry], deletes: [String]) {
        var ups: [FileEntry] = []
        var dels: [String] = []
        for p in changed {
            if let e = self[p] { ups.append(e) } else { dels.append(p) }
        }
        changed.removeAll(keepingCapacity: ups.count + dels.count < 4096)   // don't pin a huge buffer after a big batch
        return (ups, dels)
    }

    /// Clears the journal without reporting (e.g. right after a full save).
    public mutating func clearChanges() { changed.removeAll(keepingCapacity: changed.count < 4096) }

    private mutating func unindexIdentity(_ e: FileEntry) {
        let id = e.identity
        if byIdentity[id] == e.path {
            // Promote another hard link (if any) to be the primary path.
            if var more = extraLinks.removeValue(forKey: id), let next = more.popFirst() {
                byIdentity[id] = next
                if !more.isEmpty { extraLinks[id] = more }
            } else {
                byIdentity[id] = nil
            }
        } else if var more = extraLinks.removeValue(forKey: id) {
            more.remove(e.path)
            if !more.isEmpty { extraLinks[id] = more }
        }
    }

    /// Parent directory path, with Swift string operations (no temporary NSString per call). Same results as
    /// `deletingLastPathComponent` for the absolute, normalised paths stored here.
    func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        if slash == path.startIndex { return "/" }
        return String(path[..<slash])
    }
}

extension SnapshotStore: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        self.init(try c.decode([FileEntry].self))
        clearChanges()
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(allEntries)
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
