import Foundation
import Testing
@testable import FileGuardCore

/// Deterministic tests of FileGuardDatabase on an in-memory SQLite database.
@Suite("FileGuardDatabase")
struct DatabaseTests {
    let folder = MonitoredFolder(id: UUID(), displayName: "W", path: "/W", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func makeDB(maxRetry: Int = 100_000) async throws -> FileGuardDatabase {
        let db = try FileGuardDatabase.inMemory(maxRetryBuffer: maxRetry)
        try await db.upsertFolder(folder)
        return db
    }

    func ev(_ kind: FileEventKind, _ path: String, prev: String? = nil, ino: UInt64? = 1, item: ItemKind = .file,
            at seconds: Double = 0, conf: Confidence = .observed, notes: [String] = []) -> FileEvent {
        FileEvent(folderID: folder.id, kind: kind, confidence: conf, path: path, previousPath: prev, itemKind: item,
                  identity: ino.map { FileIdentity(device: 1, inode: $0) }, observedAt: t0.addingTimeInterval(seconds),
                  sourceEventIDs: [UInt64(seconds) + 1], notes: notes, origin: .live, rawFlags: 0x100, size: 10,
                  modifiedAt: t0)
    }

    // MARK: Schema

    @Test func freshDatabaseIsAtLatestSchemaWithAllSpecTables() async throws {
        let db = try await makeDB()
        #expect(await db.schemaVersion == Schema.migrations.count)
        for t in ["monitored_folders", "file_records", "file_events", "monitoring_checkpoints", "monitoring_gaps",
                  "incidents", "recovery_records", "developer_sessions", "settings", "record_paths", "name_index",
                  "snapshot_entries", "schema_migrations", "incident_events"] {
            #expect(try await db._scalar("SELECT count(*) FROM sqlite_master WHERE name = ?", [t]) == 1, "missing table \(t)")
        }
        #expect(try await db.integrityProblems().isEmpty)
    }

    @Test func expectedIndexesExist() async throws {
        let db = try await makeDB()
        for i in ["file_events_observed", "file_events_folder_observed", "file_events_record", "file_events_path",
                  "file_records_path", "file_records_identity", "monitoring_gaps_detected"] {
            #expect(try await db._scalar("SELECT count(*) FROM sqlite_master WHERE type = 'index' AND name = ?", [i]) == 1, "missing index \(i)")
        }
    }

    // MARK: Events & records

    @Test func eventsRoundTripAllFields() async throws {
        let db = try await makeDB()
        let e = ev(.renamed, "b.txt", prev: "a.txt", conf: .inferredHigh, notes: ["same inode", "both flags"])
        try await db.append([e])
        let back = try await db.recentEvents(limit: 10, offset: 0)
        #expect(back == [e])
    }

    @Test func appendIsIdempotentForTheSameEvent() async throws {
        let db = try await makeDB()
        let e = ev(.created, "a.txt")
        try await db.append([e])
        try await db.append([e])
        #expect(try await db.count() == 1)
    }

    @Test func renameAndMoveChainIsOneRecordFoundByFormerName() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "Desktop/Assignment.pdf", ino: 7, at: 0),
                             ev(.renamed, "Desktop/DBMS_Assignment.pdf", prev: "Desktop/Assignment.pdf", ino: 7, at: 10),
                             ev(.moved, "College/DBMS_Assignment.pdf", prev: "Desktop/DBMS_Assignment.pdf", ino: 7, at: 20)])
        let found = try await db.searchFiles(FileSearchQuery(text: "Assignment.pdf"))
        #expect(found.count == 1)
        let r = try #require(found.first)
        #expect(r.record.currentPath == "College/DBMS_Assignment.pdf" && r.record.status == .present)
        #expect(r.matchedNames == ["Assignment.pdf", "DBMS_Assignment.pdf"])
        let viaOldNameOnly = try #require(try await db.searchFiles(FileSearchQuery(text: "ment.pdf")).first)
        #expect(viaOldNameOnly.record.id == r.record.id)
        let story = try await db.history(ofRecord: r.record.id)
        #expect(story.map(\.kind) == [.created, .renamed, .moved])
        #expect(try await db.paths(ofRecord: r.record.id) == ["Desktop/Assignment.pdf", "Desktop/DBMS_Assignment.pdf", "College/DBMS_Assignment.pdf"])
    }

    @Test func folderRenameRelocatesEverythingInside() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "proj", ino: 1, item: .directory), ev(.created, "proj/a/x.txt", ino: 2),
                             ev(.created, "projector.txt", ino: 3)])   // prefix trap: must not move
        try await db.append([ev(.renamed, "proj-2026", prev: "proj", ino: 1, item: .directory, at: 5)])
        let x = try #require(try await db.searchFiles(FileSearchQuery(text: "x.txt")).first)
        #expect(x.record.currentPath == "proj-2026/a/x.txt")
        #expect(try await db.paths(ofRecord: x.record.id).contains("proj/a/x.txt"))
        let trap = try #require(try await db.searchFiles(FileSearchQuery(text: "projector")).first)
        #expect(trap.record.currentPath == "projector.txt")
    }

    @Test func removedFilesStaySearchableButCanBeFilteredOut() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "gone.txt"), ev(.removed, "gone.txt", at: 3)])
        let all = try await db.searchFiles(FileSearchQuery(text: "gone"))
        #expect(all.first?.record.status == .removed && all.first?.record.removedAt != nil)
        #expect(try await db.searchFiles(FileSearchQuery(text: "gone", includeRemoved: false)).isEmpty)
    }

    @Test func folderRemovalMarksContentsRemoved() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "d", ino: 1, item: .directory), ev(.created, "d/in.txt", ino: 2)])
        try await db.append([ev(.removed, "d", ino: 1, item: .directory, at: 2)])
        #expect(try await db.searchFiles(FileSearchQuery(text: "in.txt")).first?.record.status == .removed)
    }

    @Test func atomicSaveKeepsHistoryByPathAndMergesTemp() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "report.docx", ino: 10), ev(.created, ".~report.tmp", ino: 11, at: 1),
                             ev(.replaced, "report.docx", prev: ".~report.tmp", ino: 11, at: 2)])
        let r = try #require(try await db.searchFiles(FileSearchQuery(text: "report.docx")).first)
        #expect(r.record.identity?.inode == 11)    // identity follows the new content
        #expect(try await db.history(ofRecord: r.record.id).map(\.kind) == [.created, .replaced])
        let tmp = try #require(try await db.searchFiles(FileSearchQuery(text: "~report")).first)
        #expect(tmp.record.status == .merged)
    }

    @Test func moveOverExistingFileMarksTheOverwrittenOneRemoved() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "a/report.txt", ino: 1), ev(.created, "b/report.txt", ino: 2)])
        try await db.append([ev(.moved, "a/report.txt", prev: "b/report.txt", ino: 2, at: 5)])
        let rs = try await db.searchFiles(FileSearchQuery(text: "report.txt"))
        #expect(rs.count == 2)
        #expect(rs.first { $0.record.identity?.inode == 2 }?.record.currentPath == "a/report.txt")
        #expect(rs.first { $0.record.identity?.inode == 1 }?.record.status == .removed)
    }

    // MARK: Search behaviour

    @Test func searchIsCaseInsensitiveAndUnicodeNormalized() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "Re\u{0301}sume\u{0301} FINAL.txt", ino: 1)])      // stored NFD
        #expect(try await db.searchFiles(FileSearchQuery(text: "r\u{00E9}sum\u{00E9}")).count == 1)   // query NFC
        #expect(try await db.searchFiles(FileSearchQuery(text: "final")).count == 1)
        #expect(try await db.searchFiles(FileSearchQuery(text: "TXT")).count == 1)
    }

    @Test func shortQueriesAndLikeWildcardsAreLiteral() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "100%_done.txt", ino: 1), ev(.created, "1000 done.txt", ino: 2), ev(.created, "ab.c", ino: 3)])
        #expect(try await db.searchFiles(FileSearchQuery(text: "%_")).map(\.record.currentName) == ["100%_done.txt"])
        #expect(try await db.searchFiles(FileSearchQuery(text: "ab")).map(\.record.currentName) == ["ab.c"])   // < 3 chars: scan path
        #expect(try await db.searchFiles(FileSearchQuery(text: "   ")).isEmpty)
    }

    @Test func eventQueryFiltersAndPaginates() async throws {
        let db = try await makeDB()
        var batch: [FileEvent] = []
        for i in 0..<30 { batch.append(ev(i % 2 == 0 ? .created : .modified, "f\(i).\(i % 3 == 0 ? "pdf" : "txt")", ino: UInt64(i + 1), at: Double(i))) }
        try await db.append(batch)
        #expect(try await db.events(matching: EventQuery(kinds: [.created], limit: 100)).count == 15)
        #expect(try await db.events(matching: EventQuery(fileExtension: ".pdf", limit: 100)).count == 10)
        #expect(try await db.events(matching: EventQuery(from: t0.addingTimeInterval(10), to: t0.addingTimeInterval(19), limit: 100)).count == 10)
        #expect(try await db.events(matching: EventQuery(text: "f2", limit: 100)).count == 11)   // f2 and f20…f29
        let page1 = try await db.events(matching: EventQuery(limit: 10, offset: 0))
        let page2 = try await db.events(matching: EventQuery(limit: 10, offset: 10))
        #expect(page1.first?.path == "f29.txt" && Set(page1.map(\.id)).isDisjoint(with: page2.map(\.id)))
        #expect(try await db.events(matching: EventQuery(folderID: UUID(), limit: 100)).isEmpty)
    }

    // MARK: Transactions & failure handling

    /// Phase 9: an event that can't be written (here: its folder isn't stored yet) no longer holds back the rest of
    /// its batch (before, ok.txt was rolled back with it and every later batch failed too). It stays buffered for retry.
    @Test func aFailingEventDoesNotHoldBackItsBatch() async throws {
        let db = try await makeDB()
        let ghost = MonitoredFolder(id: UUID(), displayName: "G", path: "/G", addedAt: t0, origin: .live)
        let orphan = FileEvent(folderID: ghost.id, kind: .created, confidence: .observed, path: "x", observedAt: t0, origin: .live)
        await #expect(throws: FileGuardError.self) { try await db.append([ev(.created, "ok.txt"), orphan]) }
        #expect(try await db._scalar("SELECT count(*) FROM file_events") == 1)    // ok.txt saved
        #expect(await db.pendingWriteCount == 1)                                     // the orphan kept for retry, not lost
        _ = try? await db.append([ev(.created, "later.txt", ino: 7)])               // later batches aren't blocked…
        #expect(try await db._scalar("SELECT count(*) FROM file_events") == 2)
        try await db.upsertFolder(ghost)                                            // …and the orphan is saved once possible
        #expect(await db.flushPendingWrites())
        #expect(try await db._scalar("SELECT count(*) FROM file_events") == 3)
        #expect(await db.pendingWriteCount == 0)
    }

    /// Phase 9: a COMMIT that fails (here: a deferred foreign-key violation, checked only at COMMIT) used to leave the
    /// transaction depth at -1, so every later transaction failed. Now it rolls back and the connection keeps working.
    @Test func aFailedCommitDoesNotBreakLaterTransactions() throws {
        let c = try SQLiteConnection(path: ":memory:")
        try c.execute("PRAGMA foreign_keys = ON; CREATE TABLE p(id INTEGER PRIMARY KEY); CREATE TABLE ch(pid INTEGER REFERENCES p(id) DEFERRABLE INITIALLY DEFERRED)")
        #expect(throws: SQLiteError.self) { try c.transaction { try c.run("INSERT INTO ch(pid) VALUES (?)", [42]) } }
        #expect(try c.scalarInt("SELECT count(*) FROM ch") == 0)                   // rolled back
        try c.transaction { try c.run("INSERT INTO p(id) VALUES (?)", [1]); try c.run("INSERT INTO ch(pid) VALUES (?)", [1]) }
        try c.transaction { try c.transaction { try c.run("INSERT INTO p(id) VALUES (?)", [2]) } }   // nested still fine
        #expect(try c.scalarInt("SELECT count(*) FROM p") == 2 && (try c.scalarInt("SELECT count(*) FROM ch")) == 1)
    }

    /// Phase 9: replayed events (same raw FSEvents IDs, new UUIDs) after a crash are not stored twice.
    @Test func replayedEventsAreNotStoredTwice() async throws {
        let db = try await makeDB()
        func raw(_ id: UUID = UUID()) -> FileEvent {
            FileEvent(id: id, folderID: folder.id, kind: .removed, confidence: .observed, path: "gone.txt", itemKind: .file,
                      identity: FileIdentity(device: 1, inode: 5), observedAt: t0, sourceEventIDs: [41, 42], origin: .live)
        }
        try await db.append([ev(.created, "gone.txt", ino: 5), raw()])
        try await db.append([raw()])                                                // the replay
        #expect(try await db.count() == 2)
        #expect(try await db._scalar("SELECT count(*) FROM file_records") == 1)     // no phantom record
        var other = raw(); other = FileEvent(folderID: folder.id, kind: .removed, confidence: .observed, path: "gone.txt",
                                             observedAt: t0, sourceEventIDs: [43], origin: .live)
        try await db.append([other])                                                // a different raw event is kept
        #expect(try await db.count() == 3)
    }

    @Test func checkpointIsRefusedWhileEventsAreUnsaved() async throws {
        let db = try await makeDB()
        let other = MonitoredFolder(id: UUID(), displayName: "X", path: "/X", addedAt: t0, origin: .live)
        let e = FileEvent(folderID: other.id, kind: .created, confidence: .observed, path: "x", observedAt: t0, origin: .live)
        await #expect(throws: FileGuardError.self) { try await db.append([e]) }
        let cp = CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 99, savedAt: t0, pending: [], snapshot: .full([]))
        await #expect(throws: FileGuardError.self) { try await db.saveCheckpoint(cp) }
        try await db.upsertFolder(other)                // the cause goes away…
        try await db.saveCheckpoint(cp)                 // …buffered events are flushed first, then the checkpoint
        #expect(try await db.count() == 1)
        #expect(await db.pendingWriteCount == 0)
    }

    @Test func retryBufferOverflowIsRecordedAsAGap() async throws {
        let db = try await makeDB(maxRetry: 2)
        let ghost = UUID()
        for i in 0..<5 {
            let e = FileEvent(folderID: ghost, kind: .created, confidence: .observed, path: "g\(i)", observedAt: t0, origin: .live)
            _ = try? await db.append([e])
        }
        #expect(await db.pendingWriteCount == 2)
        try await db.upsertFolder(MonitoredFolder(id: ghost, displayName: "G", path: "/G", addedAt: t0, origin: .live))
        #expect(await db.flushPendingWrites())
        let gap = try #require(try await db.recentGaps().first)
        #expect(gap.reason == .storageFailure && gap.detail.hasPrefix("3 event(s)"))
    }

    // MARK: Checkpoints, gaps, folders, settings

    @Test func checkpointFullThenDeltaRoundTrip() async throws {
        let db = try await makeDB()
        let a = entry("/W/a", ino: 1), b = entry("/W/b", ino: 2), c = entry("/W/c", ino: 3)
        let pending = [EventNormalizer.PendingRemoval(entry: c, descendants: [], since: t0, flags: 0x200, evidence: [5], fromRescan: false)]
        try await db.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 10,
                                                     savedAt: t0, pending: pending, snapshot: .full([a, b])))
        try await db.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 20,
                                                     savedAt: t0, pending: [], snapshot: .delta(upserts: [c], deletes: ["/W/a"])))
        let cp = try #require(await db.loadCheckpoint(folder.id))
        #expect(cp.lastEventID == 20 && cp.volumeUUID == "U" && cp.pending.isEmpty)
        #expect(Set(cp.snapshot.entries.keys) == ["/W/b", "/W/c"])
        await db.deleteCheckpoint(folder.id)
        #expect(await db.loadCheckpoint(folder.id) == nil)
    }

    @Test func gapsAreUpsertedById() async throws {
        let db = try await makeDB()
        var g = MonitoringGap(folderID: folder.id, reason: .paused, detectedAt: t0, startedAt: t0, detail: "paused")
        try await db.upsertGap(g)
        g.endedAt = t0.addingTimeInterval(60); g.reconciledChanges = 4; g.detail = "resumed"
        try await db.upsertGap(g)
        let all = try await db.recentGaps()
        #expect(all.count == 1 && all[0].endedAt != nil && all[0].reconciledChanges == 4 && all[0].detail == "resumed")
    }

    @Test func foldersSoftDeleteKeepsHistory() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "kept.txt")])
        try await db.markFolderRemoved(folder.id, at: t0)
        #expect(try await db.folders().isEmpty)
        #expect(try await db.searchFiles(FileSearchQuery(text: "kept")).count == 1)
        try await db.setSetting("k", "v")
        #expect(try await db.setting("k") == "v")
        try await db.setSetting("k", nil)
        #expect(try await db.setting("k") == nil)
    }

    // MARK: Retention & clearing

    @Test func retentionByAgeKeepsPresentFilesAndMonitoringState() async throws {
        let db = try await makeDB()
        let day = 86_400.0
        try await db.append([ev(.created, "old-present.txt", ino: 1, at: 0),
                             ev(.created, "old-gone.txt", ino: 2, at: 0), ev(.removed, "old-gone.txt", ino: 2, at: 1),
                             ev(.created, "recent.txt", ino: 3, at: 40 * day)])
        try await db.upsertGap(MonitoringGap(folderID: folder.id, reason: .paused, detectedAt: t0, detail: "old"))
        try await db.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 1,
                                                     savedAt: t0, pending: [], snapshot: .full([entry("/W/x", ino: 9)])))
        let r = try await db.applyRetention(RetentionPolicy(maxAgeDays: 30, maxDatabaseBytes: .max), now: t0.addingTimeInterval(41 * day))
        #expect(r.eventsDeleted == 3 && r.gapsDeleted == 1 && r.recordsDeleted == 1)
        #expect(try await db.count() == 1)
        #expect(try await db.searchFiles(FileSearchQuery(text: "old-present")).first?.record.status == .present)  // still exists
        #expect(try await db.searchFiles(FileSearchQuery(text: "old-gone")).isEmpty)
        #expect(await db.loadCheckpoint(folder.id)?.snapshot.count == 1)
    }

    @Test func clearHistoryRemovesRecordsButKeepsMonitoringState() async throws {
        let db = try await makeDB()
        try await db.append([ev(.created, "secret-plan.txt")])
        try await db.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: "/W", volumeUUID: "U", lastEventID: 1,
                                                     savedAt: t0, pending: [], snapshot: .full([entry("/W/x", ino: 9)])))
        try await db.removeAll()
        #expect(try await db.count() == 0)
        #expect(try await db.searchFiles(FileSearchQuery(text: "secret")).isEmpty)
        #expect(try await db._scalar("SELECT count(*) FROM name_index") == 0)
        #expect(try await db.folders().count == 1)
        #expect(await db.loadCheckpoint(folder.id) != nil)
    }
}
