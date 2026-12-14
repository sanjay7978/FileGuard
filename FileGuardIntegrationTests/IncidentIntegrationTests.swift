import Foundation
import Testing
@testable import FileGuard
@testable import FileGuardCore

@Suite("Incidents integration", .serialized)
struct IncidentIntegrationTests {
    @Test func schemaV2MigrationPreservesExistingHistory() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("h.sqlite")
        let f = MonitoredFolder(displayName: "W", path: "/W", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
        do {
            let v1 = try FileGuardDatabase.open(at: url, migrator: Migrator([Schema.v1]))   // a Phase 3–5 database
            try await v1.upsertFolder(f)
            try await v1.append([FileEvent(folderID: f.id, kind: .created, confidence: .observed, path: "keep.txt", itemKind: .file,
                                           identity: .init(device: 1, inode: 1), observedAt: Date(), origin: .live)])
            #expect(await v1.schemaVersion == 1)
        }
        let v2 = try FileGuardDatabase.open(at: url)
        #expect(await v2.schemaVersion == Schema.migrations.count)
        #expect(try await v2.count() == 1)
        #expect(try await v2.searchFiles(FileSearchQuery(text: "keep")).count == 1)
        let i = Incident(folderID: f.id, rule: .bulkRemoval, severity: .medium, openedAt: Date(), title: "t", explanation: "e")
        try await v2.upsertIncident(i, evidence: [UUID()])
        #expect(try await v2.incident(id: i.id)?.title == "t")
        #expect(try await v2.integrityProblems().isEmpty)
    }

    /// Real FSEvents: a normal editing session stays quiet; deleting 120 files quickly opens ONE incident and alerts once.
    @Test func realBulkDeletionVersusNormalWork() async throws {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let watched = ws.url.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        for i in 0..<120 { try Data("img\(i)".utf8).write(to: watched.appendingPathComponent("IMG_\(i).heic")) }
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        let notifier = RecordingNotifier()
        let incidents = IncidentService(database: db, notifier: notifier)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false),
                                      options: o, incidents: incidents)
        await engine.start()
        try await engine.addFolder(at: watched)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })

        // Normal work: edit a few files, add a couple, rename one.
        for i in 0..<10 { try Data("edit\(i)".utf8).write(to: watched.appendingPathComponent("IMG_\(i).heic")) }
        try Data("new".utf8).write(to: watched.appendingPathComponent("new.heic"))
        try FileManager.default.moveItem(at: watched.appendingPathComponent("new.heic"), to: watched.appendingPathComponent("renamed.heic"))
        try await Task.sleep(for: .seconds(1.5))
        #expect(await incidents.incidents().isEmpty)
        #expect(await notifier.count == 0)

        // Unusual: 120 files deleted within a couple of seconds.
        for i in 0..<120 { try FileManager.default.removeItem(at: watched.appendingPathComponent("IMG_\(i).heic")) }
        #expect(await waitUntil(timeout: .seconds(15)) { await incidents.incidents().first?.affectedCount == 120 })
        let all = await incidents.incidents()
        #expect(all.count == 1 && all[0].rule == .bulkRemoval)
        #expect(all[0].explanation.contains("120 unlinked"))
        #expect(try await db.evidenceCount(forIncident: all[0].id) == 120)
        #expect(await notifier.count == 1)
        await engine.stop()
    }
}

/// Main-actor polling for tests that observe AppModel (bounded; never a fixed sleep).
@MainActor
func waitOnMain(timeout: Duration = .seconds(10), _ condition: @MainActor () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return await condition()
}

/// MVP integration review, automated: one user session through AppModel with the real engine, FSEvents,
/// SQLite, investigation and incidents — exactly the path a beta tester will take.
@MainActor
@Suite("MVP smoke test", .serialized)
struct MVPSmokeTests {
    @Test func fullUserJourney() async throws {
        let ws = try TemporaryWorkspace()
        let suite = "fileguard.mvp.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)
        let notifier = RecordingNotifier()
        let env = AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: defaults),
                                      folderAccess: FolderAccessManager(securityScoped: false), options: o, notifier: notifier)
        let app = AppModel(environment: env)

        // 1. First launch: onboarding, nothing monitored.
        await app.start()
        #expect(app.showOnboarding)
        #expect(await waitOnMain { app.status == .notConfigured })   // status arrives via an async stream
        app.completeOnboarding()

        // 2. Add a folder.
        let home = ws.url.appendingPathComponent("Workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Desktop"), withIntermediateDirectories: true)
        await app.addFolder(home)
        #expect(app.lastError == nil)
        #expect(await waitOnMain { app.status == .monitoring(folderCount: 1) })

        // 3. The spec story: create, rename, move.
        try Data("%PDF".utf8).write(to: home.appendingPathComponent("Desktop/Assignment.pdf"))
        try await Task.sleep(for: .milliseconds(400))
        try FileManager.default.moveItem(at: home.appendingPathComponent("Desktop/Assignment.pdf"), to: home.appendingPathComponent("Desktop/DBMS_Assignment.pdf"))
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents/College"), withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(400))
        try FileManager.default.moveItem(at: home.appendingPathComponent("Desktop/DBMS_Assignment.pdf"), to: home.appendingPathComponent("Documents/College/DBMS_Assignment.pdf"))

        // 4. Activity shows it, Find a File finds it by the OLD name, Investigation verifies where it is.
        #expect(await waitOnMain { app.recentEvents.contains { $0.kind == .moved && $0.path == "Documents/College/DBMS_Assignment.pdf" } })
        let search = SearchModel()
        search.text = "Assignment.pdf"
        await search.run(app.database)
        let hit = try #require(search.results.first)
        #expect(hit.record.currentPath == "Documents/College/DBMS_Assignment.pdf")
        let inv = InvestigationModel(recordID: hit.record.id)
        await inv.load(app.makeInvestigator())
        #expect(inv.investigation?.verdict == .verifiedPresent(path: "Documents/College/DBMS_Assignment.pdf"))

        // 5. Something unusual: 70 files vanish at once → one incident, one alert, explained.
        for i in 0..<70 { try Data("\(i)".utf8).write(to: home.appendingPathComponent("Desktop/junk_\(i).txt")) }
        #expect(await waitOnMain { app.totalEventCount >= 73 })
        for i in 0..<70 { try FileManager.default.removeItem(at: home.appendingPathComponent("Desktop/junk_\(i).txt")) }
        #expect(await waitOnMain(timeout: .seconds(15)) { app.openIncidentCount == 1 && app.incidents.first?.affectedCount == 70 })
        let incident = try #require(app.incidents.first)
        #expect(incident.rule == .bulkRemoval && incident.affectedCount == 70)
        #expect(await notifier.count == 1)

        // 6. Review it: dismiss and ignore that location.
        await app.dismiss(incident.id, note: "cleanup", ignoreLocation: commonLocation(of: incident.samplePaths))
        #expect(await waitOnMain { app.openIncidentCount == 0 })
        #expect(app.detectionSettings.exclusions.contains("Desktop"))

        // 7. Pause / resume through the UI model.
        await app.togglePause()
        #expect(await waitOnMain { app.status == .paused })
        await app.togglePause()
        #expect(await waitOnMain { app.status == .monitoring(folderCount: 1) })

        // 8. Restart: history, incidents and the folder survive.
        await app.shutdown()
        let env2 = AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: defaults),
                                       folderAccess: FolderAccessManager(securityScoped: false), options: o, notifier: notifier)
        let app2 = AppModel(environment: env2)
        await app2.start()
        #expect(!app2.showOnboarding)
        #expect(app2.totalEventCount >= 143)
        #expect(app2.incidents.count == 1 && app2.incidents[0].status == .dismissed)
        #expect(await waitOnMain { app2.status == .monitoring(folderCount: 1) })
        await app2.shutdown()
    }
}
