import Foundation
import Testing
@testable import FileGuardCore

/// Real FSEvents + real filesystem, always inside fresh mkdtemp() folders that are deleted afterwards.
/// Serialized: concurrent FSEvents-heavy tests would compete for the same daemon and slow each other down.

final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _events: [FileEvent] = []
    private var _gaps: [MonitoringGap] = []
    private var _states: [FolderState] = []
    let delay: Duration?

    init(delay: Duration? = nil) { self.delay = delay }

    var events: [FileEvent] { lock.withLock { _events } }
    var gaps: [MonitoringGap] { lock.withLock { _gaps } }
    var lastState: FolderState? { lock.withLock { _states.last } }
    func reset() { lock.withLock { _events = []; _gaps = [] } }

    func sink(_ out: FolderMonitor.Output) async {
        if let delay { try? await Task.sleep(for: delay) }   // simulate a slow consumer
        lock.withLock {
            switch out {
            case .events(let e): _events += e
            case .gaps(let g):
                for gap in g {
                    if let i = _gaps.firstIndex(where: { $0.id == gap.id }) { _gaps[i] = gap } else { _gaps.append(gap) }
                }
            case .state(let s, _): _states.append(s)
            }
        }
    }

    func has(_ kind: FileEventKind, _ path: String, previous: String? = nil) -> Bool {
        events.contains { $0.kind == kind && $0.path == path && (previous == nil || $0.previousPath == previous) }
    }
}

/// Polls until `condition` holds or `timeout` passes. Bounded; never a fixed sleep.
func waitUntil(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return await condition()
}

struct MonitorHarness {
    let ws: TemporaryWorkspace
    let root: String
    let database: FileGuardDatabase
    let folder: MonitoredFolder

    /// Fresh temp folder + a real SQLite database (outside the watched folder) with the folder registered.
    static func make() async throws -> MonitorHarness {
        let ws = try TemporaryWorkspace()
        let r = ws.url.appendingPathComponent("watched", isDirectory: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        let root = canonicalPath(r)
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("state/history.sqlite"))
        let folder = MonitoredFolder(displayName: "watched", path: root, addedAt: Date(), origin: .live)
        try await db.upsertFolder(folder)
        return MonitorHarness(ws: ws, root: root, database: db, folder: folder)
    }

    func p(_ rel: String) -> String { root + "/" + rel }

    func makeMonitor(_ c: OutputCollector, configure: (inout FolderMonitor.Options) -> Void = { _ in }) -> FolderMonitor {
        var o = FolderMonitor.Options()
        o.latency = 0.05
        o.removalGrace = testRemovalGrace
        o.tickInterval = .milliseconds(100)
        o.retryInterval = .milliseconds(300)
        configure(&o)
        return FolderMonitor(folder: folder, root: root, checkpoints: database, options: o) { await c.sink($0) }
    }

    func write(_ rel: String, _ s: String = "x") throws {
        let u = URL(fileURLWithPath: p(rel))
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
    }
    func append(_ rel: String, _ s: String) throws {
        let h = try FileHandle(forWritingTo: URL(fileURLWithPath: p(rel))); defer { try? h.close() }
        try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8))
    }
    func mv(_ a: String, _ b: String) throws { try FileManager.default.moveItem(atPath: p(a), toPath: p(b)) }
    func rm(_ rel: String) throws { try FileManager.default.removeItem(atPath: p(rel)) }
}

@Suite("Monitoring integration (real FSEvents)", .serialized)
struct MonitoringIntegrationTests {

    @Test func basicOperationsAreObservedAndNormalized() async throws {
        let h = try await MonitorHarness.make()
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        #expect(await m.state == .monitoring)

        try h.write("a.txt", "v1")
        #expect(await waitUntil { c.has(.created, "a.txt") })
        try h.append("a.txt", " v2")
        #expect(await waitUntil { c.has(.modified, "a.txt") })
        try h.mv("a.txt", "b.txt")
        #expect(await waitUntil { c.has(.renamed, "b.txt", previous: "a.txt") })
        try FileManager.default.createDirectory(atPath: h.p("sub"), withIntermediateDirectories: false)
        // Let the folder's own creation be observed first: on a loaded CI runner FSEvents can
        // coalesce "sub created" with "b.txt moved into sub", and the move then legitimately
        // reaches us through the new folder's scan instead of as a rename pair.
        #expect(await waitUntil { c.has(.created, "sub") })
        try h.mv("b.txt", "sub/b.txt")
        let moved = await waitUntil { c.has(.moved, "sub/b.txt", previous: "b.txt") }
        if !moved {
            print("[diag] events: \(c.events.map { "\($0.kind.rawValue) \($0.path) prev=\($0.previousPath ?? "-") \($0.origin) ids=\($0.sourceEventIDs.count)" })")
        }
        #expect(moved)
        try h.rm("sub/b.txt")
        #expect(await waitUntil { c.has(.removed, "sub/b.txt") })

        let ev = c.events
        #expect(ev.first { $0.kind == .created }?.confidence == .observed)
        #expect(ev.first { $0.kind == .renamed }?.confidence == .inferredHigh)
        #expect(ev.allSatisfy { !$0.sourceEventIDs.isEmpty && $0.origin == .live })
        #expect(ev.first { $0.kind == .removed }?.notes.first?.contains("not proof") == true)
        await m.stop()
    }

    @Test func atomicSaveAndFolderRename() async throws {
        let h = try await MonitorHarness.make()
        try h.write("report.txt", "draft 1")
        try h.write("proj/x.txt"); try h.write("proj/y/z.txt")
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        try h.write(".report.tmp", "draft 2")
        _ = rename(h.p(".report.tmp"), h.p("report.txt"))
        #expect(await waitUntil { c.has(.replaced, "report.txt") })
        try h.mv("proj", "proj-renamed")
        #expect(await waitUntil { c.has(.renamed, "proj-renamed", previous: "proj") })
        try await Task.sleep(for: .milliseconds(300))
        let childEvents = c.events.filter { $0.path.hasPrefix("proj-renamed/") }
        #expect(childEvents.isEmpty, "children implied, not spammed — got: \(childEvents.map { "\($0.kind.rawValue) \($0.path) prev=\($0.previousPath ?? "-") conf=\($0.confidence.rawValue) flags=\($0.rawFlags.map { String($0, radix: 16) } ?? "-") notes=\($0.notes)" })")
        #expect(!c.events.contains { $0.kind == .removed })
        await m.stop()
    }

    @Test func burstOfFiveThousandCreatesAndDeletes() async throws {
        let h = try await MonitorHarness.make()
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        try FileManager.default.createDirectory(atPath: h.p("burst"), withIntermediateDirectories: false)
        let n = 5000
        let clock = ContinuousClock()
        let start = clock.now
        for i in 0..<n { try h.write("burst/f\(i).dat", "\(i)") }
        let created = await waitUntil(timeout: .seconds(30)) {
            Set(c.events.filter { $0.kind == .created && $0.path.hasPrefix("burst/f") }.map(\.path)).count == n
        }
        if !created {
            let burst = c.events.filter { $0.path.hasPrefix("burst/") }
            var kinds: [String: Int] = [:]
            for e in burst { kinds["\(e.kind.rawValue)/\(e.confidence.rawValue)", default: 0] += 1 }
            print("[diag] kinds=\(kinds) distinctCreated=\(Set(burst.filter { $0.kind == .created }.map(\.path)).count) gaps=\(c.gaps.map { "\($0.reason.rawValue):\($0.reconciledChanges ?? -1)" }) pending=\(await m.pendingRemovalCount) tracked=\(await m.trackedItemCount)")
            print("[diag] sample non-created: \(burst.filter { $0.kind != .created }.prefix(5).map { "\($0.kind.rawValue) \($0.path) \($0.notes)" })")
        }
        #expect(created)
        for i in 0..<n { try h.rm("burst/f\(i).dat") }
        let removed = await waitUntil(timeout: .seconds(30)) {
            Set(c.events.filter { $0.kind == .removed && $0.path.hasPrefix("burst/f") }.map(\.path)).count == n
        }
        #expect(removed)
        let elapsed = clock.now - start
        let gaps = c.gaps.filter { $0.reason == .eventsDropped || $0.reason == .queueOverflow }
        print("[measure] 5,000 creates + 5,000 deletes fully normalized in \(elapsed); gaps (reconciled): \(gaps.count)")
        #expect(await m.trackedItemCount == 2)   // root + burst/
        await m.stop()
    }

    @Test func queueOverflowTriggersReconciliationAndVisibleGap() async throws {
        let h = try await MonitorHarness.make()
        // Tiny queue + slow consumer ⇒ batches must be dropped.
        let c = OutputCollector(delay: .milliseconds(150))
        let m = h.makeMonitor(c) { $0.queueCapacity = 1; $0.latency = 0.01 }
        await m.start()
        for i in 0..<60 {
            try h.write("of/\(i).txt")
            try await Task.sleep(for: .milliseconds(15))
        }
        let ok = await waitUntil(timeout: .seconds(40)) {
            Set(c.events.filter { $0.path.hasPrefix("of/") && $0.path.hasSuffix(".txt") }.map(\.path)).count == 60
        }
        #expect(ok)   // nothing lost: everything delivered or reconciled
        let gap = c.gaps.first { $0.reason == .queueOverflow }
        #expect(gap != nil)
        #expect(c.events.contains { $0.notes.contains { $0.contains("rescan") } && $0.confidence != .observed })
        await m.stop()
    }

    @Test func pauseStopsRecordingAndResumeRecordsTheGap() async throws {
        let h = try await MonitorHarness.make()
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        await m.pause()
        #expect(await m.state == .paused)
        try h.write("while-paused.txt")
        try h.write("also-paused.txt")
        try await Task.sleep(for: .milliseconds(500))
        #expect(!c.events.contains { $0.path.contains("paused") })
        await m.resume()
        #expect(await m.state == .monitoring)
        let gap = c.gaps.first { $0.reason == .paused }
        #expect(gap?.endedAt != nil && gap?.reconciledChanges == 2)
        #expect(!c.events.contains { $0.path.contains("paused") })   // pause means: not recorded individually
        try h.write("after.txt")
        #expect(await waitUntil { c.has(.created, "after.txt") })
        await m.stop()
    }

    @Test func restartResumesFromCheckpointAndReplaysHistory() async throws {
        let h = try await MonitorHarness.make()
        try h.write("existing.txt"); try h.write("to-delete.txt")
        let c1 = OutputCollector()
        let m1 = h.makeMonitor(c1)
        await m1.start()
        try await Task.sleep(for: .milliseconds(300))
        await m1.stop()
        #expect(await h.database.loadCheckpoint(h.folder.id) != nil)

        // Changes while "FileGuard is not running":
        try h.write("offline-new.txt")
        try h.mv("existing.txt", "renamed-offline.txt")
        try h.rm("to-delete.txt")
        try await Task.sleep(for: .milliseconds(300))

        let c2 = OutputCollector()
        let m2 = h.makeMonitor(c2)
        await m2.start()
        #expect(await waitUntil {
            c2.has(.created, "offline-new.txt") && c2.has(.renamed, "renamed-offline.txt", previous: "existing.txt")
                && c2.has(.removed, "to-delete.txt")
        })
        // Replayed from FSEvents history ⇒ observed, not reconstructed by rescan:
        #expect(c2.events.first { $0.kind == .created }?.confidence == .observed)
        #expect(!c2.gaps.contains { $0.reason == .checkpointInvalid })
        await m2.stop()
    }

    @Test func pendingRemovalSurvivesRestart() async throws {
        let h = try await MonitorHarness.make()
        try h.write("x.txt")
        let c1 = OutputCollector()
        let m1 = h.makeMonitor(c1) { $0.removalGrace = 60 }   // long grace: still pending at stop
        await m1.start()
        try h.rm("x.txt")
        #expect(await waitUntil { await m1.pendingRemovalCount == 1 })
        await m1.stop()
        #expect(await h.database.loadCheckpoint(h.folder.id)?.pending.count == 1)
    }

    @Test func deletedRootBecomesUnavailableThenRecovers() async throws {
        let h = try await MonitorHarness.make()
        try h.write("keep.txt")
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        let aside = h.ws.url.appendingPathComponent("aside").path
        try FileManager.default.moveItem(atPath: h.root, toPath: aside)   // like unplugging/moving the folder
        #expect(await waitUntil { if case .unavailable = await m.state { return true }; return false })
        #expect(c.gaps.contains { $0.reason == .folderUnavailable && $0.endedAt == nil })
        #expect(!c.events.contains { $0.kind == .removed })   // NOT reported as deleted
        try FileManager.default.moveItem(atPath: aside, toPath: h.root)
        #expect(await waitUntil { await m.state == .monitoring })
        #expect(c.gaps.contains { $0.reason == .folderUnavailable && $0.endedAt != nil })
        try h.write("back.txt")
        #expect(await waitUntil { c.has(.created, "back.txt") })
        await m.stop()
    }

    @Test func unreadableSubfolderIsAGapNotACrash() async throws {
        let h = try await MonitorHarness.make()
        try h.write("locked/inner.txt")
        chmod(h.p("locked"), 0o000)
        defer { chmod(h.p("locked"), 0o755) }
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        #expect(await m.state == .monitoring)
        #expect(c.gaps.contains { $0.reason == .inaccessibleItems })
        try h.write("fine.txt")
        #expect(await waitUntil { c.has(.created, "fine.txt") })
        await m.stop()
    }

    @Test func symlinkOutsideIsNotFollowedAndExclusionsHold() async throws {
        let h = try await MonitorHarness.make()
        _ = symlink("/usr/share", h.p("to-usr-share"))
        try h.write(".DS_Store")
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start()
        #expect(await m.trackedItemCount == 2)   // root + symlink (target not traversed, .DS_Store excluded)
        try h.write(".DS_Store", "changed")
        try h.write("real.txt")
        #expect(await waitUntil { c.has(.created, "real.txt") })
        #expect(!c.events.contains { $0.path.contains(".DS_Store") })
        await m.stop()
    }

    @Test func monitoringNeverWritesInsideTheFolder() async throws {
        let h = try await MonitorHarness.make()
        try h.write("a/b/c.txt"); try h.write("d.txt")
        func fingerprint() throws -> [String: String] {
            var out: [String: String] = [:]
            let e = FileManager.default.enumerator(atPath: h.root)!
            for case let rel as String in e {
                let a = try FileManager.default.attributesOfItem(atPath: h.p(rel))
                out[rel] = "\(a[.size] ?? 0)|\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            }
            let r = try FileManager.default.attributesOfItem(atPath: h.root)
            out["."] = "\((r[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
            return out
        }
        let before = try fingerprint()
        let c = OutputCollector()
        let m = h.makeMonitor(c)
        await m.start(); await m.pause(); await m.resume()
        try await Task.sleep(for: .milliseconds(400))
        await m.stop()
        #expect(try fingerprint() == before)
        #expect(c.events.isEmpty)
    }
}

@Suite("MonitoringEngine integration", .serialized)
struct MonitoringEngineIntegrationTests {
    func makeEngine(_ ws: TemporaryWorkspace) throws -> (MonitoringEngine, AppConfiguration, FileGuardDatabase) {
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05
        o.monitor.removalGrace = testRemovalGrace
        o.monitor.tickInterval = .milliseconds(100)
        return (MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o), config, db)
    }

    @Test func addFolderValidation() async throws {
        let ws = try TemporaryWorkspace()
        let (engine, config, _) = try makeEngine(ws)
        await engine.start()
        #expect(await engine.currentStatus() == .notConfigured)
        let docs = ws.url.appendingPathComponent("Docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("Inner"), withIntermediateDirectories: true)
        try await engine.addFolder(at: docs)
        await #expect(throws: FileGuardError.folderAlreadyMonitored(displayName: "Docs")) { try await engine.addFolder(at: docs) }
        await #expect(throws: FileGuardError.self) { try await engine.addFolder(at: docs.appendingPathComponent("Inner")) }  // nested
        await #expect(throws: FileGuardError.self) { try await engine.addFolder(at: ws.url) }       // contains data dir + overlaps
        try config.prepareDataDirectory()
        await #expect(throws: FileGuardError.self) { try await engine.addFolder(at: config.dataDirectory) }
        await #expect(throws: FileGuardError.self) { try await engine.addFolder(at: URL(fileURLWithPath: "/")) }
        await #expect(throws: FileGuardError.self) { try await engine.addFolder(at: ws.url.appendingPathComponent("missing")) }
        await engine.stop()
    }

    @Test func eventsAreStoredBeforeBroadcastAndFoldersPersist() async throws {
        let ws = try TemporaryWorkspace()
        let (engine, _, history) = try makeEngine(ws)
        await engine.start()
        let folder = ws.url.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let added = try await engine.addFolder(at: folder)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        try Data("x".utf8).write(to: folder.appendingPathComponent("hello.txt"))
        #expect(await waitUntil { ((try? await history.recentEvents(limit: 10, offset: 0)) ?? []).contains { $0.path == "hello.txt" } })

        await engine.pause()
        #expect(await engine.currentStatus() == .paused)
        await engine.stop()

        // A new engine (next launch) restores the folder list and the paused state.
        let (engine2, _, _) = try makeEngine(ws)
        await engine2.start()
        #expect(await engine2.folderStatuses().map(\.folder.id) == [added.id])
        #expect(await engine2.currentStatus() == .paused)
        await engine2.resume()
        #expect(await waitUntil { await engine2.currentStatus() == .monitoring(folderCount: 1) })
        await engine2.removeFolder(id: added.id)
        #expect(await engine2.currentStatus() == .notConfigured)
        await engine2.stop()
    }
}


@Suite("MonitoringEngine relink", .serialized)
struct MonitoringEngineRelinkTests {
    @Test func relinkRestoresMonitoringOfAFolderThatCameBack() async throws {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.retryInterval = .seconds(3600); o.firstMaintenanceDelay = .seconds(3600)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
        await engine.start()
        let watched = ws.url.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let f = try await engine.addFolder(at: watched)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        let aside = ws.url.appendingPathComponent("Aside")
        try FileManager.default.moveItem(at: watched, to: aside)
        #expect(await waitUntil { if case .degraded = await engine.currentStatus() { return true }; return false })
        try FileManager.default.moveItem(at: aside, to: watched)
        try await engine.relinkFolder(id: f.id, to: watched)        // user chose the folder again
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        #expect(await engine.folderStatuses().map(\.folder.id) == [f.id])   // same folder, history continues
        try Data("x".utf8).write(to: watched.appendingPathComponent("after-relink.txt"))
        #expect(await waitUntil { ((try? await db.searchFiles(FileSearchQuery(text: "after-relink"))) ?? []).count == 1 })
        await engine.stop()
    }
}
