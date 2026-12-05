import Darwin
import Foundation

/// Metadata of one filesystem item, captured with lstat(). Never follows symlinks, never reads contents.
public struct FileEntry: Codable, Sendable, Hashable {
    /// Absolute path.
    public let path: String
    public let identity: FileIdentity
    public let kind: ItemKind
    public let size: Int64
    /// st_mtime in nanoseconds since 1970 (content modification).
    public let modifiedNs: Int64
    /// st_ctime in nanoseconds since 1970 (inode change: metadata, permissions, xattrs…).
    public let changedNs: Int64
    public let linkCount: UInt64
    public let mode: UInt32
    /// st_flags (BSD file flags, e.g. SF_DATALESS for cloud placeholders).
    public let fileFlags: UInt32

    public init(path: String, identity: FileIdentity, kind: ItemKind, size: Int64, modifiedNs: Int64,
                changedNs: Int64, linkCount: UInt64, mode: UInt32, fileFlags: UInt32 = 0) {
        self.path = path
        self.identity = identity
        self.kind = kind
        self.size = size
        self.modifiedNs = modifiedNs
        self.changedNs = changedNs
        self.linkCount = linkCount
        self.mode = mode
        self.fileFlags = fileFlags
    }

    public var name: String { (path as NSString).lastPathComponent }
    public var modifiedAt: Date { Date(timeIntervalSince1970: Double(modifiedNs) / 1e9) }
    /// Cloud placeholder whose contents are not on disk. Must never be opened or hashed (would download it).
    public var isDataless: Bool { fileFlags & 0x4000_0000 != 0 }   // SF_DATALESS (sys/stat.h)

    func relocated(to newPath: String) -> FileEntry {
        FileEntry(path: newPath, identity: identity, kind: kind, size: size, modifiedNs: modifiedNs,
                  changedNs: changedNs, linkCount: linkCount, mode: mode, fileFlags: fileFlags)
    }
}

public enum ProbeResult: Sendable, Equatable {
    case entry(FileEntry)
    case missing
    case inaccessible(errno: Int32)
}

/// Read-only access to filesystem metadata. Injected so the normalizer can be unit-tested with a fake.
/// Implementations must never write and never follow symlinks.
public protocol FileSystemProbe: Sendable {
    func stat(_ path: String) -> ProbeResult
    /// Names (not paths) of a directory's children.
    func contentsOfDirectory(_ path: String) throws -> [String]
}

/// The real filesystem, via lstat()/readdir().
public struct LocalFileSystemProbe: FileSystemProbe {
    public init() {}

    public func stat(_ path: String) -> ProbeResult {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else {
            let e = errno
            return (e == ENOENT || e == ENOTDIR) ? .missing : .inaccessible(errno: e)
        }
        let kind: ItemKind
        switch st.st_mode & S_IFMT {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
        return .entry(FileEntry(
            path: path,
            identity: FileIdentity(device: UInt64(UInt32(bitPattern: st.st_dev)), inode: UInt64(st.st_ino)),
            kind: kind, size: Int64(st.st_size),
            modifiedNs: ns(st.st_mtimespec), changedNs: ns(st.st_ctimespec),
            linkCount: UInt64(st.st_nlink), mode: UInt32(st.st_mode), fileFlags: st.st_flags))
    }

    public func contentsOfDirectory(_ path: String) throws -> [String] {
        guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(dir) }
        var names: [String] = []
        while let ent = readdir(dir) {
            let name = withUnsafeBytes(of: ent.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(ent.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }
}
