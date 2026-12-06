import Foundation
import Synchronization
@testable import FileGuardCore

/// Deterministic in-memory filesystem for normalizer tests. Mimics the parts of APFS that matter:
/// identities survive rename/move, case-insensitive lookup, Unicode-canonical names, hard links.
final class FakeFileSystem: FileSystemProbe, @unchecked Sendable {
    private struct Node {
        var identity: FileIdentity
        var kind: ItemKind
        var size: Int64 = 0
        var mtime: Int64 = 1
        var ctime: Int64 = 1
        var mode: UInt32 = 0o644
        var unreadable = false
        var flags: UInt32 = 0
    }

    private let lock = NSLock()
    private var nodes: [String: Node] = [:]   // key: exact-case path
    private var nextInode: UInt64 = 100
    private var tick: Int64 = 10
    let device: UInt64 = 1

    init(root: String) {
        nodes[root] = Node(identity: FileIdentity(device: 1, inode: 2), kind: .directory, mode: 0o755)
    }

    // MARK: FileSystemProbe

    func stat(_ path: String) -> ProbeResult {
        lock.withLock {
            guard let (key, n) = lookup(path) else { return .missing }
            if n.unreadable && n.kind != .directory { return .inaccessible(errno: EACCES) }
            let links = UInt64(nodes.values.filter { $0.identity == n.identity }.count)
            _ = key
            return .entry(FileEntry(path: path, identity: n.identity, kind: n.kind, size: n.size,
                                    modifiedNs: n.mtime, changedNs: n.ctime, linkCount: links, mode: n.mode, fileFlags: n.flags))
        }
    }

    func contentsOfDirectory(_ path: String) throws -> [String] {
        try lock.withLock {
            guard let (key, n) = lookup(path), n.kind == .directory else { throw POSIXError(.ENOTDIR) }
            if n.unreadable { throw POSIXError(.EACCES) }
            return nodes.keys.filter { ($0 as NSString).deletingLastPathComponent == key }
                .map { ($0 as NSString).lastPathComponent }
        }
    }

    /// Case-insensitive, Unicode-canonical lookup (like default APFS).
    private func lookup(_ path: String) -> (String, Node)? {
        if let n = nodes[path] { return (path, n) }
        let lower = path.lowercased()
        return nodes.first { $0.key.lowercased() == lower }.map { ($0.key, $0.value) }
    }

    // MARK: Mutations (test setup)

    private func bump() -> Int64 { tick += 1; return tick }

    @discardableResult
    func create(_ path: String, size: Int64 = 1) -> FileIdentity {
        lock.withLock {
            nextInode += 1
            let id = FileIdentity(device: device, inode: nextInode)
            let t = bump()
            nodes[path] = Node(identity: id, kind: .file, size: size, mtime: t, ctime: t)
            return id
        }
    }

    @discardableResult
    func mkdir(_ path: String) -> FileIdentity {
        lock.withLock {
            nextInode += 1
            let id = FileIdentity(device: device, inode: nextInode)
            nodes[path] = Node(identity: id, kind: .directory, mode: 0o755)
            return id
        }
    }

    func symlink(_ path: String) {
        lock.withLock {
            nextInode += 1
            nodes[path] = Node(identity: FileIdentity(device: device, inode: nextInode), kind: .symlink)
        }
    }

    func write(_ path: String, size: Int64) {
        lock.withLock {
            guard let (k, _) = lookup(path) else { return }
            let t = bump()
            nodes[k]!.size = size; nodes[k]!.mtime = t; nodes[k]!.ctime = t
        }
    }

    func chmod(_ path: String, _ mode: UInt32) {
        lock.withLock {
            guard let (k, _) = lookup(path) else { return }
            nodes[k]!.mode = mode; nodes[k]!.ctime = bump()
        }
    }

    /// Cloud eviction / download: only SF_DATALESS and ctime change (identity, size and mtime stay).
    func setDataless(_ path: String, _ value: Bool) {
        lock.withLock {
            guard let (k, _) = lookup(path) else { return }
            nodes[k]!.flags = value ? nodes[k]!.flags | 0x4000_0000 : nodes[k]!.flags & ~0x4000_0000
            nodes[k]!.ctime = bump()
        }
    }

    func setUnreadable(_ path: String, _ value: Bool) {
        lock.withLock { if let (k, _) = lookup(path) { nodes[k]!.unreadable = value } }
    }

    /// rename(2): moves the item and its subtree; identities are preserved. Replaces an existing target.
    func rename(_ from: String, _ to: String) {
        lock.withLock {
            guard let (src, _) = lookup(from) else { return }
            if let (dst, _) = lookup(to), dst != src { nodes[dst] = nil }
            let moving = nodes.filter { $0.key == src || $0.key.hasPrefix(src + "/") }
            for k in moving.keys { nodes[k] = nil }
            for (k, v) in moving {
                nodes[to + k.dropFirst(src.count)] = v
            }
        }
    }

    func remove(_ path: String) {
        lock.withLock {
            guard let (k, _) = lookup(path) else { return }
            for key in nodes.keys where key == k || key.hasPrefix(k + "/") { nodes[key] = nil }
        }
    }

    func link(_ existing: String, _ new: String) {
        lock.withLock {
            guard let (_, n) = lookup(existing) else { return }
            nodes[new] = n
        }
    }

    func identity(_ path: String) -> FileIdentity? { lock.withLock { lookup(path)?.1.identity } }
}

/// Builds raw FSEvents with increasing IDs.
struct EventFactory {
    private var next: UInt64 = 1000
    let fs: FakeFileSystem

    init(fs: FakeFileSystem) { self.fs = fs }

    mutating func make(_ path: String, _ flags: FSEventFlags, fileID: UInt64? = nil) -> RawFSEvent {
        next += 1
        return RawFSEvent(id: next, path: path, flags: flags, fileID: fileID ?? fs.identity(path)?.inode)
    }
}
