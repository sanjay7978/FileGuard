import Foundation
import Testing
@testable import FileGuardCore

/// Deterministic, table-style tests of the normalizer against a fake filesystem (no FSEvents, no timing).
/// These port the Phase 0 PoC scenarios S01–S28 into repeatable unit tests.
@Suite("EventNormalizer")
struct EventNormalizerTests {
    static let root = "/Vol/Watched"
    let fs = FakeFileSystem(root: root)
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func p(_ r: String) -> String { Self.root + "/" + r }

    func makeNormalizer(grace: TimeInterval = 1, exclusions: ExclusionRules = .default) -> EventNormalizer {
        let scan = SnapshotScanner(probe: fs, exclusions: exclusions).scan(Self.root, root: Self.root)
        return EventNormalizer(folderID: UUID(), root: Self.root, snapshot: SnapshotStore(scan.entries), probe: fs,
                               exclusions: exclusions, grace: grace)
    }

    /// Process a batch, then flush pending removals after the grace period.
    func run(_ n: inout EventNormalizer, _ batch: [RawFSEvent]) -> [FileEvent] {
        let r = n.process(batch, now: t0)
        return r.events + n.finalizePending(now: t0.addingTimeInterval(5))
    }

    func only(_ events: [FileEvent], _ kind: FileEventKind) -> [FileEvent] { events.filter { $0.kind == kind } }

    // MARK: Basic operations

    @Test func createIsObserved() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.create(p("new.txt"))
        let ev = run(&n, [f.make(p("new.txt"), [.created, .isFile])])
        #expect(ev.count == 1)
        #expect(ev[0].kind == .created && ev[0].confidence == .observed && ev[0].path == "new.txt")
        #expect(ev[0].rawFlags == FSEventFlags([.created, .isFile]).rawValue)
        #expect(ev[0].sourceEventIDs.count == 1)
    }

    @Test func modifyObservedWithFlagInferredWithout() {
        fs.create(p("doc.txt"), size: 2)
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.write(p("doc.txt"), size: 5)
        var ev = run(&n, [f.make(p("doc.txt"), [.modified, .isFile])])
        #expect(ev.map(\.kind) == [.modified] && ev[0].confidence == .observed && ev[0].size == 5)
        fs.write(p("doc.txt"), size: 9)
        ev = run(&n, [f.make(p("doc.txt"), [.isFile])])
        #expect(ev.map(\.kind) == [.modified] && ev[0].confidence == .inferredHigh)
    }

    @Test func metadataChange() {
        fs.create(p("m.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.chmod(p("m.txt"), 0o600)
        let ev = run(&n, [f.make(p("m.txt"), [.inodeMetaMod, .isFile])])
        #expect(ev.map(\.kind) == [.metadataChanged] && ev[0].confidence == .observed)
    }

    @Test func renameInSameFolderIsInferredHigh() {
        let id = fs.create(p("old.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.rename(p("old.txt"), p("new.txt"))
        let ev = run(&n, [f.make(p("old.txt"), [.renamed, .isFile], fileID: id.inode), f.make(p("new.txt"), [.renamed, .isFile])])
        #expect(ev.count == 1)
        #expect(ev[0].kind == .renamed && ev[0].previousPath == "old.txt" && ev[0].path == "new.txt")
        #expect(ev[0].confidence == .inferredHigh && ev[0].identity == id)
        #expect(ev[0].sourceEventIDs.count == 2)
    }

    @Test func moveBetweenFolders() {
        fs.create(p("a.txt")); fs.mkdir(p("sub"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let id = fs.identity(p("a.txt"))!
        fs.rename(p("a.txt"), p("sub/a.txt"))
        let ev = run(&n, [f.make(p("a.txt"), .renamed, fileID: id.inode), f.make(p("sub/a.txt"), .renamed)])
        #expect(ev.map(\.kind) == [.moved] && ev[0].previousPath == "a.txt" && ev[0].path == "sub/a.txt")
    }

    @Test func specExampleRenameThenMoveAcrossBatches() {
        fs.mkdir(p("Desktop")); fs.mkdir(p("Documents")); fs.mkdir(p("Documents/College"))
        let id = fs.create(p("Desktop/Assignment.pdf"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.rename(p("Desktop/Assignment.pdf"), p("Desktop/DBMS_Assignment.pdf"))
        let e1 = run(&n, [f.make(p("Desktop/Assignment.pdf"), .renamed, fileID: id.inode), f.make(p("Desktop/DBMS_Assignment.pdf"), .renamed)])
        fs.rename(p("Desktop/DBMS_Assignment.pdf"), p("Documents/College/DBMS_Assignment.pdf"))
        let e2 = run(&n, [f.make(p("Desktop/DBMS_Assignment.pdf"), .renamed, fileID: id.inode),
                          f.make(p("Documents/College/DBMS_Assignment.pdf"), .renamed)])
        #expect(e1.map(\.kind) == [.renamed] && e2.map(\.kind) == [.moved])
        #expect(e1[0].identity == id && e2[0].identity == id)   // chain linked by identity
        #expect(e2[0].previousPath == "Desktop/DBMS_Assignment.pdf")
    }

    @Test func renameAndMoveInOneBatchNotesIntermediateName() {
        fs.mkdir(p("Desktop")); fs.mkdir(p("College"))
        let id = fs.create(p("Desktop/Assignment.pdf"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.rename(p("Desktop/Assignment.pdf"), p("College/DBMS.pdf"))
        let ev = run(&n, [f.make(p("Desktop/Assignment.pdf"), .renamed, fileID: id.inode),
                          f.make(p("Desktop/DBMS.pdf"), .renamed, fileID: id.inode),
                          f.make(p("College/DBMS.pdf"), .renamed)])
        #expect(ev.count == 1)
        #expect(ev[0].kind == .moved && ev[0].previousPath == "Desktop/Assignment.pdf" && ev[0].path == "College/DBMS.pdf")
        #expect(ev[0].notes.contains { $0.contains("intermediate name Desktop/DBMS.pdf") })
    }

    @Test func crossBatchMoveWithinGraceIsAMoveNotARemoval() {
        let id = fs.create(p("x.txt")); fs.mkdir(p("d"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.rename(p("x.txt"), p("d/x.txt"))
        let r1 = n.process([f.make(p("x.txt"), .renamed, fileID: id.inode)], now: t0)
        #expect(r1.events.isEmpty && n.pendingCount == 1)
        let r2 = n.process([f.make(p("d/x.txt"), .renamed)], now: t0.addingTimeInterval(0.5))
        #expect(r2.events.map(\.kind) == [.moved] && n.pendingCount == 0)
        #expect(r2.events[0].notes.contains { $0.contains("earlier batch") })
    }

    // MARK: Removal semantics (never "permanently deleted")

    @Test func unlinkBecomesRemovedAfterGraceWithHonestNote() {
        fs.create(p("gone.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.remove(p("gone.txt"))
        let r = n.process([f.make(p("gone.txt"), [.removed, .isFile], fileID: 999)], now: t0)
        #expect(r.events.isEmpty)                                         // still in grace period
        #expect(n.finalizePending(now: t0.addingTimeInterval(0.5)).isEmpty)
        let ev = n.finalizePending(now: t0.addingTimeInterval(1.5))
        #expect(ev.map(\.kind) == [.removed] && ev[0].confidence == .observed)
        #expect(ev[0].notes[0].contains("not proof the data is unrecoverable"))
        #expect(!ev.flatMap(\.notes).joined().lowercased().contains("permanently deleted"))
    }

    @Test func moveOutOfScopeMentionsTrashNotDeletion() {
        fs.create(p("leaving.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.remove(p("leaving.txt"))   // from our point of view it vanished via rename
        let ev = run(&n, [f.make(p("leaving.txt"), .renamed, fileID: 5)])
        #expect(ev.map(\.kind) == [.removed])
        #expect(ev[0].notes[0].contains("Trash"))
    }

    @Test func moveIntoScopeIsInferredLow() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.create(p("arriving.txt"))
        let ev = run(&n, [f.make(p("arriving.txt"), .renamed)])
        #expect(ev.map(\.kind) == [.movedIntoScope] && ev[0].confidence == .inferredLow)
    }

    @Test func itemThatComesBackIsNotReportedRemoved() {
        fs.create(p("flicker.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let id = fs.identity(p("flicker.txt"))!
        fs.rename(p("flicker.txt"), p("tmpname"))
        _ = n.process([f.make(p("flicker.txt"), .renamed, fileID: id.inode)], now: t0)
        fs.rename(p("tmpname"), p("flicker.txt"))   // back before grace expired, no event seen for it
        #expect(n.finalizePending(now: t0.addingTimeInterval(2)).isEmpty)
        #expect(n.snapshot[p("flicker.txt")] != nil)
    }

    // MARK: Atomic saves, copies, links

    @Test func atomicSaveViaTempFileIsReplaced() {
        let oldID = fs.create(p("report.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let tmpID = fs.create(p(".report.tmp"))
        fs.rename(p(".report.tmp"), p("report.txt"))
        let ev = run(&n, [f.make(p(".report.tmp"), [.created, .renamed], fileID: tmpID.inode),
                          f.make(p("report.txt"), .renamed, fileID: tmpID.inode)])
        #expect(ev.map(\.kind) == [.replaced])
        #expect(ev[0].path == "report.txt" && ev[0].previousPath == ".report.tmp")
        #expect(ev[0].identity == tmpID && ev[0].identity != oldID)
        #expect(!ev.contains { $0.kind == .removed })
    }

    @Test func replacedWithoutKnownSource() {
        fs.create(p("r.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.remove(p("r.txt")); fs.create(p("r.txt"))
        let ev = run(&n, [f.make(p("r.txt"), [.removed, .created])])
        #expect(ev.map(\.kind) == [.replaced] && ev[0].previousPath == nil)
    }

    @Test func cloneFlagIsNoted() {
        fs.create(p("src.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.create(p("clone.txt"))
        let ev = run(&n, [f.make(p("clone.txt"), [.created, .cloned])])
        #expect(ev.map(\.kind) == [.created] && ev[0].notes.contains { $0.contains("APFS clone") })
    }

    @Test func hardLinkDetectedEvenWhenOriginalNotTouched() {
        fs.create(p("orig.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.link(p("orig.txt"), p("link.txt"))
        let ev = run(&n, [f.make(p("link.txt"), [.created, .isHardlink])])
        #expect(ev.map(\.kind) == [.hardLinkCreated] && ev[0].previousPath == "orig.txt")
    }

    // MARK: Directories

    @Test func folderRenameIsOneEventWithImpliedChildren() {
        fs.mkdir(p("proj")); fs.create(p("proj/x.txt")); fs.mkdir(p("proj/y")); fs.create(p("proj/y/z.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let id = fs.identity(p("proj"))!
        fs.rename(p("proj"), p("proj-2026"))
        let ev = run(&n, [f.make(p("proj"), [.renamed, .isDir], fileID: id.inode), f.make(p("proj-2026"), [.renamed, .isDir])])
        #expect(ev.count == 1 && ev[0].kind == .renamed && ev[0].path == "proj-2026")
        #expect(ev[0].notes.contains { $0.contains("3 item(s) inside moved") })
        #expect(n.snapshot[p("proj-2026/y/z.txt")] != nil && n.snapshot[p("proj/y/z.txt")] == nil)
    }

    @Test func folderDeleteIsOneRemovalWithCount() {
        fs.mkdir(p("trash-me")); for i in 1...3 { fs.create(p("trash-me/f\(i)")) }
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.remove(p("trash-me"))
        let ev = run(&n, (1...3).map { f.make(p("trash-me/f\($0)"), .removed, fileID: 1) } + [f.make(p("trash-me"), [.removed, .isDir], fileID: 1)])
        #expect(ev.map(\.kind) == [.removed] && ev[0].path == "trash-me")
        #expect(ev[0].notes.contains { $0.contains("3 item(s) inside it are also gone") })
    }

    @Test func newFolderWithContentsAggregatesChildren() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.mkdir(p("arrived")); fs.create(p("arrived/a")); fs.create(p("arrived/b"))
        let ev = run(&n, [f.make(p("arrived"), [.renamed, .isDir])])
        #expect(ev.map(\.kind) == [.movedIntoScope, .movedIntoScope, .movedIntoScope])   // every item gets a record
        #expect(Set(ev.map(\.path)) == ["arrived", "arrived/a", "arrived/b"])
        #expect(ev.allSatisfy { $0.confidence == .inferredLow })
        #expect(n.snapshot.count == 4)   // root + dir + 2 files
    }

    @Test func newFolderContentsScannedBeforeTheirEventsAreNotDuplicated() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.mkdir(p("burst")); fs.create(p("burst/1")); fs.create(p("burst/2"))
        // Folder event arrives first; the files are already there but their events come in the next batch.
        let e1 = run(&n, [f.make(p("burst"), [.created, .isDir])])
        #expect(e1.map(\.kind) == [.created, .created, .created])
        #expect(e1.filter { $0.path != "burst" }.allSatisfy { $0.confidence == .inferredHigh })
        let e2 = run(&n, [f.make(p("burst/1"), .created), f.make(p("burst/2"), .created)])
        #expect(e2.isEmpty)
    }

    // MARK: Names

    @Test func caseOnlyRename() {
        let id = fs.create(p("readme.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.rename(p("readme.txt"), p("README.txt"))
        let ev = run(&n, [f.make(p("readme.txt"), .renamed, fileID: id.inode), f.make(p("README.txt"), .renamed)])
        #expect(ev.map(\.kind) == [.renamed] && ev[0].previousPath == "readme.txt" && ev[0].path == "README.txt")
    }

    @Test func unicodeNFDAndNFCAreTheSameName() {
        let nfd = "Re\u{0301}sume\u{0301}.txt", nfc = "R\u{00E9}sum\u{00E9}.txt"
        fs.create(p(nfd))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.write(p(nfd), size: 50)
        let ev = run(&n, [f.make(p(nfc), .modified)])          // event spelled differently
        #expect(ev.map(\.kind) == [.modified])
        fs.rename(p(nfd), p("日本語 📄.txt"))
        let ev2 = run(&n, [f.make(p(nfc), .renamed, fileID: fs.identity(p("日本語 📄.txt"))!.inode), f.make(p("日本語 📄.txt"), .renamed)])
        #expect(ev2.map(\.kind) == [.renamed] && ev2[0].path == "日本語 📄.txt")
    }

    @Test func sameNameDifferentFoldersStayDistinct() {
        fs.mkdir(p("a")); fs.mkdir(p("b"))
        let idA = fs.create(p("a/report.txt")); let idB = fs.create(p("b/report.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.remove(p("a/report.txt"))
        let e1 = run(&n, [f.make(p("a/report.txt"), .removed, fileID: idA.inode)])
        fs.rename(p("b/report.txt"), p("a/report.txt"))
        let e2 = run(&n, [f.make(p("b/report.txt"), .renamed, fileID: idB.inode), f.make(p("a/report.txt"), .renamed)])
        #expect(e1.first?.kind == .removed && e1.first?.identity == idA)
        #expect(e2.first?.kind == .moved && e2.first?.identity == idB && e2.first?.previousPath == "b/report.txt")
    }

    // MARK: Robustness

    @Test func duplicateEventsAndReprocessingAreIdempotent() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        fs.create(p("dup.txt"))
        let e = f.make(p("dup.txt"), .created)
        let ev = run(&n, [e, e, f.make(p("dup.txt"), [.created, .modified])])
        #expect(ev.count == 1)
        #expect(run(&n, [e]).isEmpty)   // same batch again: state unchanged ⇒ nothing new
    }

    @Test func transientCreateRemove() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let ev = run(&n, [f.make(p("blip.tmp"), [.created, .removed], fileID: 77)])
        #expect(ev.map(\.kind) == [.transient] && ev[0].confidence == .observed)
    }

    @Test func createThenRenameBeforeInspection() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let id = fs.create(p("final.txt"))
        let ev = run(&n, [f.make(p("draft.txt"), [.created, .renamed], fileID: id.inode), f.make(p("final.txt"), .renamed)])
        #expect(ev.map(\.kind) == [.created] && ev[0].previousPath == "draft.txt" && ev[0].path == "final.txt")
    }

    @Test func exclusionsAreIgnoredAndNotScanned() {
        fs.mkdir(p("node_modules")); fs.create(p("node_modules/pkg.js")); fs.create(p(".DS_Store"))
        let rules = ExclusionRules(namePatterns: [".DS_Store"], relativePaths: ["node_modules"])
        var n = makeNormalizer(exclusions: rules); var f = EventFactory(fs: fs)
        #expect(n.snapshot[p("node_modules/pkg.js")] == nil && n.snapshot[p(".DS_Store")] == nil)
        fs.write(p(".DS_Store"), size: 9); fs.create(p("node_modules/new.js"))
        let ev = run(&n, [f.make(p(".DS_Store"), .modified), f.make(p("node_modules/new.js"), .created)])
        #expect(ev.isEmpty)
    }

    @Test func symlinksRecordedButNotFollowed() {
        fs.symlink(p("to-etc"))
        let n = makeNormalizer()
        #expect(n.snapshot[p("to-etc")]?.kind == .symlink)
        #expect(n.snapshot.entries.keys.allSatisfy { !$0.hasPrefix(p("to-etc/")) })
    }

    // MARK: Gaps and special flags

    @Test func droppedEventsTriggerRescanWithInferredResults() {
        fs.create(p("a.txt")); fs.create(p("c.txt")); fs.create(p("d.txt"))
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        // Changes whose individual events were lost:
        fs.write(p("a.txt"), size: 99); fs.create(p("b.txt")); fs.rename(p("c.txt"), p("c2.txt")); fs.remove(p("d.txt"))
        let r = n.process([f.make(Self.root, [.mustScanSubDirs, .userDropped])], now: t0)
        let ev = r.events + n.finalizePending(now: t0.addingTimeInterval(5))
        #expect(r.gaps.count == 1 && r.gaps[0].reason == .eventsDropped)
        #expect(r.gaps[0].reconciledChanges == 3)   // removal is still pending at that point
        #expect(Set(ev.map(\.kind)) == [.modified, .created, .renamed, .removed])
        #expect(ev.filter { $0.kind != .removed }.allSatisfy { $0.confidence != .observed })
        #expect(ev.allSatisfy { $0.notes.contains { $0.contains("rescan") } })
    }

    @Test func rootChangedAndHistoryDoneAreSurfaced() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let r = n.process([f.make(Self.root, .rootChanged), f.make("", .historyDone)], now: t0)
        #expect(r.rootChanged && r.historyDone && r.events.isEmpty)
    }

    @Test func unreadableFolderIsAGapNotARemoval() {
        fs.mkdir(p("secret")); fs.create(p("secret/inner.txt"))
        var n = makeNormalizer()
        fs.setUnreadable(p("secret"), true)
        let r = n.rescan(now: t0)
        let ev = r.events + n.finalizePending(now: t0.addingTimeInterval(5))
        #expect(!ev.contains { $0.kind == .removed })
        #expect(r.gaps.contains { $0.reason == .inaccessibleItems })
        #expect(n.snapshot[p("secret/inner.txt")] != nil)   // previous knowledge kept
    }

    @Test func rebaselineCountsDifferencesWithoutEvents() {
        fs.create(p("a")); fs.create(p("b"))
        var n = makeNormalizer()
        fs.create(p("c")); fs.remove(p("a")); fs.write(p("b"), size: 42)
        let (diff, _) = n.rebaseline(now: t0)
        #expect(diff == 3)
        #expect(n.snapshot[p("c")] != nil && n.snapshot[p("a")] == nil && n.pendingCount == 0)
    }

    @Test func eventsOutsideRootAreIgnored() {
        var n = makeNormalizer(); var f = EventFactory(fs: fs)
        let ev = run(&n, [f.make("/Vol/Other/x.txt", .created), f.make("/Vol/WatchedSibling/y", .created)])
        #expect(ev.isEmpty)
    }
}
