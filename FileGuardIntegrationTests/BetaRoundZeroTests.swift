import Foundation
import Testing
@testable import FileGuard
@testable import FileGuardCore

/// Internal beta round 0: the 10 tasks from docs/BETA_TESTING.md, performed on the real engine
/// (AppModel + FSEvents + SQLite + investigation + incidents) in a disposable workspace.
/// Results are recorded in docs/BETA_REPORT.md. Task 4 simulates "Move to Trash" as a move out of the
/// monitored folder (identical for FSEvents) so the user's real Trash is never touched.
@MainActor
@Suite("Beta round 0 — guide tasks", .serialized)
struct BetaRoundZeroTests {
    final class Session {
        let ws: TemporaryWorkspace
        let home: URL
        let outside: URL
        let defaults: UserDefaults
        let suite: String
        let config: AppConfiguration
        let notifier = RecordingNotifier()
        var options = MonitoringEngine.Options()
        var app: AppModel!

        init() throws {
            ws = try TemporaryWorkspace()
            home = ws.url.appendingPathComponent("FileGuardTestWorkspace", isDirectory: true)
            outside = ws.url.appendingPathComponent("Trash-like", isDirectory: true)
            suite = "fileguard.beta0.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suite)!
            config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
            options.monitor.latency = 0.05; options.monitor.removalGrace = testRemovalGrace; options.monitor.tickInterval = .milliseconds(100)
            options.firstMaintenanceDelay = .seconds(3600)
            for d in ["Desktop", "Documents/College", "Photos", "Projects/demo-app/src"] {
                try FileManager.default.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true)
            }
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data("%PDF".utf8).write(to: home.appendingPathComponent("Desktop/Assignment.pdf"))
            try Data("# Notes".utf8).write(to: home.appendingPathComponent("Documents/notes.md"))
            for i in 0..<50 { try Data("img\(i)".utf8).write(to: home.appendingPathComponent(String(format: "Photos/IMG_%04d.jpg", i))) }
        }

        deinit { defaults.removePersistentDomain(forName: suite) }

        @MainActor func launch() async {
            let env = AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: defaults),
                                          folderAccess: FolderAccessManager(securityScoped: false), options: options, notifier: notifier)
            app = AppModel(environment: env)
            await app.start()
        }

        func url(_ rel: String) -> URL { home.appendingPathComponent(rel) }
        func mv(_ a: String, _ b: String) throws { try FileManager.default.moveItem(at: url(a), to: url(b)) }
    }

    @Test func allTenGuideTasks() async throws {
        let s = try Session()
        let clock = ContinuousClock()
        let started = clock.now

        // Setup: first launch, onboarding, add the practice folder.
        await s.launch()
        let app = try #require(s.app)
        #expect(app.showOnboarding)
        app.completeOnboarding()
        await app.addFolder(s.home)
        #expect(await waitOnMain { app.status == .monitoring(folderCount: 1) })

        // Task 1 — rename a file, then move it into a subfolder.
        try s.mv("Desktop/Assignment.pdf", "Desktop/DBMS_Assignment.pdf")
        #expect(await waitOnMain { app.recentEvents.contains { $0.kind == .renamed && $0.path == "Desktop/DBMS_Assignment.pdf" } })
        try s.mv("Desktop/DBMS_Assignment.pdf", "Documents/College/DBMS_Assignment.pdf")
        #expect(await waitOnMain { app.recentEvents.contains { $0.kind == .moved && $0.path == "Documents/College/DBMS_Assignment.pdf" } })
        #expect(app.recentEvents.first { $0.kind == .renamed }?.confidence == .inferredHigh)   // "Inferred" badge

        // Task 2 — Find a File by the OLD name.
        let search = SearchModel()
        search.text = "Assignment.pdf"
        let t2 = clock.now
        await search.run(app.database)
        let findTime = clock.now - t2
        let hit = try #require(search.results.first)
        #expect(hit.record.currentPath == "Documents/College/DBMS_Assignment.pdf")
        #expect(hit.matchedNames.contains("Assignment.pdf"))                             // shown as "Previously named"

        // Task 3 — file details: verified location, timeline, evidence.
        let detail = InvestigationModel(recordID: hit.record.id)
        await detail.load(app.makeInvestigator())
        let inv = try #require(detail.investigation)
        #expect(inv.verdict == .verifiedPresent(path: "Documents/College/DBMS_Assignment.pdf"))
        #expect(inv.steps.count == 2 && inv.steps.allSatisfy { !$0.evidence.eventIDs.isEmpty })

        // Task 4 — "Move to Trash" (a move out of the folder).
        try FileManager.default.moveItem(at: s.url("Documents/notes.md"), to: s.outside.appendingPathComponent("notes.md"))
        #expect(await waitOnMain { app.recentEvents.contains { $0.kind == .removed && $0.path == "Documents/notes.md" } })
        let notesID = try #require(try await app.database.searchFiles(FileSearchQuery(text: "notes.md")).first?.record.id)
        let notes = InvestigationModel(recordID: notesID)
        await notes.load(app.makeInvestigator())
        if case .leftMonitoredFolder = notes.investigation?.verdict {} else { Issue.record("Task 4: expected 'left the monitored folder', got \(String(describing: notes.investigation?.verdict))") }
        #expect(!(notes.investigation?.verdict.headline.lowercased().contains("delet") ?? true))

        // Task 5 — save a document the way Cocoa apps do (atomic write = write temp + swap).
        try Data("v1".utf8).write(to: s.url("Documents/report.txt"))
        #expect(await waitOnMain { app.recentEvents.contains { $0.path == "Documents/report.txt" } })
        try Data("v2 — saved by an app".utf8).write(to: s.url("Documents/report.txt"), options: .atomic)
        #expect(await waitOnMain { app.recentEvents.contains { $0.path == "Documents/report.txt" && ($0.kind == .replaced || $0.kind == .modified) } })
        let saveKind = app.recentEvents.first { $0.path == "Documents/report.txt" }?.kind

        // Task 6 — pause, change something, resume → a gap with a count.
        await app.togglePause()
        #expect(await waitOnMain { app.status == .paused })
        try Data("while paused".utf8).write(to: s.url("Documents/while-paused.txt"))
        await app.togglePause()
        #expect(await waitOnMain { app.gaps.contains { $0.reason == .paused && $0.endedAt != nil && $0.reconciledChanges == 1 } })

        // Task 7 — move 60+ files to the "Trash" at once → one incident, one alert.
        let before = await s.notifier.count
        for i in 0..<50 { try FileManager.default.moveItem(at: s.url(String(format: "Photos/IMG_%04d.jpg", i)), to: s.outside.appendingPathComponent(String(format: "IMG_%04d.jpg", i))) }
        for i in 0..<12 {
            try Data("x".utf8).write(to: s.url("Desktop/old\(i).txt"))
        }
        // Checked in the database (the system of record): the 50-item live feed is updated in coalesced steps.
        #expect(await waitOnMain { ((try? await app.database.searchFiles(FileSearchQuery(text: "old11.txt"))) ?? []).count == 1 })
        for i in 0..<12 { try FileManager.default.moveItem(at: s.url("Desktop/old\(i).txt"), to: s.outside.appendingPathComponent("old\(i).txt")) }
        // Wait until ALL 62 removals (50 photos + 12 desktop files) are in the one incident before reviewing it. Waiting
        // only for ">= 50" raced: the last removals could arrive after the review and the threshold change below,
        // correctly opening a second incident (found in Phase 9).
        #expect(await waitOnMain(timeout: .seconds(15)) { app.openIncidentCount == 1 && (app.incidents.first?.affectedCount ?? 0) >= 62 })
        let incident = try #require(app.incidents.first)
        #expect(incident.rule == .bulkRemoval && incident.explanation.contains("moved out of the folder (often to the Trash)"))
        #expect(await s.notifier.count - before == 1)

        // Task 8 — review it (Reviewed) and confirm it leaves the Open list.
        await app.markReviewed(incident.id, note: "beta round 0: cleaning up photos")
        #expect(await waitOnMain { app.openIncidentCount == 0 })

        // Task 9 — change a threshold and see new activity follow it.
        var settings = app.detectionSettings
        settings.bulkRemoval = .init(count: 10, windowSeconds: 30)
        await app.updateDetectionSettings(settings)
        for i in 0..<12 { try Data("y".utf8).write(to: s.url("Projects/demo-app/src/tmp\(i).swift")) }
        #expect(await waitOnMain { app.recentEvents.contains { $0.path == "Projects/demo-app/src/tmp11.swift" } })
        for i in 0..<12 { try FileManager.default.removeItem(at: s.url("Projects/demo-app/src/tmp\(i).swift")) }
        #expect(await waitOnMain(timeout: .seconds(15)) { app.openIncidentCount == 1 && app.incidents.first?.thresholdDescription == "10 files within 30 seconds" })
        #expect(await s.notifier.count == 2)   // round-0 finding: alerts again because task 7's incident was reviewed

        // Task 10 — quit, change files while closed, reopen.
        let eventsBefore = app.totalEventCount
        await app.shutdown()
        try Data("made while FileGuard was closed".utf8).write(to: s.url("Desktop/offline.txt"))
        try s.mv("Documents/College/DBMS_Assignment.pdf", "Documents/College/DBMS_Final.pdf")
        await s.launch()
        let again = try #require(s.app)
        #expect(!again.showOnboarding)
        #expect(await waitOnMain { again.recentEvents.contains { $0.path == "Desktop/offline.txt" } && again.recentEvents.contains { $0.path == "Documents/College/DBMS_Final.pdf" } })
        #expect(again.totalEventCount > eventsBefore)
        let final = try #require(try await again.database.searchFiles(FileSearchQuery(text: "Assignment.pdf")).first)
        #expect(final.record.currentPath == "Documents/College/DBMS_Final.pdf")      // still found by its FIRST name
        if again.incidents.count != 2 {   // diagnostics for an intermittent failure (see PROJECT_STATE)
            let after = (try? await again.database.events(matching: EventQuery(from: Date(timeIntervalSinceNow: -30), limit: 200))) ?? []
            print("[beta0-diag] incidents: \(again.incidents.map { "\($0.rule.rawValue) n=\($0.affectedCount) \($0.status.rawValue) opened=\($0.openedAt.timeIntervalSince1970) samples=\($0.samplePaths.prefix(3))" })")
            print("[beta0-diag] recent events: \(after.prefix(40).map { "\($0.kind.rawValue) \($0.path) \($0.confidence.rawValue) src=\($0.sourceEventIDs.count) at=\($0.observedAt.timeIntervalSince1970)" })")
            print("[beta0-diag] gaps: \(again.gaps.prefix(5).map { "\($0.reason.rawValue) \($0.detail.prefix(80))" })")
        }
        #expect(again.incidents.count == 2, "\(again.incidents.map { "\($0.rule.rawValue) n=\($0.affectedCount) \($0.status.rawValue)" })")

        // Resource use for the whole session (test process: engine + database + models).
        var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
        let cpu = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6 + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
        print("[beta0] tasks 1–10 passed in \(clock.now - started); find-by-old-name query \(findTime); task 5 recorded as \(String(describing: saveKind)); alerts \(await s.notifier.count); process CPU \(String(format: "%.2f", cpu)) s; peak RSS \(ru.ru_maxrss / 1_048_576) MB")
        await again.shutdown()
    }
}
