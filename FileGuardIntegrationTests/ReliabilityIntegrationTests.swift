import Foundation
import Testing
@testable import FileGuardCore

/// Phase 9 reliability / failure-recovery tests. Real FSEvents, real SQLite, and (where needed) small disk images
/// created with `hdiutil` inside disposable temp folders — never a user folder, never sudo.
@Suite("Phase 9 — reliability (real FSEvents)", .serialized)
struct ReliabilityIntegrationTests {
    func makeEngine(_ ws: TemporaryWorkspace, dataDirectory: URL? = nil, checkpointInterval: TimeInterval = 15)
        throws -> (MonitoringEngine, FileGuardDatabase) {
        let config = AppConfiguration(dataDirectory: dataDirectory ?? ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        try config.prepareDataDirectory()
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05
        o.monitor.removalGrace = testRemovalGrace
        o.monitor.tickInterval = .milliseconds(100)
        o.monitor.retryInterval = .milliseconds(500)
        o.monitor.checkpointInterval = checkpointInterval
        o.firstMaintenanceDelay = .seconds(3600)
        return (MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o), db)
    }

    func write(_ u: URL, _ s: String = "x") throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
    }

    func stored(_ db: FileGuardDatabase) async -> [FileEvent] { (try? await db.recentEvents(limit: 10_000, offset: 0)) ?? [] }

    // MARK: Exclusions

    @Test func userExclusionsApplyPersistAndCanBeRemoved() async throws {
        let ws = try TemporaryWorkspace()
        let home = ws.url.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let (engine, db) = try makeEngine(ws)
        await engine.start()
        try await engine.addFolder(at: home)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })

        try await engine.setUserExclusions(ExclusionRules.parseUserRules("node_modules\n*.log\nbuild/").rules)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        try write(home.appendingPathComponent("node_modules/pkg/index.js"))
        try write(home.appendingPathComponent("debug.log"))
        try write(home.appendingPathComponent("build/out.o"))
        try write(home.appendingPathComponent("src/main.swift"))
        #expect(await waitUntil { await stored(db).contains { $0.path == "src/main.swift" } })
        try await Task.sleep(for: .milliseconds(800))
        let paths = await stored(db).map(\.path)
        #expect(!paths.contains { $0.contains("node_modules") || $0.hasSuffix(".log") || $0.hasPrefix("build") }, "\(paths)")
        await engine.stop()

        // Next launch: the rules persist.
        let (engine2, db2) = try makeEngine(ws)
        await engine2.start()
        #expect(await engine2.userExclusions.namePatterns == ["node_modules", "*.log"])
        #expect(await waitUntil { await engine2.currentStatus() == .monitoring(folderCount: 1) })
        try write(home.appendingPathComponent("node_modules/pkg/second.js"))
        try write(home.appendingPathComponent("src/other.swift"))
        #expect(await waitUntil { await stored(db2).contains { $0.path == "src/other.swift" } })
        #expect(!(await stored(db2)).contains { $0.path.contains("second.js") })

        // Removing the rules: those items are recorded again.
        try await engine2.setUserExclusions(ExclusionRules())
        #expect(await waitUntil { await engine2.currentStatus() == .monitoring(folderCount: 1) })
        try write(home.appendingPathComponent("node_modules/pkg/third.js"))
        #expect(await waitUntil { await stored(db2).contains { $0.path == "node_modules/pkg/third.js" } })
        await engine2.stop()
    }

    // MARK: Simultaneous operations

    @Test func addingTheSameFolderTwiceAtOnceAddsItOnce() async throws {
        let ws = try TemporaryWorkspace()
        let home = ws.url.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let (engine, db) = try makeEngine(ws)
        await engine.start()
        let results = await withTaskGroup(of: Bool.self) { g -> [Bool] in
            for _ in 0..<4 { g.addTask { (try? await engine.addFolder(at: home)) != nil } }
            var r: [Bool] = []
            for await x in g { r.append(x) }
            return r
        }
        #expect(results.filter { $0 }.count == 1)
        #expect(try await db.folders().count == 1)
        #expect(await engine.folderStatuses().count == 1)
        await engine.stop()
    }

    @Test func removingAFolderWhileItStartsLeavesNothingRunning() async throws {
        let ws = try TemporaryWorkspace()
        let home = ws.url.appendingPathComponent("Big", isDirectory: true)
        for i in 0..<3000 { try write(home.appendingPathComponent("d\(i % 30)/f\(i)")) }   // a slower baseline scan
        let (engine, db) = try makeEngine(ws)
        await engine.start()
        let added = try await engine.addFolder(at: home)
        await engine.removeFolder(id: added.id)
        await engine.removeFolder(id: added.id)
        try await Task.sleep(for: .seconds(1))
        let before = try await db.count()
        try write(home.appendingPathComponent("after-removal.txt"))
        try await Task.sleep(for: .seconds(1.5))
        #expect(try await db.count() == before)                     // nothing is monitored any more
        #expect(await db.loadCheckpoint(added.id) == nil)           // no checkpoint resurrected
        #expect(await engine.currentStatus() == .notConfigured)
        await engine.stop()
    }

    // MARK: Unexpected termination

    @Test func afterACrashChangesAreNeitherLostNorDuplicated() async throws {
        let h = try await MonitorHarness.make()
        let database = h.database
        let collector = OutputCollector()
        // Monitor A stores events but (like a crash) never gets to save a checkpoint after its baseline.
        let a = FolderMonitor(folder: h.folder, root: h.root, checkpoints: h.database,
                              options: { var o = FolderMonitor.Options(); o.latency = 0.05; o.removalGrace = testRemovalGrace
                                         o.tickInterval = .milliseconds(100); o.checkpointInterval = 3600; return o }()) { out in
            if case .events(let e) = out { try? await database.append(e) }
            await collector.sink(out)
        }
        await a.start()
        try h.write("one.txt"); try h.write("two.txt")
        #expect(await waitUntil { (try? await database.count()) == 2 })   // both creations observed first…
        try h.mv("two.txt", "two-renamed.txt")                             // …so the rename is a separate event
        #expect(await waitUntil { (try? await database.count()) == 3 })
        let storedBeforeCrash = try await h.database.count()
        // "Crash": abandon A without stop(); its checkpoint is the one from before these changes.
        // A change happens while FileGuard isn't running:
        try h.write("while-down.txt")

        let bStored = OutputCollector()            // the relaunch, same database
        let b2 = FolderMonitor(folder: h.folder, root: h.root, checkpoints: h.database,
                               options: { var o = FolderMonitor.Options(); o.latency = 0.05; o.removalGrace = testRemovalGrace
                                          o.tickInterval = .milliseconds(100); return o }()) { out in
            if case .events(let e) = out { try? await database.append(e) }
            await bStored.sink(out)
        }
        await b2.start()
        #expect(await waitUntil { ((try? await h.database.recentEvents(limit: 100, offset: 0)) ?? []).contains { $0.path == "while-down.txt" } })
        try await Task.sleep(for: .seconds(1))
        let all = try await h.database.recentEvents(limit: 100, offset: 0)
        func n(_ k: FileEventKind, _ p: String) -> Int { all.filter { $0.kind == k && $0.path == p }.count }
        #expect(n(.created, "one.txt") == 1, "replayed creation stored twice: \(all.map { "\($0.kind) \($0.path)" })")
        #expect(n(.renamed, "two-renamed.txt") == 1)
        #expect(all.count >= storedBeforeCrash + 1)
        #expect(try await h.database._scalar("SELECT count(*) FROM file_records WHERE current_path = 'one.txt'") == 1)
        await b2.stop()
        await a.stop()
    }

    // MARK: Drive disconnection and disk full (real disk images)

    /// Creates and attaches a small APFS disk image inside `ws`. Returns nil (test skipped with a note) if hdiutil is unavailable.
    func diskImage(_ ws: TemporaryWorkspace, name: String, megabytes: Int) -> URL? {
        let img = ws.url.appendingPathComponent("\(name).dmg").path
        let mnt = ws.url.appendingPathComponent("\(name)-mnt", isDirectory: true)
        try? FileManager.default.createDirectory(at: mnt, withIntermediateDirectories: true)
        guard run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(megabytes)m", "-fs", "APFS", "-volname", name, img]) == 0,
              run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt.path, img]) == 0 else { return nil }
        return mnt
    }

    @discardableResult
    func run(_ exe: String, _ args: [String]) -> Int32 {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit(); return p.terminationStatus
    }

    func detach(_ mnt: URL) { run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mnt.path]) }

    @Test func externalDriveDisconnectIsVisibleAndRecovers() async throws {
        let ws = try TemporaryWorkspace()
        guard let mnt = diskImage(ws, name: "FGDrive", megabytes: 8) else { Issue.record("hdiutil unavailable"); return }
        defer { detach(mnt) }
        let folder = mnt.appendingPathComponent("Photos", isDirectory: true)
        try write(folder.appendingPathComponent("a.jpg"))
        let (engine, db) = try makeEngine(ws)
        await engine.start()
        let added = try await engine.addFolder(at: folder)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })

        detach(mnt)                                                         // unplugged
        #expect(await waitUntil(timeout: .seconds(15)) { await engine.folderStatuses().first?.state.isUnavailableState == true })
        #expect(await waitUntil { (try? await db.recentGaps().contains { $0.folderID == added.id && $0.reason == .folderUnavailable }) == true })
        if case .degraded = await engine.currentStatus() {} else { Issue.record("status should show limited monitoring") }

        // Plugged back in (same image, same mount point): monitoring resumes and new changes are recorded.
        #expect(run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", mnt.path, ws.url.appendingPathComponent("FGDrive.dmg").path]) == 0)
        #expect(await waitUntil(timeout: .seconds(20)) { await engine.currentStatus() == .monitoring(folderCount: 1) })
        try write(folder.appendingPathComponent("b.jpg"))
        #expect(await waitUntil { await stored(db).contains { $0.path == "b.jpg" } })
        #expect(await waitUntil { (try? await db.recentGaps().first { $0.reason == .folderUnavailable }?.endedAt) != nil })
        await engine.stop()
    }

    @Test func diskFullBuffersEventsShowsItAndRecovers() async throws {
        let ws = try TemporaryWorkspace()
        guard let mnt = diskImage(ws, name: "FGFull", megabytes: 6) else { Issue.record("hdiutil unavailable"); return }
        defer { detach(mnt) }
        let home = ws.url.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        // FileGuard's DATA lives on the tiny volume; the monitored folder is elsewhere.
        let (engine, db) = try makeEngine(ws, dataDirectory: mnt.appendingPathComponent("FileGuard", isDirectory: true))
        await engine.start()
        try await engine.addFolder(at: home)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })

        // Fill the volume.
        let filler = mnt.appendingPathComponent("filler.bin")
        FileManager.default.createFile(atPath: filler.path, contents: nil)
        let h = try FileHandle(forWritingTo: filler)
        let chunk = Data(count: 256 * 1024)
        while (try? h.write(contentsOf: chunk)) != nil {}
        try? h.close()

        for i in 0..<300 { try write(home.appendingPathComponent("while-full-\(i).txt"), String(repeating: "y", count: 50)) }
        #expect(await waitUntil(timeout: .seconds(20)) {
            if case .degraded = await engine.currentStatus() { return true }; return false
        }, "a storage failure must be visible")

        try FileManager.default.removeItem(at: filler)                    // space again
        // The retry timer saves the buffered events without any new activity.
        #expect(await waitUntil(timeout: .seconds(30)) {
            ((try? await db._scalar("SELECT count(*) FROM file_events WHERE path LIKE 'while-full-%'")) ?? 0) == 300
        }, "buffered events must be saved once space is available, without new activity")
        #expect(await waitUntil(timeout: .seconds(20)) { await engine.currentStatus() == .monitoring(folderCount: 1) })
        let n = try await db._scalar("SELECT count(*) FROM file_events WHERE path LIKE 'while-full-%'")
        #expect(n == 300, "every change made while the disk was full is stored: \(n)")
        await engine.stop()
    }

    // MARK: History deletion really removes data

    @Test func clearHistoryLeavesNoPathsInTheDatabaseFiles() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("h.sqlite"))
        let f = MonitoredFolder(displayName: "F", path: "/F", addedAt: Date(), origin: .live)
        try await db.upsertFolder(f)
        let secret = "Tax-Return-SECRETMARKER-2026"
        try await db.append((0..<200).map { i in
            FileEvent(folderID: f.id, kind: .created, confidence: .observed, path: "private/\(secret)-\(i).pdf", itemKind: .file,
                      identity: FileIdentity(device: 1, inode: UInt64(i + 1)), observedAt: Date(), origin: .live)
        })
        _ = try await db.insertSession(name: secret, folderIDs: [f.id], startedAt: Date(), gitEnabled: false, gitBaseline: [])
        try await db.removeAll()
        for suffix in ["", "-wal", "-shm"] {
            let url = ws.url.appendingPathComponent("h.sqlite" + suffix)
            guard let data = try? Data(contentsOf: url) else { continue }
            #expect(data.range(of: Data(secret.utf8)) == nil, "the cleared name is still in h.sqlite\(suffix)")
        }
        #expect(try await db.sessions().isEmpty)
        #expect(try await db.count() == 0)
    }

    // MARK: Symlinks in the middle of a path

    @Test func versionCaptureRefusesAFileReachedThroughASymlinkedFolder() async throws {
        let ws = try TemporaryWorkspace()
        let home = ws.url.appendingPathComponent("Home", isDirectory: true)
        let outside = ws.url.appendingPathComponent("Outside", isDirectory: true)
        try write(outside.appendingPathComponent("secret.txt"), "not authorised")
        try write(home.appendingPathComponent("ok.txt"), "fine")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("link"), withDestinationURL: outside)
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("v.sqlite"))
        let f = MonitoredFolder(displayName: "Home", path: canonicalPath(home), addedAt: Date(), origin: .live)
        try await db.upsertFolder(f)
        let store = VersionStore(database: db, dataDirectory: ws.url.appendingPathComponent("Data", isDirectory: true))
        var settings = VersioningSettings(); settings.enabledFolders = [f.id.uuidString]
        try await store.updateSettings(settings)
        func ev(_ p: String) -> FileEvent { FileEvent(folderID: f.id, kind: .modified, confidence: .observed, path: p, itemKind: .file, observedAt: Date(), origin: .live) }
        let through = await store.capture(ev("link/secret.txt"), folderRoot: f.path)
        if case .skipped(let r) = through { #expect(r.contains("couldn't read")) } else { Issue.record("followed a symlinked folder: \(through)") }
        let normal = await store.capture(ev("ok.txt"), folderRoot: f.path)
        if case .stored = normal {} else { Issue.record("ordinary file not captured: \(normal)") }
    }

    // MARK: Version leftovers after a crash

    @Test func partialVersionCopiesAreCleanedUp() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("v.sqlite"))
        let store = VersionStore(database: db, dataDirectory: ws.url)
        try FileManager.default.createDirectory(at: store.objectsDirectory, withIntermediateDirectories: true)
        try Data("partial user content".utf8).write(to: store.objectsDirectory.appendingPathComponent(".incoming-\(UUID().uuidString)"))
        await store.loadSettings()                                          // what launch does
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.objectsDirectory.path).isEmpty)
        try Data("stray".utf8).write(to: store.objectsDirectory.appendingPathComponent("stray-object"))
        await store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: store.objectsDirectory.path))
    }
}

extension FolderState {
    var isUnavailableState: Bool { if case .unavailable = self { return true }; return false }
}
