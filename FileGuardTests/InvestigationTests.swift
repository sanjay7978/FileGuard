import Foundation
import Testing
@testable import FileGuardCore

/// Phase 5: evidence-based reconstruction against an in-memory database and a fake filesystem.
@Suite("InvestigationEngine")
struct InvestigationTests {
    static let root = "/W"
    let folder = MonitoredFolder(id: UUID(), displayName: "W", path: root, addedAt: Date(timeIntervalSince1970: 0), origin: .live)
    let other = MonitoredFolder(id: UUID(), displayName: "Other", path: "/O", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
    let t0 = Date(timeIntervalSince1970: 1_900_000_000)
    let fs = FakeFileSystem(root: root)

    func db() async throws -> FileGuardDatabase {
        let d = try FileGuardDatabase.inMemory()
        try await d.upsertFolder(folder)
        try await d.upsertFolder(other)
        return d
    }

    func engine(_ d: FileGuardDatabase, monitored: Bool = true) -> InvestigationEngine {
        let f = folder
        return InvestigationEngine(database: d, probe: fs,
                                   folderRoot: { [monitored] id in monitored && id == f.id ? Self.root : nil },
                                   folderName: { $0 == f.id ? "W" : "Other" })
    }

    func ev(_ kind: FileEventKind, _ path: String, prev: String? = nil, id: FileIdentity?, at s: Double,
            conf: Confidence = .observed, flags: FSEventFlags? = nil, item: ItemKind = .file, size: Int64? = 100,
            folder f: MonitoredFolder? = nil, notes: [String] = []) -> FileEvent {
        FileEvent(folderID: (f ?? folder).id, kind: kind, confidence: conf, path: path, previousPath: prev, itemKind: item,
                  identity: id, observedAt: t0.addingTimeInterval(s), sourceEventIDs: [UInt64(1000 + s)], notes: notes,
                  origin: .live, rawFlags: flags?.rawValue, size: size)
    }

    func investigate(_ d: FileGuardDatabase, name: String, monitored: Bool = true) async throws -> Investigation {
        let hit = try #require(try await d.searchFiles(FileSearchQuery(text: name)).first)
        return try #require(try await engine(d, monitored: monitored).investigate(recordID: hit.record.id, now: t0.addingTimeInterval(10_000)))
    }

    // MARK: The spec example

    @Test func specExampleIsReconstructedAndVerified() async throws {
        let d = try await db()
        fs.mkdir("/W/Documents"); fs.mkdir("/W/Documents/College")
        let id = fs.create("/W/Documents/College/DBMS_Assignment.pdf")
        try await d.append([ev(.created, "Desktop/Assignment.pdf", id: id, at: 0),
                            ev(.renamed, "Desktop/DBMS_Assignment.pdf", prev: "Desktop/Assignment.pdf", id: id, at: 60, conf: .inferredHigh),
                            ev(.moved, "Documents/College/DBMS_Assignment.pdf", prev: "Desktop/DBMS_Assignment.pdf", id: id, at: 120, conf: .inferredHigh)])
        let inv = try await investigate(d, name: "Assignment.pdf")
        #expect(inv.steps.map(\.kind) == [.event(.created), .event(.renamed), .event(.moved)])
        #expect(inv.names == ["Assignment.pdf", "DBMS_Assignment.pdf"])
        #expect(inv.locations.map(\.path) == ["Desktop/Assignment.pdf", "Desktop/DBMS_Assignment.pdf", "Documents/College/DBMS_Assignment.pdf"])
        #expect(inv.verdict == .verifiedPresent(path: "Documents/College/DBMS_Assignment.pdf"))
        #expect(inv.verdict.revealablePath == "Documents/College/DBMS_Assignment.pdf")
        #expect(inv.steps.allSatisfy { !$0.evidence.eventIDs.isEmpty && !$0.evidence.fsEventIDs.isEmpty })   // every step cites evidence
        #expect(inv.summary.contains("renamed 1 time and moved 1 time"))
        #expect(inv.summary.contains("checked on disk just now"))
        #expect(inv.findings.contains { $0.topic == .inferredSteps && $0.severity == .info })
        #expect(!inv.isUncertain)
    }

    // MARK: Ambiguous cases from the spec

    @Test func identicalNamesAreNeverMerged() async throws {
        let d = try await db()
        let a = fs.create("/W/a/report.txt"), b = fs.create("/W/b/report.txt")
        try await d.append([ev(.created, "a/report.txt", id: a, at: 0), ev(.created, "b/report.txt", id: b, at: 5)])
        let inv = try await investigate(d, name: "report.txt")
        #expect(inv.steps.count == 1)                                          // only its own history
        let same = inv.related.filter { $0.relation == .sameName }
        #expect(same.count == 1 && same[0].record.identity != inv.record.identity)
        #expect(inv.findings.contains { $0.topic == .sameName })
        #expect(inv.verdict.isVerifiedOnDisk)
    }

    @Test func atomicReplacementKeepsHistoryByPathAndExplainsIt() async throws {
        let d = try await db()
        let tmp = fs.create("/W/report.docx")   // the current content on disk is the temp file's identity
        let old = FileIdentity(device: 1, inode: 9_999)
        try await d.append([ev(.created, "report.docx", id: old, at: 0),
                            ev(.created, ".~report.tmp", id: tmp, at: 50),
                            ev(.replaced, "report.docx", prev: ".~report.tmp", id: tmp, at: 51, conf: .inferredHigh)])
        let inv = try await investigate(d, name: "report.docx")
        #expect(inv.steps.map(\.kind) == [.event(.created), .event(.replaced)])
        #expect(inv.findings.contains { $0.topic == .atomicSave })
        #expect(inv.related.contains { $0.relation == .mergedTemporary && $0.record.currentName == ".~report.tmp" })
        #expect(inv.verdict == .verifiedPresent(path: "report.docx"))           // identity followed to the new content
    }

    @Test func directoryRenameIsExplainedByTheFolderEvent() async throws {
        let d = try await db()
        let dirID = fs.mkdir("/W/proj-2026")
        let fileID = fs.create("/W/proj-2026/src/main.swift")
        try await d.append([ev(.created, "proj", id: dirID, at: 0, item: .directory),
                            ev(.created, "proj/src/main.swift", id: fileID, at: 1)])
        let folderMove = ev(.renamed, "proj-2026", prev: "proj", id: dirID, at: 100, conf: .inferredHigh, item: .directory)
        try await d.append([folderMove])
        let inv = try await investigate(d, name: "main.swift")
        #expect(inv.steps.count == 2)
        let step = try #require(inv.steps.last)
        #expect(step.kind == .movedWithFolder(folderFrom: "proj", folderTo: "proj-2026"))
        #expect(step.fromPath == "proj/src/main.swift" && step.toPath == "proj-2026/src/main.swift")
        #expect(step.evidence.eventIDs == [folderMove.id])                      // cites the FOLDER's event
        #expect(inv.verdict == .verifiedPresent(path: "proj-2026/src/main.swift"))
    }

    @Test func pathChangeWithoutSurvivingEvidenceIsNotInvented() async throws {
        let d = try await db()
        try await d.append([ev(.created, "old/x.txt", id: FileIdentity(device: 1, inode: 7), at: 0)])
        let id = try #require(try await d.searchFiles(FileSearchQuery(text: "x.txt")).first?.record.id)
        // Simulate history lost to retention: a path is known, but no event explains it.
        try await d._execute("INSERT INTO record_paths(record_id, path, name, first_seen_at, last_seen_at) VALUES (\(id), 'new/x.txt', 'x.txt', \(t0.timeIntervalSince1970 + 500), \(t0.timeIntervalSince1970 + 500))")
        let inv = try #require(try await engine(d).investigate(recordID: id, now: t0.addingTimeInterval(1_000)))
        #expect(inv.steps.count == 1)                                          // nothing fabricated
        #expect(inv.findings.contains { $0.topic == .retention && $0.detail.contains("new/x.txt") })
    }

    @Test func reusedIdentifierIsFlaggedAndNotMerged() async throws {
        let d = try await db()
        let reused = FileIdentity(device: 1, inode: 42)
        try await d.append([ev(.created, "first.txt", id: reused, at: 0), ev(.removed, "first.txt", id: reused, at: 10, flags: [.removed]),
                            ev(.created, "second.txt", id: reused, at: 500)])
        let inv = try await investigate(d, name: "second.txt", monitored: false)
        let r = try #require(inv.related.first { $0.relation == .reusedIdentity })
        #expect(r.record.currentName == "first.txt")
        #expect(inv.steps.count == 1)
        #expect(inv.findings.contains { $0.topic == .identityReused })
        #expect(inv.overallConfidence >= .inferredLow && inv.isUncertain)
    }

    @Test func fileThatLeftAndCameBackIsProbablyTheSameButKeptSeparate() async throws {
        let d = try await db()
        let id = FileIdentity(device: 1, inode: 77)
        try await d.append([ev(.created, "thesis.pdf", id: id, at: 0), ev(.removed, "thesis.pdf", id: id, at: 10, flags: [.renamed]),
                            ev(.movedIntoScope, "thesis.pdf", id: id, at: 300, conf: .inferredLow)])
        let inv = try await investigate(d, name: "thesis.pdf", monitored: false)
        #expect(inv.related.contains { $0.relation == .probablySameFileReturning && $0.confidence == .inferredLow })
        #expect(inv.findings.contains { $0.title == "It may have left and come back" })
    }

    @Test func hardLinksAreReportedAsAmbiguous() async throws {
        let d = try await db()
        let id = fs.create("/W/orig.txt")
        fs.link("/W/orig.txt", "/W/alias.txt")
        try await d.append([ev(.created, "orig.txt", id: id, at: 0), ev(.hardLinkCreated, "alias.txt", prev: "orig.txt", id: id, at: 5)])
        let inv = try await investigate(d, name: "orig.txt")
        #expect(inv.related.contains { $0.relation == .hardLink })
        #expect(inv.findings.contains { $0.topic == .hardLink && $0.severity == .uncertain })
    }

    // MARK: Leaving the folder is not deletion

    @Test func leavingTheFolderIsNotCalledDeletion() async throws {
        let d = try await db()
        let id = FileIdentity(device: 1, inode: 5)
        try await d.append([ev(.created, "draft.txt", id: id, at: 0), ev(.removed, "draft.txt", id: id, at: 30, flags: [.renamed, .isFile])])
        let inv = try await investigate(d, name: "draft.txt")
        #expect(inv.verdict == .leftMonitoredFolder(lastPath: "draft.txt", at: t0.addingTimeInterval(30)))
        #expect(inv.verdict.revealablePath == nil)                              // nothing to reveal
        #expect(inv.findings.contains { $0.topic == .fateUnknown && $0.detail.contains("not proof it was deleted") })
        let text = ([inv.summary, inv.verdict.headline] + inv.findings.map(\.title)).joined(separator: " ").lowercased()
        #expect(!text.contains("was deleted") && !text.contains("permanently"))
    }

    @Test func unlinkedSaysNotProofOfLoss() async throws {
        let d = try await db()
        let id = FileIdentity(device: 1, inode: 6)
        try await d.append([ev(.created, "gone.txt", id: id, at: 0), ev(.removed, "gone.txt", id: id, at: 30, flags: [.removed])])
        let inv = try await investigate(d, name: "gone.txt")
        #expect(inv.verdict == .unlinked(lastPath: "gone.txt", at: t0.addingTimeInterval(30)))
        #expect(inv.summary.contains("not proof the data is gone"))
    }

    // MARK: Moves between folders and across volumes

    @Test func moveBetweenMonitoredFoldersIsLinkedByIdentity() async throws {
        let d = try await db()
        let id = FileIdentity(device: 1, inode: 88)
        try await d.append([ev(.created, "photo.heic", id: id, at: 0), ev(.removed, "photo.heic", id: id, at: 60, flags: [.renamed]),
                            ev(.movedIntoScope, "Album/photo.heic", id: id, at: 61, conf: .inferredLow, folder: other)])
        let left = try #require(try await d.searchFiles(FileSearchQuery(text: "photo.heic")).first { $0.record.status == .removed })
        let inv = try #require(try await engine(d, monitored: false).investigate(recordID: left.record.id, now: t0.addingTimeInterval(1_000)))
        let gone = try #require(inv.related.first { $0.relation == .continuedInAnotherFolder })
        #expect(gone.record.folderID == other.id && gone.confidence == .inferredHigh)
        let arrivedID = gone.record.id
        let back = try #require(try await engine(d, monitored: false).investigate(recordID: arrivedID, now: t0.addingTimeInterval(1_000)))
        #expect(back.related.contains { $0.relation == .cameFromAnotherFolder })
    }

    @Test func moveAcrossVolumesIsOnlyAPossibleMatch() async throws {
        let d = try await db()
        try await d.append([ev(.created, "big.mov", id: FileIdentity(device: 1, inode: 3), at: 0, size: 5_000),
                            ev(.removed, "big.mov", id: FileIdentity(device: 1, inode: 3), at: 100, flags: [.removed], size: 5_000),
                            ev(.created, "big.mov", id: FileIdentity(device: 2, inode: 3), at: 130, size: 5_000, folder: other),   // other disk
                            ev(.created, "elsewhere/big.mov", id: FileIdentity(device: 2, inode: 4), at: 140, size: 1, folder: other)])   // wrong size
        let hits = try await d.searchFiles(FileSearchQuery(text: "big.mov"))
        let removed = try #require(hits.first { $0.record.status == .removed && $0.record.folderID == folder.id })
        let inv = try #require(try await engine(d, monitored: false).investigate(recordID: removed.record.id, now: t0.addingTimeInterval(1_000)))
        let candidates = inv.related.filter { $0.relation == .possibleContinuation }
        #expect(candidates.count == 1)
        #expect(candidates[0].confidence == .inferredLow && candidates[0].reason.contains("Not confirmed"))
        #expect(candidates[0].record.identity?.device == 2 && candidates[0].record.size == 5_000)
        #expect(inv.steps.count == 2)                                          // the candidate's history is NOT appended
    }

    // MARK: Location verification

    @Test func locationOutcomes() async throws {
        let d = try await db()
        let moved = FileIdentity(device: 1, inode: 0)
        // 1. different item now at the path
        let newID = fs.create("/W/swapped.txt")
        try await d.append([ev(.created, "swapped.txt", id: FileIdentity(device: 1, inode: 123_456), at: 0)])
        #expect(try await investigate(d, name: "swapped.txt").verdict == .differentItemAtPath(path: "swapped.txt"))
        _ = newID
        // 2. not there, but the snapshot knows where the same identity is now (verified on disk)
        let realID = fs.create("/W/elsewhere/notes.md")
        try await d.append([ev(.created, "notes.md", id: realID, at: 1)])
        try await d.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 1, savedAt: t0,
                                                    pending: [], snapshot: .full([FileEntry(path: "/W/elsewhere/notes.md", identity: realID, kind: .file, size: 1, modifiedNs: 1, changedNs: 1, linkCount: 1, mode: 0)])))
        #expect(try await investigate(d, name: "notes.md").verdict == .foundElsewhere(path: "elsewhere/notes.md"))
        // 3. not there and not found
        try await d.append([ev(.created, "vanished.txt", id: FileIdentity(device: 1, inode: 31_337), at: 2)])
        let v = try await investigate(d, name: "vanished.txt")
        #expect(v.verdict == .notAtLastKnownPath(path: "vanished.txt") && v.findings.contains { $0.topic == .locationCheck })
        // 4. folder not monitored: never claims verification
        let u = try await investigate(d, name: "notes.md", monitored: false)
        if case .unverified = u.verdict {} else { Issue.record("expected unverified, got \(u.verdict)") }
        #expect(u.verdict.revealablePath == nil)
        _ = moved
    }

    // MARK: Honest edges

    @Test func historyThatStartsMidLifeSaysSo() async throws {
        let d = try await db()
        let id = fs.create("/W/old.log")
        try await d.append([ev(.modified, "old.log", id: id, at: 0), ev(.modified, "old.log", id: id, at: 9)])
        let inv = try await investigate(d, name: "old.log")
        #expect(inv.steps.count == 2)
        #expect(inv.findings.contains { $0.topic == .historyStart })
        #expect(inv.summary.contains("earlier history is unknown"))
    }

    @Test func movedInOriginIsUnknownAndCopiesAreNoted() async throws {
        let d = try await db()
        let a = fs.create("/W/in.pdf"), b = fs.create("/W/copy.pdf")
        try await d.append([ev(.movedIntoScope, "in.pdf", id: a, at: 0, conf: .inferredLow),
                            ev(.created, "copy.pdf", id: b, at: 1, notes: ["macOS marked it as an APFS clone (a copy-on-write copy of another file). The original is not identified."])])
        let moved = try await investigate(d, name: "in.pdf")
        #expect(moved.findings.contains { $0.topic == .originUnknown })
        #expect(moved.findings.contains { $0.topic == .inferredSteps && $0.severity == .uncertain })
        let copy = try await investigate(d, name: "copy.pdf")
        #expect(copy.findings.contains { $0.topic == .copy })
    }

    @Test func gapsDuringTheFilesLifeAreReported() async throws {
        let d = try await db()
        let id = fs.create("/W/g.txt")
        try await d.append([ev(.created, "g.txt", id: id, at: 0)])
        try await d.upsertGap(MonitoringGap(folderID: folder.id, reason: .eventsDropped, detectedAt: t0.addingTimeInterval(50), detail: "x"))
        try await d.upsertGap(MonitoringGap(folderID: other.id, reason: .paused, detectedAt: t0.addingTimeInterval(50), detail: "other folder"))
        let inv = try await investigate(d, name: "g.txt")
        #expect(inv.gaps.count == 1)                                           // only this folder's gaps
        #expect(inv.findings.contains { $0.topic == .gaps })
    }

    @Test func demoFilesAreNeverVerifiedOrRevealed() async throws {
        let d = try FileGuardDatabase.inMemory()
        try await DemoData.seed(d, now: t0)
        let hit = try #require(try await d.searchFiles(FileSearchQuery(text: "Assignment")).first)
        let e = InvestigationEngine(database: d, probe: fs, folderRoot: { _ in "/W" },
                                    isDemoFolder: { $0 == MockMonitoringService.demoFolder.id })
        let inv = try #require(try await e.investigate(recordID: hit.record.id, now: t0))
        #expect(inv.verdict == .demo(path: "Documents/College/DBMS_Assignment.pdf"))
        #expect(inv.verdict.revealablePath == nil)
    }

    // MARK: Extended search

    @Test func searchByKnownPathExtensionAndTime() async throws {
        let d = try await db()
        let id = FileIdentity(device: 1, inode: 500)
        try await d.append([ev(.created, "Desktop/Assignment.pdf", id: id, at: 0),
                            ev(.moved, "Documents/College/Assignment.pdf", prev: "Desktop/Assignment.pdf", id: id, at: 10),
                            ev(.created, "Desktop/notes.txt", id: FileIdentity(device: 1, inode: 501), at: 5_000)])
        // Known FORMER path, no name text:
        let byPath = try await d.searchFiles(FileSearchQuery(text: "", pathContains: "Desktop/Assign"))
        #expect(byPath.map(\.record.currentPath) == ["Documents/College/Assignment.pdf"])
        #expect(try await d.searchFiles(FileSearchQuery(text: "", fileExtension: ".pdf")).count == 1)
        #expect(try await d.searchFiles(FileSearchQuery(text: "", fileExtension: "txt")).count == 1)
        let early = try await d.searchFiles(FileSearchQuery(text: "", seenFrom: t0, seenTo: t0.addingTimeInterval(100)))
        #expect(early.map(\.record.currentName) == ["Assignment.pdf"])
        #expect(try await d.searchFiles(FileSearchQuery(text: "")).isEmpty)       // no criteria: no results
        #expect(try await d.searchFiles(FileSearchQuery(text: "assign", pathContains: "College")).count == 1)
    }
}
