import Foundation

/// In-memory map of the monitored tree: path -> metadata. The real app persists this in SQLite.
struct Snapshot: Codable {
    var entries: [String: FileEntry] = [:]
    var inaccessible: [String] = []

    /// Recursively lstat()s `root`. Symlinks are recorded but never followed, so the scan
    /// cannot escape the monitored folder. Only metadata is read — never file contents.
    static func scan(_ root: String) -> Snapshot {
        var snap = Snapshot()
        snap.add(subtree: root)
        return snap
    }

    mutating func add(subtree path: String) {
        for e in Snapshot.collect(path, inaccessible: &inaccessible) { entries[e.path] = e }
    }

    static func collect(_ path: String, inaccessible: inout [String]) -> [FileEntry] {
        var out: [FileEntry] = []
        var stack = [path]
        while let p = stack.popLast() {
            switch lstatEntry(p) {
            case .missing: continue
            case .inaccessible: inaccessible.append(p); continue
            case .entry(let e):
                out.append(e)
                guard e.kind == .dir else { continue }   // symlink-to-dir has kind .symlink: not descended
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: p) else {
                    inaccessible.append(p); continue
                }
                for n in names { stack.append(p + "/" + n) }
            }
        }
        return out
    }

    /// Entries at `path` and, if it is a directory in the snapshot, everything beneath it.
    func subtree(_ path: String) -> [FileEntry] {
        guard let top = entries[path] else { return [] }
        guard top.kind == .dir else { return [top] }
        let prefix = path + "/"
        // O(n) scan: fine for a PoC; the app will use an indexed path prefix query.
        return [top] + entries.values.filter { $0.path.hasPrefix(prefix) }
    }
}
