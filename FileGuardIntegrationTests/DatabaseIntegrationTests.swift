import Foundation
import Testing
@testable import FileGuardCore

func fileEntry(_ path: String, ino: UInt64) -> FileEntry {
    FileEntry(path: path, identity: FileIdentity(device: 1, inode: ino), kind: .file, size: 1, modifiedNs: 1,
              changedNs: 1, linkCount: 1, mode: 0o644)
}

/// SQLite on disk, in disposable temp folders: restarts, migrations, corruption, disk-full, end-to-end engine.
@Suite("Database integration", .serialized)
struct DatabaseIntegrationTests {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func folder() -> MonitoredFolder {
        MonitoredFolder(id: UUID(), displayName: "W", path: "/W", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
    }

    func ev(_ f: MonitoredFolder, _ kind: FileEventKind, _ path: String, prev: String? = nil, ino: UInt64, at s: Double = 0) -> FileEvent {
        FileEvent(folderID: f.id, kind: kind, confidence: .observed, path: path, previousPath: prev, itemKind: .file,
                  identity: FileIdentity(device: 1, inode: ino), observedAt: t0.addingTimeInterval(s), origin: .live)
    }

    @Test func everythingSurvivesCloseAndReopen() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("db/history.sqlite")
        let f = folder()
        do {
            let db = try FileGuardDatabase.open(at: url)
            try await db.upsertFolder(f)
            try await db.append([ev(f, .created, "a.txt", ino: 1), ev(f, .renamed, "b.txt", prev: "a.txt", ino: 1, at: 1)])
            try await db.upsertGap(MonitoringGap(folderID: f.id, reason: .paused, detectedAt: t0, detail: "p"))
            try await db.saveCheckpoint(CheckpointUpdate(folderID: f.id, rootPath: "/W", volumeUUID: "U", lastEventID: 42,
                                                         savedAt: t0, pending: [], snapshot: .full([fileEntry("/W/b.txt", ino: 1)])))
            try await db.setSetting("monitoring.paused", "1")
        }   // connection closed here (actor released)
        let db = try FileGuardDatabase.open(at: url)
        for p in [url.path, url.path + "-wal", url.path + "-shm"] where FileManager.default.fileExists(atPath: p) {
            let attrs = try FileManager.default.attributesOfItem(atPath: p)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600, "\(p) must be owner-only: history contains private paths")
        }

        #expect(db.recovery == nil)
        #expect(try await db.count() == 2)
        #expect(try await db.searchFiles(FileSearchQuery(text: "a.txt")).first?.record.currentPath == "b.txt")
        #expect(try await db.recentGaps().count == 1)
        #expect(await db.loadCheckpoint(f.id)?.lastEventID == 42)
        #expect(try await db.folders().map(\.id) == [f.id])
        #expect(try await db.setting("monitoring.paused") == "1")
        #expect(try await db.integrityProblems().isEmpty)
    }

    @Test func laterMigrationPreservesDataAndNewerSchemaIsNeverTouched() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("h.sqlite")
        let f = folder()
        do {
            let v1 = try FileGuardDatabase.open(at: url, migrator: Migrator([Schema.v1]))
            try await v1.upsertFolder(f)
            try await v1.append([ev(f, .created, "keep-me.txt", ino: 1)])
        }
        let v2 = Migration(version: 2, name: "test-add-column", sql: """
            ALTER TABLE file_records ADD COLUMN content_hash TEXT;
            UPDATE file_records SET content_hash = 'unknown';
            """)
        do {
            let db = try FileGuardDatabase.open(at: url, migrator: Migrator([Schema.v1, v2]))
            #expect(await db.schemaVersion == 2)
            #expect(try await db.count() == 1)
            #expect(try await db.searchFiles(FileSearchQuery(text: "keep-me")).count == 1)
            #expect(try await db._scalar("SELECT count(*) FROM file_records WHERE content_hash = 'unknown'") == 1)
            #expect(try await db._scalar("SELECT count(*) FROM schema_migrations") == 2)
        }
        // An older app must refuse a newer database instead of damaging it.
        #expect(throws: FileGuardError.self) { _ = try FileGuardDatabase.open(at: url, migrator: Migrator([Schema.v1])) }
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func damagedFileIsMovedAsideAndReplaced() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("history.sqlite")
        try Data(repeating: 0x5A, count: 64 * 1024).write(to: url)   // not a database
        let db = try FileGuardDatabase.open(at: url)
        let recovery = try #require(db.recovery)
        #expect(FileManager.default.fileExists(atPath: recovery.backupURL.path))   // the damaged copy is kept
        #expect(recovery.backupURL.lastPathComponent.hasPrefix("history-damaged-"))
        let f = folder()
        try await db.upsertFolder(f)
        try await db.append([ev(f, .created, "fresh.txt", ino: 1)])
        #expect(try await db.count() == 1)
    }

    @Test func diskFullIsBufferedAndRecoveredWithoutLoss() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("h.sqlite"))
        let f = folder()
        try await db.upsertFolder(f)
        let pages = try await db._scalar("PRAGMA page_count")
        try await db._execute("PRAGMA max_page_count = \(pages)")      // simulate a full disk
        var failed = 0
        for i in 0..<50 {
            let big = FileEvent(folderID: f.id, kind: .created, confidence: .observed, path: "f\(i).txt",
                                observedAt: t0, notes: [String(repeating: "x", count: 4_000)], origin: .live)
            do { try await db.append([big]) } catch { failed += 1 }
        }
        #expect(failed > 0)
        #expect(await db.pendingWriteCount > 0)
        let cp = CheckpointUpdate(folderID: f.id, rootPath: "/W", volumeUUID: "U", lastEventID: 1, savedAt: t0, pending: [], snapshot: .full([]))
        await #expect(throws: FileGuardError.self) { try await db.saveCheckpoint(cp) }   // never ahead of history
        try await db._execute("PRAGMA max_page_count = 1073741823")    // space freed
        #expect(await db.flushPendingWrites())
        #expect(try await db.count() == 50)                            // nothing lost
        try await db.saveCheckpoint(cp)
    }

    @Test func engineRestartKeepsHistoryAndOldNamesSearchable() async throws {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let watched = ws.url.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watched.appendingPathComponent("College"), withIntermediateDirectories: true)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)

        do {
            let db = try FileGuardDatabase.open(at: config.databaseURL)
            let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
            await engine.start()
            try await engine.addFolder(at: watched)
            #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
            try Data("pdf".utf8).write(to: watched.appendingPathComponent("Assignment.pdf"))
            #expect(await waitUntil { ((try? await db.count()) ?? 0) >= 1 })
            try FileManager.default.moveItem(at: watched.appendingPathComponent("Assignment.pdf"),
                                             to: watched.appendingPathComponent("College/DBMS_Assignment.pdf"))
            #expect(await waitUntil {
                ((try? await db.searchFiles(FileSearchQuery(text: "Assignment.pdf"))) ?? []).first?.record.currentPath == "College/DBMS_Assignment.pdf"
            })
            await engine.stop()
        }
        // Changed while FileGuard is not running:
        try FileManager.default.moveItem(at: watched.appendingPathComponent("College/DBMS_Assignment.pdf"),
                                         to: watched.appendingPathComponent("College/DBMS_Final.pdf"))

        let db = try FileGuardDatabase.open(at: config.databaseURL)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
        await engine.start()
        #expect(await waitUntil {
            ((try? await db.searchFiles(FileSearchQuery(text: "Assignment.pdf"))) ?? []).first?.record.currentPath == "College/DBMS_Final.pdf"
        })
        let r = try #require(try await db.searchFiles(FileSearchQuery(text: "Assignment")).first)
        #expect(try await db.paths(ofRecord: r.record.id) == ["Assignment.pdf", "College/DBMS_Assignment.pdf", "College/DBMS_Final.pdf"])
        #expect(try await db.history(ofRecord: r.record.id).map(\.kind) == [.created, .moved, .renamed])
        await engine.stop()
    }

    @Test func legacyPhase2FolderListIsImportedOnce() async throws {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let legacyFolderPath = ws.url.appendingPathComponent("Old", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyFolderPath, withIntermediateDirectories: true)
        let legacy = MonitoredFolder(displayName: "Old", path: canonicalPath(legacyFolderPath), addedAt: t0, origin: .live)
        try MonitoredFolderStore(url: config.dataDirectory.appendingPathComponent("folders.json")).save(.init(folders: [legacy], paused: true))

        let db = try FileGuardDatabase.open(at: config.databaseURL)
        var o = MonitoringEngine.Options(); o.firstMaintenanceDelay = .seconds(3600)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
        await engine.start()
        #expect(try await db.folders().map(\.id) == [legacy.id])
        #expect(await engine.currentStatus() == .paused)
        #expect(FileManager.default.fileExists(atPath: config.dataDirectory.appendingPathComponent("folders.json.imported").path))
        await engine.stop()
    }
}

/// Synthetic-dataset benchmarks. Prints measurements; asserts only the spec's explicit target
/// (sub-second common search over 100,000 events) with a generous bound.
@Suite("Database benchmarks", .serialized)
struct DatabaseBenchmarks {
    @Test func hundredThousandEvents() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("bench.sqlite"))
        let f = MonitoredFolder(displayName: "Bench", path: "/Bench", addedAt: Date(), origin: .live)
        try await db.upsertFolder(f)
        let clock = ContinuousClock()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let words = ["report", "invoice", "photo", "notes", "assignment", "draft", "budget", "résumé", "thesis", "backup"]
        let exts = ["pdf", "txt", "jpg", "docx", "swift"]

        // 20,000 files, each created then renamed/moved/modified → 100,000 events, inserted in batches of 1,000.
        var batch: [FileEvent] = []
        var inserted = 0
        var t = clock.now
        for i in 0..<20_000 {
            let name = "\(words[i % words.count])_\(i).\(exts[i % exts.count])"
            let dir = "dir\(i % 200)"
            let ino = UInt64(i + 10)
            let at = Double(i) * 10
            func e(_ k: FileEventKind, _ p: String, _ prev: String? = nil, _ dt: Double) -> FileEvent {
                FileEvent(folderID: f.id, kind: k, confidence: .observed, path: p, previousPath: prev, itemKind: .file,
                          identity: FileIdentity(device: 1, inode: ino), observedAt: base.addingTimeInterval(at + dt),
                          sourceEventIDs: [UInt64(i * 5) + UInt64(dt)], origin: .live, rawFlags: 0x100, size: Int64(i))
            }
            batch += [e(.created, "\(dir)/\(name)", nil, 0),
                      e(.modified, "\(dir)/\(name)", nil, 1),
                      e(.renamed, "\(dir)/v2_\(name)", "\(dir)/\(name)", 2),
                      e(.moved, "archive/\(dir)/v2_\(name)", "\(dir)/v2_\(name)", 3),
                      e(.modified, "archive/\(dir)/v2_\(name)", nil, 4)]
            if batch.count >= 1_000 { try await db.append(batch); inserted += batch.count; batch.removeAll() }
        }
        if !batch.isEmpty { try await db.append(batch); inserted += batch.count }
        let insertTime = clock.now - t
        #expect(try await db.count() == 100_000)

        func median(_ label: String, _ runs: Int = 15, _ body: () async throws -> Int) async throws -> Duration {
            var times: [Duration] = []
            var n = 0
            for _ in 0..<runs { let s = clock.now; n = try await body(); times.append(clock.now - s) }
            let m = times.sorted()[runs / 2]
            print("[bench] \(label): median \(m) (\(n) results)")
            return m
        }
        let searchOld = try await median("search by FORMER name 'invoice_1234' (trigram)") {
            try await db.searchFiles(FileSearchQuery(text: "invoice_1234")).count
        }
        let searchBroad = try await median("search 'report' (2,000 matches, page of 50)") {
            try await db.searchFiles(FileSearchQuery(text: "report")).count
        }
        let searchShort = try await median("search 2-char 'ph' (scan path)") {
            try await db.searchFiles(FileSearchQuery(text: "ph")).count
        }
        let recent = try await median("recent events page 1") { try await db.recentEvents(limit: 100, offset: 0).count }
        let deepPage = try await median("recent events at offset 50,000") { try await db.recentEvents(limit: 100, offset: 50_000).count }
        let byExt = try await median("events filter: .pdf + kind=moved") {
            try await db.events(matching: EventQuery(kinds: [.moved], fileExtension: "pdf", limit: 100)).count
        }
        let byRange = try await median("events in 1-hour range") {
            try await db.events(matching: EventQuery(from: base.addingTimeInterval(50_000), to: base.addingTimeInterval(53_600), limit: 500)).count
        }
        let historyOf = try await median("one file's full history") {
            let r = try await db.searchFiles(FileSearchQuery(text: "thesis_9998")).first!
            return try await db.history(ofRecord: r.record.id).count
        }

        // Checkpoint: full snapshot of 100,000 entries, then a 100-entry delta.
        let entries = (0..<100_000).map { fileEntry("/Bench/s/\($0)", ino: UInt64($0 + 1)) }
        t = clock.now
        try await db.saveCheckpoint(CheckpointUpdate(folderID: f.id, rootPath: "/Bench", volumeUUID: "U", lastEventID: 1,
                                                     savedAt: base, pending: [], snapshot: .full(entries)))
        let fullSave = clock.now - t
        t = clock.now
        try await db.saveCheckpoint(CheckpointUpdate(folderID: f.id, rootPath: "/Bench", volumeUUID: "U", lastEventID: 2,
                                                     savedAt: base, pending: [], snapshot: .delta(upserts: Array(entries.prefix(100)), deletes: [])))
        let deltaSave = clock.now - t
        t = clock.now
        let loaded = await db.loadCheckpoint(f.id)
        let loadTime = clock.now - t
        #expect(loaded?.snapshot.count == 100_000)

        let sizeBefore = await db.sizeInBytes
        t = clock.now
        let report = try await db.applyRetention(RetentionPolicy(maxAgeDays: 1, maxDatabaseBytes: .max),
                                                 now: base.addingTimeInterval(100_000 + 86_400))
        let retentionTime = clock.now - t

        let insertSeconds: Double = Double(insertTime.components.seconds) + Double(insertTime.components.attoseconds) / 1e18
        let insertRate: Int = Int(Double(inserted) / insertSeconds)
        print("""
            [bench] insert 100,000 events (20,000 files, batches of 1,000): \(insertTime) → \(insertRate) events/s
            [bench] checkpoint: full 100,000 entries \(fullSave), delta 100 entries \(deltaSave), load \(loadTime)
            [bench] retention (age) deleted \(report.eventsDeleted) events, \(report.recordsDeleted) records in \(retentionTime)
            [bench] database size: \(sizeBefore / 1_048_576) MB before retention, \(report.bytesAfter / 1_048_576) MB after
            """)
        // Spec target: sub-second common searches over 100,000 events.
        for d in [searchOld, searchBroad, searchShort, recent, byExt, byRange, historyOf] { #expect(d < .seconds(1)) }
        #expect(deepPage < .seconds(1))
        #expect(deltaSave < fullSave)
    }
}

@Suite("Database failure recovery (Phase 9)")
struct DatabaseFailureTests {
    func fev(_ folder: UUID, _ path: String, ino: UInt64) -> FileEvent {
        FileEvent(folderID: folder, kind: .created, confidence: .observed, path: path, itemKind: .file,
                  identity: FileIdentity(device: 1, inode: ino), observedAt: Date(), origin: .live)
    }

    /// A real "disk full" (SQLITE_FULL via max_page_count): the batch is all-or-nothing and kept for retry.
    @Test func diskFullKeepsTheWholeBatchForRetry() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("full.sqlite"))
        let folder = MonitoredFolder(displayName: "W", path: "/W", addedAt: Date(), origin: .live)
        try await db.upsertFolder(folder)
        let pages = try await db._scalar("PRAGMA page_count")
        try await db._execute("PRAGMA max_page_count = \(pages)")
        let big = (0..<400).map { fev(folder.id, "dir/" + String(repeating: "x", count: 200) + "\($0).txt", ino: UInt64($0 + 1)) }
        await #expect(throws: FileGuardError.self) { try await db.append(big) }
        #expect(try await db._scalar("SELECT count(*) FROM file_events") == 0)
        #expect(await db.pendingWriteCount == 400)
        try await db._execute("PRAGMA max_page_count = 1073741823")             // space is available again
        #expect(await db.flushPendingWrites())
        #expect(try await db.count() == 400)
        try await db.append([fev(folder.id, "after.txt", ino: 9999)])               // the connection still works
        #expect(try await db.count() == 401)
    }

}
