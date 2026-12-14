import Darwin
import Foundation
import Testing
@testable import FileGuardCore

/// Probe that reports a different mtime on every other stat of one path: simulates a file changing while copied.
struct ChangingProbe: FileSystemProbe {
    let path: String
    let counter = Counter()
    final class Counter: @unchecked Sendable { var n = 0; let lock = NSLock()
        func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n } }

    func stat(_ p: String) -> ProbeResult {
        let r = LocalFileSystemProbe().stat(p)
        guard p == path, case .entry(let e) = r, counter.next() % 2 == 0 else { return r }
        return .entry(FileEntry(path: e.path, identity: e.identity, kind: e.kind, size: e.size, modifiedNs: e.modifiedNs + 1,
                                changedNs: e.changedNs, linkCount: e.linkCount, mode: e.mode, fileFlags: e.fileFlags))
    }
    func contentsOfDirectory(_ p: String) throws -> [String] { try LocalFileSystemProbe().contentsOfDirectory(p) }
}

/// Phase 7: opt-in versioning + safe restore, on the real engine (FSEvents + SQLite) in disposable folders.
@Suite("Recovery & versioning (real FSEvents)", .serialized)
struct RecoveryIntegrationTests {
    struct Env {
        let ws: TemporaryWorkspace
        let engine: MonitoringEngine
        let db: FileGuardDatabase
        let versions: VersionStore
        let home: URL
        let outside: URL
        let restoreTo: URL
        let folderID: MonitoredFolder.ID

        func investigator() async -> InvestigationEngine {
            let roots = Dictionary(uniqueKeysWithValues: await engine.folderStatuses().map { ($0.folder.id, $0.folder.path) })
            return InvestigationEngine(database: db, folderRoot: { roots[$0] }, folderName: { id in roots[id].map { ($0 as NSString).lastPathComponent } ?? "?" })
        }
        func recovery() async -> RecoveryEngine { RecoveryEngine(database: db, versions: versions, investigator: await investigator()) }
        func record(_ text: String) async throws -> FileRecord? { try await db.searchFiles(FileSearchQuery(text: text)).first?.record }
        func write(_ rel: String, _ s: String) throws {
            let u = home.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        func versionsOf(_ name: String) async throws -> [FileVersion] {
            guard let r = try await record(name) else { return [] }
            return await versions.versions(ofRecord: r.id)
        }
        func idle() async -> Bool { await waitUntil { await versions.isIdle } }
    }

    func makeEnv(enable: Bool = true, tweak: (inout VersioningSettings) -> Void = { _ in }) async throws -> Env {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let home = ws.url.appendingPathComponent("Home", isDirectory: true)
        let outside = ws.url.appendingPathComponent("Trash-like", isDirectory: true)
        let restoreTo = ws.url.appendingPathComponent("Restored", isDirectory: true)
        for u in [home, outside, restoreTo] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        let versions = VersionStore(database: db, dataDirectory: config.dataDirectory)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false),
                                      options: o, versioning: versions)
        await engine.start()
        try await engine.addFolder(at: home)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        let id = try #require(await engine.folderStatuses().first?.folder.id)
        var s = VersioningSettings()
        if enable { s.enabledFolders = [id.uuidString] }
        tweak(&s)
        try await versions.updateSettings(s)
        return Env(ws: ws, engine: engine, db: db, versions: versions, home: home, outside: outside, restoreTo: restoreTo, folderID: id)
    }

    @Test func schemaV3MigrationPreservesHistoryAndIncidents() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("h.sqlite")
        let f = MonitoredFolder(displayName: "W", path: "/W", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
        let i = Incident(folderID: f.id, rule: .bulkRemoval, severity: .medium, openedAt: Date(), title: "kept", explanation: "e")
        do {
            let old = try FileGuardDatabase.open(at: url, migrator: Migrator([Schema.v1, Schema.v2]))   // a Phase 6 database
            try await old.upsertFolder(f)
            try await old.append([FileEvent(folderID: f.id, kind: .created, confidence: .observed, path: "keep.txt", itemKind: .file,
                                            identity: .init(device: 1, inode: 1), observedAt: Date(), origin: .live)])
            try await old.upsertIncident(i, evidence: [UUID()])
            #expect(await old.schemaVersion == 2)
        }
        let db = try FileGuardDatabase.open(at: url)
        #expect(await db.schemaVersion == Schema.migrations.count)
        #expect(try await db.count() == 1)
        #expect(try await db.searchFiles(FileSearchQuery(text: "keep")).count == 1)
        #expect(try await db.incident(id: i.id)?.title == "kept")
        #expect(try await db.versionCount() == 0)
        #expect(try await db.recoveryRecords(limit: 5).isEmpty)
        #expect(try await db.versioningSettings() == .default)   // versioning stays off after upgrading
        #expect(try await db.integrityProblems().isEmpty)
    }

    // MARK: - Versioning

    @Test func capturesEachChangeDeduplicatesAndStoresPrivately() async throws {
        let env = try await makeEnv()
        try env.write("Docs/essay.txt", "draft one")
        #expect(await waitUntil { ((try? await env.versionsOf("essay.txt")) ?? []).count == 1 })
        try env.write("Docs/essay.txt", "draft two, longer")
        #expect(await waitUntil { ((try? await env.versionsOf("essay.txt")) ?? []).count == 2 })
        // Same content as another file → new version row, no new object.
        try env.write("Docs/copy.txt", "draft one")
        #expect(await waitUntil { ((try? await env.versionsOf("copy.txt")) ?? []).count == 1 })
        #expect(await env.idle())
        let usage = await env.versions.usage()
        #expect(usage.versions == 3)
        #expect(usage.bytes == Int64("draft one".utf8.count + "draft two, longer".utf8.count))
        #expect(await env.versions.lastOutcomes.contains { if case .deduplicated = $0 { true } else { false } })

        let vs = try await env.versionsOf("essay.txt")
        #expect(vs.first?.capturedAt ?? .distantPast >= vs.last?.capturedAt ?? .distantFuture)   // newest first
        for v in vs {
            #expect(await env.versions.verify(v))
            let attrs = try FileManager.default.attributesOfItem(atPath: env.versions.objectURL(v.sha256).path)
            #expect((attrs[.posixPermissions] as? Int) == 0o600)
        }
        // The source files were never modified by capture.
        #expect(try String(contentsOf: env.home.appendingPathComponent("Docs/essay.txt"), encoding: .utf8) == "draft two, longer")
        await env.engine.stop()
    }

    @Test func nothingIsCopiedUnlessTheFolderIsEnabled() async throws {
        let env = try await makeEnv(enable: false)
        try env.write("a.txt", "private")
        #expect(await waitUntil { (try? await env.record("a.txt")) != nil })
        try await Task.sleep(for: .milliseconds(300))
        #expect(await env.versions.usage().versions == 0)
        #expect(!FileManager.default.fileExists(atPath: env.versions.objectsDirectory.path))
        await env.engine.stop()
    }

    @Test func sensitiveLargeAndChangingFilesAreSkipped() async throws {
        let env = try await makeEnv { $0.maxFileBytes = 1024 }
        try env.write(".env", "SECRET=1")
        try env.write("keys/server.pem", "-----BEGIN")
        try env.write("big.bin", String(repeating: "x", count: 4096))
        try env.write("ok.txt", "fine")
        #expect(await waitUntil { ((try? await env.versionsOf("ok.txt")) ?? []).count == 1 })
        #expect(await env.idle())
        #expect(await env.versions.usage().versions == 1)
        let reasons = await env.versions.lastOutcomes.compactMap { if case .skipped(let r) = $0 { r } else { nil } }
        #expect(reasons.contains { $0.contains("sensitive") })
        #expect(reasons.contains { $0.contains("limit") })

        // Changed while being copied → skipped, and the incoming temp copy is removed.
        let events = try await env.db.recentEvents(limit: 50, offset: 0)
        let okEvent = try #require(events.first { $0.path == "ok.txt" })
        let flaky = VersionStore(database: env.db, dataDirectory: env.ws.url.appendingPathComponent("AppData"),
                                 probe: ChangingProbe(path: canonicalPath(env.home) + "/ok.txt"))   // capture resolves the root
        var s = await env.versions.settings
        s.enabledFolders = [env.folderID.uuidString]
        try await flaky.updateSettings(s)
        let outcome = await flaky.capture(okEvent, folderRoot: env.home.path)
        if case .skipped(let r) = outcome { #expect(r.contains("changed while being copied")) } else { Issue.record("expected skip, got \(outcome)") }
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.versions.objectsDirectory.path).filter { $0.hasPrefix(".incoming-") }
        #expect(leftovers.isEmpty)
        // Unchanged content is not stored twice.
        #expect(await env.versions.capture(okEvent, folderRoot: env.home.path) == .unchanged)
        await env.engine.stop()
    }

    @Test func quotaAndRetentionRemoveOldestCopiesFromDisk() async throws {
        let env = try await makeEnv()
        for i in 1...4 {
            try env.write("log.txt", "version \(i) " + String(repeating: "•", count: 100))
            #expect(await waitUntil { ((try? await env.versionsOf("log.txt")) ?? []).count == i })
        }
        #expect(await env.idle())
        let all = try await env.versionsOf("log.txt")
        let oldest = try #require(all.last)
        var s = await env.versions.settings
        s.quotaBytes = 2 * (oldest.size + 5)            // room for about two
        try await env.versions.updateSettings(s)
        let kept = try await env.versionsOf("log.txt")
        #expect(kept.count == 2)
        #expect(kept.map(\.id) == Array(all.prefix(2)).map(\.id))   // newest kept
        #expect(!FileManager.default.fileExists(atPath: env.versions.objectURL(oldest.sha256).path))
        #expect(await env.versions.usage().bytes <= s.quotaBytes)

        await env.versions.deleteAll()
        #expect(await env.versions.usage() == (0, 0))
        for v in kept { #expect(!FileManager.default.fileExists(atPath: env.versions.objectURL(v.sha256).path)) }
        #expect(FileManager.default.fileExists(atPath: env.home.appendingPathComponent("log.txt").path))  // user file untouched
        await env.engine.stop()
    }

    // MARK: - Assessment + restore

    @Test func deletedFileIsRestoredFromAVersionWithoutOverwriting() async throws {
        let env = try await makeEnv()
        try env.write("Report.txt", "first")
        #expect(await waitUntil { ((try? await env.versionsOf("Report.txt")) ?? []).count == 1 })
        try env.write("Report.txt", "final text")
        #expect(await waitUntil { ((try? await env.versionsOf("Report.txt")) ?? []).count == 2 })
        try FileManager.default.removeItem(at: env.home.appendingPathComponent("Report.txt"))
        let rec = try #require(try await env.record("Report.txt"))
        #expect(await waitUntil { (try? await env.db.record(id: rec.id))?.status == .removed })

        let a = try #require(await env.recovery().assess(recordID: rec.id))
        #expect(a.primary == .fileguardVersion)
        #expect(a.versions.count == 2)
        #expect(!a.options.contains { if case .revealExisting = $0.kind { true } else { false } })
        #expect(a.options.contains { if case .timeMachineGuide = $0.kind { true } else { false } })
        #expect(a.explanation.contains("not necessarily"))

        // A file with the same name already exists at the destination: it must not be replaced.
        try Data("someone else's".utf8).write(to: env.restoreTo.appendingPathComponent("Report.txt"))
        let newest = try #require(a.versions.first)
        let engine = await env.recovery()
        let plan = try await engine.plan(.version(newest, objectURL: env.versions.objectURL(newest.sha256)),
                                         destination: env.restoreTo, name: "Report.txt", recordID: rec.id)
        #expect(plan.hasConflict && plan.finalName == "Report (restored).txt")
        let result = await engine.restore(plan)
        guard case .restored(let url, let sha) = result else { Issue.record("restore failed: \(result)"); return }
        #expect(url.lastPathComponent == "Report (restored).txt")
        #expect(try String(contentsOf: url, encoding: .utf8) == "final text")
        #expect(sha == newest.sha256)
        #expect(try String(contentsOf: env.restoreTo.appendingPathComponent("Report.txt"), encoding: .utf8) == "someone else's")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: env.restoreTo.path).filter { $0.hasPrefix(".fileguard-restore-") }
        #expect(leftovers.isEmpty)
        let history = try await env.db.recoveryRecords(limit: 10)
        #expect(history.first?.status == "completed" && history.first?.verified == true && history.first?.sha256 == sha)
        await env.engine.stop()
    }

    @Test func aFileAppearingAtTheTargetDuringRestoreIsNeverReplaced() async throws {
        let env = try await makeEnv()
        try env.write("notes.md", "my notes")
        #expect(await waitUntil { ((try? await env.versionsOf("notes.md")) ?? []).count == 1 })
        let rec = try #require(try await env.record("notes.md"))
        let v = try #require(try await env.versionsOf("notes.md").first)
        let engine = await env.recovery()
        let plan = try await engine.plan(.version(v, objectURL: env.versions.objectURL(v.sha256)), destination: env.restoreTo, name: "notes.md", recordID: rec.id)
        #expect(!plan.hasConflict)
        let racer = env.restoreTo.appendingPathComponent("notes.md")
        let result = await engine.restore(plan, beforeCommit: { _ in try? Data("raced in".utf8).write(to: racer) })
        guard case .restored(let url, _) = result else { Issue.record("restore failed: \(result)"); return }
        #expect(url.lastPathComponent == "notes (restored).md")
        #expect(try String(contentsOf: racer, encoding: .utf8) == "raced in")
        #expect(try String(contentsOf: url, encoding: .utf8) == "my notes")
        await env.engine.stop()
    }

    @Test func damagedCopiesAndUnwritableDestinationsFailSafelyAndAreRecorded() async throws {
        let env = try await makeEnv()
        try env.write("thesis.txt", "chapter 1")
        #expect(await waitUntil { ((try? await env.versionsOf("thesis.txt")) ?? []).count == 1 })
        let rec = try #require(try await env.record("thesis.txt"))
        let v = try #require(try await env.versionsOf("thesis.txt").first)
        let object = env.versions.objectURL(v.sha256)
        let engine = await env.recovery()
        let plan = try await engine.plan(.version(v, objectURL: object), destination: env.restoreTo, name: "thesis.txt", recordID: rec.id)

        // Corrupt FileGuard's stored copy (same size, different bytes).
        chmod(object.path, 0o600)
        try Data("chapter X".utf8).write(to: object)
        #expect(await env.versions.verify(v) == false)
        let damaged = await engine.restore(plan)
        if case .failed(let why) = damaged { #expect(why.contains("checksum")) } else { Issue.record("expected failure, got \(damaged)") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: env.restoreTo.path).isEmpty)

        // Read-only destination.
        try Data("chapter 1".utf8).write(to: object)
        let readOnly = env.ws.url.appendingPathComponent("ReadOnly", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        chmod(readOnly.path, 0o555)
        defer { chmod(readOnly.path, 0o755) }
        let plan2 = try await engine.plan(.version(v, objectURL: object), destination: readOnly, name: "thesis.txt", recordID: rec.id)
        let denied = await engine.restore(plan2)
        if case .failed(let why) = denied { #expect(why.contains("isn't allowed to write")) } else { Issue.record("expected failure, got \(denied)") }

        let history = try await env.db.recoveryRecords(limit: 10)
        #expect(history.count == 2 && history.allSatisfy { $0.status == "failed" && !$0.verified })
        await env.engine.stop()
    }

    @Test func movedOutFileOffersTrashAndBackupSearchFindsTheCopy() async throws {
        let env = try await makeEnv(enable: false)
        try env.write("Photos/holiday.jpg", "jpeg-bytes")
        #expect(await waitUntil { (try? await env.record("holiday.jpg")) != nil })
        try FileManager.default.moveItem(at: env.home.appendingPathComponent("Photos/holiday.jpg"), to: env.outside.appendingPathComponent("holiday.jpg"))
        let rec = try #require(try await env.record("holiday.jpg"))
        #expect(await waitUntil { (try? await env.db.record(id: rec.id))?.status == .removed })
        let engine = await env.recovery()
        let a = try #require(await engine.assess(recordID: rec.id))
        #expect(a.primary == .possiblyInTrash)
        #expect(a.options.contains { $0.kind == .checkTrash && $0.confidence == .inferredLow })
        #expect(a.versions.isEmpty)

        // A user-chosen "backup" folder with a same-name/same-size copy and a same-name decoy.
        let backup = env.ws.url.appendingPathComponent("Backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backup.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backup.appendingPathComponent("Other"), withIntermediateDirectories: true)
        try Data("jpeg-bytes".utf8).write(to: backup.appendingPathComponent("Photos/holiday.jpg"))
        try Data("different size!!".utf8).write(to: backup.appendingPathComponent("Other/holiday.jpg"))
        try FileManager.default.createSymbolicLink(at: backup.appendingPathComponent("escape"), withDestinationURL: env.outside)
        let found = await engine.searchBackup(for: a.record, in: backup)
        #expect(found.count == 2)   // the symlink is not followed
        guard case .backupFile(let best, _, _, _) = try #require(found.first).kind else { Issue.record("expected backup file"); return }
        #expect(best.path.hasSuffix("Backup/Photos/holiday.jpg"))

        let plan = try await engine.plan(.backup(best), destination: env.restoreTo, name: "holiday.jpg", recordID: rec.id)
        guard case .restored(let url, _) = await engine.restore(plan) else { Issue.record("restore failed"); return }
        #expect(try Data(contentsOf: url) == Data("jpeg-bytes".utf8))
        #expect(try Data(contentsOf: best) == Data("jpeg-bytes".utf8))   // backup source untouched
        await env.engine.stop()
    }
}
