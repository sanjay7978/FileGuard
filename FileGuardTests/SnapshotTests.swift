import Foundation
import Testing
@testable import FileGuardCore

func entry(_ path: String, ino: UInt64, kind: ItemKind = .file) -> FileEntry {
    FileEntry(path: path, identity: FileIdentity(device: 1, inode: ino), kind: kind, size: 1, modifiedNs: 1,
              changedNs: 1, linkCount: 1, mode: 0o644)
}

@Suite("SnapshotStore")
struct SnapshotStoreTests {
    func sample() -> SnapshotStore {
        SnapshotStore([entry("/r", ino: 1, kind: .directory), entry("/r/a", ino: 2, kind: .directory),
                       entry("/r/a/x", ino: 3), entry("/r/a/b", ino: 4, kind: .directory), entry("/r/a/b/y", ino: 5),
                       entry("/r/ab", ino: 6)])
    }

    @Test func subtreeIsExactNotPrefixBased() {
        let s = sample()
        #expect(Set(s.subtree("/r/a").map(\.path)) == ["/r/a", "/r/a/x", "/r/a/b", "/r/a/b/y"])   // excludes /r/ab
        #expect(s.subtree("/r/a/x").map(\.path) == ["/r/a/x"])
        #expect(s.subtree("/nope").isEmpty)
    }

    @Test func removeSubtreeUpdatesIndexes() {
        var s = sample()
        let removed = s.removeSubtree("/r/a")
        #expect(removed.count == 4 && s.count == 2)
        #expect(s.paths(withIdentity: FileIdentity(device: 1, inode: 3)).isEmpty)
        #expect(s.subtree("/r").map(\.path).sorted() == ["/r", "/r/ab"])
    }

    @Test func identityIndexTracksHardLinksAndReplacement() {
        var s = SnapshotStore([entry("/r/one", ino: 9), entry("/r/two", ino: 9)])
        #expect(s.paths(withIdentity: FileIdentity(device: 1, inode: 9)) == ["/r/one", "/r/two"])
        s.insert(entry("/r/two", ino: 10))   // same path, new identity
        #expect(s.paths(withIdentity: FileIdentity(device: 1, inode: 9)) == ["/r/one"])
        #expect(s.paths(withIdentity: FileIdentity(device: 1, inode: 10)) == ["/r/two"])
    }

    @Test func codableRoundTripRebuildsIndexes() throws {
        let s = sample()
        let decoded = try PropertyListDecoder().decode(SnapshotStore.self, from: PropertyListEncoder().encode(s))
        #expect(decoded.count == s.count)
        #expect(decoded.subtree("/r/a").count == 4)
        #expect(decoded.paths(withIdentity: FileIdentity(device: 1, inode: 5)) == ["/r/a/b/y"])
    }

    @Test func datalessFlag() {
        let e = FileEntry(path: "/r/cloud", identity: .init(device: 1, inode: 1), kind: .file, size: 0, modifiedNs: 0,
                          changedNs: 0, linkCount: 1, mode: 0, fileFlags: 0x4000_0000)
        #expect(e.isDataless)
        #expect(!entry("/r/x", ino: 2).isDataless)
    }
}

@Suite("ExclusionRules")
struct ExclusionRulesTests {
    @Test func defaultsCoverMacHousekeeping() {
        let r = ExclusionRules.default
        #expect(r.isExcluded(relativePath: ".DS_Store"))
        #expect(r.isExcluded(relativePath: "photos/.DS_Store"))
        #expect(r.isExcluded(relativePath: ".Spotlight-V100/Store-V2/x"))
        #expect(!r.isExcluded(relativePath: "notes.txt"))
        #expect(!r.isExcluded(relativePath: "."))
    }

    @Test func globsAndRelativePaths() {
        let r = ExclusionRules(namePatterns: ["*.swp", "build"], relativePaths: ["/vendor/"])
        #expect(r.isExcluded(relativePath: "src/.main.swift.swp"))
        #expect(r.isExcluded(relativePath: "app/build/out.o"))
        #expect(r.isExcluded(relativePath: "vendor"))
        #expect(r.isExcluded(relativePath: "vendor/lib/a.c"))
        #expect(!r.isExcluded(relativePath: "vendors/a.c"))          // prefix trap
        #expect(!r.isExcluded(relativePath: "builder/a.c"))
    }
}

@Suite("FSEventFlags & checkpoints")
struct FlagsAndCheckpointTests {
    @Test func flagValuesMatchSDKAndDescribe() {
        #expect(FSEventFlags.created.rawValue == 0x100)
        #expect(FSEventFlags.cloned.rawValue == 0x0040_0000)
        #expect(FSEventFlags([.mustScanSubDirs, .userDropped]).description == "MustScanSubDirs|UserDropped")
        #expect(FSEventFlags().description == "None")
        #expect(!FSEventFlags.kernelDropped.intersection(.lossMask).isEmpty)
    }

    @Test func checkpointUsabilityRequiresSameRootAndVolumeDatabase() {
        let cp = FolderCheckpoint(folderID: UUID(), rootPath: "/r", volumeUUID: "AAA", lastEventID: 10,
                                  savedAt: Date(), snapshot: SnapshotStore(), pending: [])
        #expect(cp.isUsable(rootPath: "/r", volumeUUID: "AAA"))
        #expect(!cp.isUsable(rootPath: "/r", volumeUUID: "BBB"))   // different FSEvents database
        #expect(!cp.isUsable(rootPath: "/other", volumeUUID: "AAA"))
        #expect(!cp.isUsable(rootPath: "/r", volumeUUID: nil))
        let zero = FolderCheckpoint(folderID: UUID(), rootPath: "/r", volumeUUID: "AAA", lastEventID: 0,
                                    savedAt: Date(), snapshot: SnapshotStore(), pending: [])
        #expect(!zero.isUsable(rootPath: "/r", volumeUUID: "AAA"))
    }
}
