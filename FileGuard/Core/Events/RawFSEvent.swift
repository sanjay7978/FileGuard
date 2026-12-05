import Foundation

/// One event exactly as FSEvents delivered it. Nothing here is inferred.
public struct RawFSEvent: Sendable, Hashable {
    public let id: UInt64
    public let path: String
    public let flags: FSEventFlags
    /// Inode from extended data (FileEvents + UseExtendedData streams only).
    public let fileID: UInt64?

    public init(id: UInt64, path: String, flags: FSEventFlags, fileID: UInt64? = nil) {
        self.id = id
        self.path = path
        self.flags = flags
        self.fileID = fileID
    }
}

/// FSEvents event flags (values verified against the macOS SDK's FSEvents.h).
public struct FSEventFlags: OptionSet, Sendable, Hashable, CustomStringConvertible {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let mustScanSubDirs = FSEventFlags(rawValue: 0x0000_0001)
    public static let userDropped     = FSEventFlags(rawValue: 0x0000_0002)
    public static let kernelDropped   = FSEventFlags(rawValue: 0x0000_0004)
    public static let idsWrapped      = FSEventFlags(rawValue: 0x0000_0008)
    public static let historyDone     = FSEventFlags(rawValue: 0x0000_0010)
    public static let rootChanged     = FSEventFlags(rawValue: 0x0000_0020)
    public static let mount           = FSEventFlags(rawValue: 0x0000_0040)
    public static let unmount         = FSEventFlags(rawValue: 0x0000_0080)
    public static let created         = FSEventFlags(rawValue: 0x0000_0100)
    public static let removed         = FSEventFlags(rawValue: 0x0000_0200)
    public static let inodeMetaMod    = FSEventFlags(rawValue: 0x0000_0400)
    public static let renamed         = FSEventFlags(rawValue: 0x0000_0800)
    public static let modified        = FSEventFlags(rawValue: 0x0000_1000)
    public static let finderInfoMod   = FSEventFlags(rawValue: 0x0000_2000)
    public static let changeOwner     = FSEventFlags(rawValue: 0x0000_4000)
    public static let xattrMod        = FSEventFlags(rawValue: 0x0000_8000)
    public static let isFile          = FSEventFlags(rawValue: 0x0001_0000)
    public static let isDir           = FSEventFlags(rawValue: 0x0002_0000)
    public static let isSymlink       = FSEventFlags(rawValue: 0x0004_0000)
    public static let ownEvent        = FSEventFlags(rawValue: 0x0008_0000)
    public static let isHardlink      = FSEventFlags(rawValue: 0x0010_0000)
    public static let isLastHardlink  = FSEventFlags(rawValue: 0x0020_0000)
    public static let cloned          = FSEventFlags(rawValue: 0x0040_0000)

    /// Any of these means individual events were lost and a rescan is required.
    public static let lossMask: FSEventFlags = [.mustScanSubDirs, .userDropped, .kernelDropped, .idsWrapped]
    public static let metadataMask: FSEventFlags = [.inodeMetaMod, .finderInfoMod, .changeOwner, .xattrMod]

    private static let names: [(FSEventFlags, String)] = [
        (.mustScanSubDirs, "MustScanSubDirs"), (.userDropped, "UserDropped"), (.kernelDropped, "KernelDropped"),
        (.idsWrapped, "IdsWrapped"), (.historyDone, "HistoryDone"), (.rootChanged, "RootChanged"),
        (.mount, "Mount"), (.unmount, "Unmount"), (.created, "Created"), (.removed, "Removed"),
        (.inodeMetaMod, "InodeMetaMod"), (.renamed, "Renamed"), (.modified, "Modified"),
        (.finderInfoMod, "FinderInfoMod"), (.changeOwner, "ChangeOwner"), (.xattrMod, "XattrMod"),
        (.isFile, "IsFile"), (.isDir, "IsDir"), (.isSymlink, "IsSymlink"), (.ownEvent, "OwnEvent"),
        (.isHardlink, "IsHardlink"), (.isLastHardlink, "IsLastHardlink"), (.cloned, "Cloned"),
    ]

    public var description: String {
        let n = Self.names.filter { contains($0.0) }.map(\.1)
        return n.isEmpty ? "None" : n.joined(separator: "|")
    }
}
