import Foundation
import Testing
@testable import FileGuard
@testable import FileGuardCore

@MainActor
@Suite("AppModel")
struct AppModelTests {
    private func makeModel(demo: Bool) -> (AppModel, UserDefaults, String) {
        let suite = "fileguard.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let config = AppConfiguration(dataDirectory: URL(fileURLWithPath: "/tmp/fg-model-test"), demoMode: demo)
        let env = demo ? AppEnvironment.demo(configuration: config, settings: SettingsStore(defaults: defaults), interval: nil, seedHistory: false)
                       : AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: defaults))
        return (AppModel(environment: env), defaults, suite)
    }

    @Test func liveModelReportsNotConfigured() async {
        let (model, d, suite) = makeModel(demo: false); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        #expect(await eventually { model.status == .notConfigured })
        #expect(model.recentEvents.isEmpty)
        #expect(!model.isDemo)
    }

    @Test func demoEventsFlowIntoModelAndHistory() async throws {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
        let mock = try #require(model.environment.monitoring as? MockMonitoringService)
        await mock.emitDemoEvent()
        await mock.emitDemoEvent()
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == 2 })
        #expect(model.recentEvents.allSatisfy { $0.origin == .demo })
        #expect(model.recentEvents.first?.kind == .renamed)   // newest first
        #expect(await eventually { (try? await model.environment.history.count()) == 2 })
    }

    @Test func developerSessionCoversOnlyItsWindowAndDemoFoldersGetNoGit() async throws {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
        let mock = try #require(model.environment.monitoring as? MockMonitoringService)
        await mock.emitDemoEvent()                                     // before the session
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == 1 }, "count is \(model.totalEventCount)")
        try await Task.sleep(for: .milliseconds(20))
        let folder = try #require(model.folders.first?.folder.id)
        #expect(model.sessionFolders([folder]).first?.root == nil)     // demo folders are never read on disk
        #expect(await model.startSession(name: "Demo run", folderIDs: [folder], compareGit: true))
        #expect(model.activeSession?.name == "Demo run" && model.selectedSessionID == model.activeSession?.id)
        #expect(await !model.startSession(name: "second", folderIDs: [folder], compareGit: false))   // one at a time
        #expect(model.lastError != nil)
        await mock.emitDemoEvent()
        await mock.emitDemoEvent()
        // UI counters update in coalesced steps (≤0.5 s, Phase 9); shared CI runners are slow, so allow 5 s.
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == 3 }, "count is \(model.totalEventCount)")
        let id = try #require(model.activeSession?.id)
        await model.stopActiveSession()
        #expect(model.activeSession == nil && model.selection == .developer)
        let r = try await model.environment.sessions.report(id, folderNames: model.folderNames)
        #expect(r.events.count == 2 && r.events.allSatisfy { $0.origin == .demo })
        #expect(r.session.gitBaseline.isEmpty)                         // nothing to compare in a demo folder
        await model.deleteSession(id)
        #expect(try await model.environment.sessions.sessions().isEmpty)
    }

    @Test func startIsIdempotent() async throws {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        await model.start()
        let mock = try #require(model.environment.monitoring as? MockMonitoringService)
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
        await mock.emitDemoEvent()
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == 1 })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.totalEventCount == 1)   // not double-subscribed
    }

    @Test func pauseAndResume() async {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        #expect(await eventually { model.canTogglePause })
        await model.togglePause()
        #expect(await eventually { model.status == .paused })
        await model.togglePause()
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
    }

    @Test func clearHistoryEmptiesEverything() async throws {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        let mock = try #require(model.environment.monitoring as? MockMonitoringService)
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
        await mock.emitDemoEvent()
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == 1 })
        await model.clearHistory()
        #expect(model.recentEvents.isEmpty)
        #expect(try await model.environment.history.count() == 0)
    }

    @Test func recentEventsAreBounded() async throws {
        let (model, d, suite) = makeModel(demo: true); defer { d.removePersistentDomain(forName: suite) }
        await model.start()
        let mock = try #require(model.environment.monitoring as? MockMonitoringService)
        #expect(await eventually { model.status == .monitoring(folderCount: 1) })
        for _ in 0..<(AppModel.recentLimit + 20) { await mock.emitDemoEvent() }
        #expect(await eventually(timeout: .seconds(5)) { model.totalEventCount == AppModel.recentLimit + 20 })
        #expect(model.recentEvents.count == AppModel.recentLimit)
    }
}
