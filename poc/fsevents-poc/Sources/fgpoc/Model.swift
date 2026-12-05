import Foundation

// MARK: - Raw FSEvents data

/// One event exactly as FSEvents delivered it. Nothing here is inferred.
struct RawEvent: Sendable {
    let id: UInt64
    let path: String
    let flags: UInt32
    /// Inode number from extended data (only present with FileEvents + UseExtendedData).
    let fileID: UInt64?
}

/// Event flag bits, copied from FSEvents.h (verified against the installed SDK header).
enum Flag {
    static let mustScanSubDirs: UInt32 = 0x0000_0001
    static let userDropped: UInt32     = 0x0000_0002
    static let kernelDropped: UInt32   = 0x0000_0004
    static let idsWrapped: UInt32      = 0x0000_0008
    static let historyDone: UInt32     = 0x0000_0010
    static let rootChanged: UInt32     = 0x0000_0020
    static let mount: UInt32           = 0x0000_0040
    static let unmount: UInt32         = 0x0000_0080
    static let created: UInt32         = 0x0000_0100
    static let removed: UInt32         = 0x0000_0200
    static let inodeMetaMod: UInt32    = 0x0000_0400
    static let renamed: UInt32         = 0x0000_0800
    static let modified: UInt32        = 0x0000_1000
    static let finderInfoMod: UInt32   = 0x0000_2000
    static let changeOwner: UInt32     = 0x0000_4000
    static let xattrMod: UInt32        = 0x0000_8000
    static let isFile: UInt32          = 0x0001_0000
    static let isDir: UInt32           = 0x0002_0000
    static let isSymlink: UInt32       = 0x0004_0000
    static let ownEvent: UInt32        = 0x0008_0000
    static let isHardlink: UInt32      = 0x0010_0000
    static let isLastHardlink: UInt32  = 0x0020_0000
    static let cloned: UInt32          = 0x0040_0000

    static let gapMask = mustScanSubDirs | userDropped | kernelDropped | rootChanged | idsWrapped
    static let metaMask = inodeMetaMod | finderInfoMod | changeOwner | xattrMod

    static let names: [(UInt32, String)] = [
        (mustScanSubDirs, "MustScanSubDirs"), (userDropped, "UserDropped"), (kernelDropped, "KernelDropped"),
        (idsWrapped, "IdsWrapped"), (historyDone, "HistoryDone"), (rootChanged, "RootChanged"),
        (mount, "Mount"), (unmount, "Unmount"), (created, "Created"), (removed, "Removed"),
        (inodeMetaMod, "InodeMetaMod"), (renamed, "Renamed"), (modified, "Modified"),
        (finderInfoMod, "FinderInfoMod"), (changeOwner, "ChangeOwner"), (xattrMod, "XattrMod"),
        (isFile, "IsFile"), (isDir, "IsDir"), (isSymlink, "IsSymlink"), (ownEvent, "OwnEvent"),
        (isHardlink, "IsHardlink"), (isLastHardlink, "IsLastHardlink"), (cloned, "Cloned"),
    ]

    static func describe(_ f: UInt32) -> String {
        names.filter { f & $0.0 != 0 }.map(\.1).joined(separator: "|")
    }
}

// MARK: - Filesystem state

enum ItemKind: String, Codable, Sendable { case file, dir, symlink, other }

/// (device, inode) — the identity APFS gives an item while it exists.
struct FileKey: Hashable, Codable, Sendable, CustomStringConvertible {
    let dev: UInt64
    let ino: UInt64
    var description: String { "\(dev):\(ino)" }
}

/// Metadata captured with lstat() — never follows symlinks, never reads contents.
struct FileEntry: Codable, Sendable {
    let path: String
    let key: FileKey
    let kind: ItemKind
    let size: Int64
    let mtimeNs: Int64
    let ctimeNs: Int64
    let nlink: UInt64
    let mode: UInt32
}

enum StatResult {
    case entry(FileEntry)
    case missing
    case inaccessible(Int32)
}

func lstatEntry(_ path: String) -> StatResult {
    var st = stat()
    guard lstat(path, &st) == 0 else {
        return errno == ENOENT || errno == ENOTDIR ? .missing : .inaccessible(errno)
    }
    let kind: ItemKind
    switch st.st_mode & S_IFMT {
    case S_IFREG: kind = .file
    case S_IFDIR: kind = .dir
    case S_IFLNK: kind = .symlink
    default: kind = .other
    }
    func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
    return .entry(FileEntry(
        path: path,
        key: FileKey(dev: UInt64(bitPattern: Int64(st.st_dev)), ino: UInt64(st.st_ino)),
        kind: kind, size: Int64(st.st_size),
        mtimeNs: ns(st.st_mtimespec), ctimeNs: ns(st.st_ctimespec),
        nlink: UInt64(st.st_nlink), mode: UInt32(st.st_mode)))
}

// MARK: - Normalized output

enum EventKind: String, Codable, Sendable {
    case created, modified, metadataChanged = "metadata-changed", renamed, moved
    case replaced            // same path, new identity (atomic save / overwrite)
    case hardLinkCreated = "hardlink-created"
    case removed             // gone from its path; fate described in notes
    case movedIntoScope = "moved-into-scope"
    case transient           // created and gone again before we could stat it
    case monitoringGap = "monitoring-gap"
    case historyDone = "history-replayed"
    case volumeEvent = "volume-event"
}

/// How sure we are. Observed = FSEvents flag + current state agree. Inferred = reasoning from identity/state.
enum Confidence: String, Codable, Sendable {
    case observed
    case inferredHigh = "inferred-high"
    case inferredLow = "inferred-low"
    case unknown
}

struct NormalizedEvent: Codable, Sendable {
    let kind: EventKind
    let confidence: Confidence
    let path: String            // relative to monitored root
    let previousPath: String?   // relative, when known
    let itemKind: ItemKind?
    let key: FileKey?
    let evidenceIDs: [UInt64]   // raw FSEvents IDs this conclusion is based on
    var notes: [String]
    var observedAt: Date = Date()
}
