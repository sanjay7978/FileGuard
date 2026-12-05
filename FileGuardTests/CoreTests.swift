import Foundation
import Testing
@testable import FileGuardCore

/// Polls `condition` until true or the bounded timeout expires. Avoids fixed sleeps in async tests.
@MainActor
func eventually(timeout: Duration = .seconds(2), _ condition: @MainActor () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

func makeEvent(_ n: Int, origin: DataOrigin = .live) -> FileEvent {
    FileEvent(folderID: UUID(), kind: .created, confidence: .observed, path: "f\(n).txt",
              observedAt: Date(timeIntervalSince1970: TimeInterval(n)), origin: origin)
}

@Suite("Domain models")
struct DomainModelTests {
    @Test func confidenceOrderingIsStrongestFirst() {
        #expect(Confidence.observed < .inferredHigh)
        #expect(Confidence.inferredHigh < .inferredLow)
        #expect(Confidence.inferredLow < .unknown)
        #expect(Confidence.allCases.sorted() == [.observed, .inferredHigh, .inferredLow, .unknown])
    }

    @Test func removedIsNeverDescribedAsDeleted() {
        // ADR-0002: a removed path is not proof of permanent deletion.
        #expect(!FileEventKind.removed.displayName.lowercased().contains("delet"))
    }

    @Test func everyEventKindHasADisplayName() {
        for kind in FileEventKind.allCases { #expect(!kind.displayName.isEmpty) }
    }

    @Test func eventKindRawValuesMatchPoCVocabulary() {
        #expect(FileEventKind.movedIntoScope.rawValue == "moved-into-scope")
        #expect(Confidence.inferredHigh.rawValue == "inferred-high")
    }

    @Test func fileEventRoundTripsThroughJSON() throws {
        let e = FileEvent(folderID: UUID(), kind: .renamed, confidence: .inferredHigh, path: "b.txt",
                          previousPath: "a.txt", itemKind: .file, identity: FileIdentity(device: 1, inode: 42),
                          observedAt: Date(timeIntervalSince1970: 1000), sourceEventIDs: [7, 8],
                          notes: ["same inode"], origin: .live)
        let decoded = try JSONDecoder().decode(FileEvent.self, from: JSONEncoder().encode(e))
        #expect(decoded == e)
    }

    @Test(arguments: [
        (MonitoringStatus.notConfigured, "shield.slash"),
        (.monitoring(folderCount: 2), "checkmark.shield"),
        (.paused, "pause.circle"),
        (.degraded(reason: "x"), "exclamationmark.shield"),
    ])
    func statusSymbols(status: MonitoringStatus, symbol: String) {
        #expect(status.symbolName == symbol)
    }

    @Test func statusTitlesPluralize() {
        #expect(MonitoringStatus.monitoring(folderCount: 1).title == "Monitoring 1 folder")
        #expect(MonitoringStatus.monitoring(folderCount: 3).title == "Monitoring 3 folders")
        #expect(MonitoringStatus.paused.isPaused)
        #expect(!MonitoringStatus.notConfigured.isPaused)
    }
}

@Suite("AppConfiguration")
struct AppConfigurationTests {
    let config = AppConfiguration(dataDirectory: URL(fileURLWithPath: "/tmp/fg-test/data"), demoMode: false)

    @Test func demoFlagParsedFromArguments() throws {
        #expect(try AppConfiguration.standard(arguments: ["FileGuard", "--demo"]).demoMode)
        #expect(try !AppConfiguration.standard(arguments: ["FileGuard"]).demoMode)
    }

    @Test func databaseLivesInDataDirectory() {
        #expect(config.databaseURL.path == "/tmp/fg-test/data/history.sqlite")
    }

    @Test func detectsPathsInsideDataDirectory() {
        #expect(config.isInsideDataDirectory(URL(fileURLWithPath: "/tmp/fg-test/data/history.sqlite")))
        #expect(!config.isInsideDataDirectory(URL(fileURLWithPath: "/tmp/fg-test/database")))   // prefix trap
    }

    @Test func detectsFoldersThatWouldContainDataDirectory() {
        #expect(config.folderContainsDataDirectory(URL(fileURLWithPath: "/tmp/fg-test")))
        #expect(config.folderContainsDataDirectory(URL(fileURLWithPath: "/")))
        #expect(!config.folderContainsDataDirectory(URL(fileURLWithPath: "/tmp/fg-test/dat")))
    }
}

@Suite("FileGuardError")
struct ErrorTests {
    @Test func userFacingMessagesExist() {
        let errors: [FileGuardError] = [
            .applicationSupportUnavailable(underlying: "x"), .folderInaccessible(displayName: "Docs"),
            .bookmarkStale(displayName: "Docs"), .bookmarkCreationFailed(underlying: "x"),
            .monitoringUnavailable(reason: "r"), .storageFailure(underlying: "x"), .invalidConfiguration("c"),
        ]
        for e in errors { #expect(e.errorDescription?.isEmpty == false) }
        #expect(FileGuardError.folderInaccessible(displayName: "Docs").recoverySuggestion != nil)
    }
}

@Suite("SettingsStore")
struct SettingsStoreTests {
    private func makeStore() -> (SettingsStore, UserDefaults, String) {
        let suite = "fileguard.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (SettingsStore(defaults: defaults), defaults, suite)
    }

    @Test func defaults() {
        let (s, d, suite) = makeStore(); defer { d.removePersistentDomain(forName: suite) }
        #expect(s.historyRetentionDays == SettingsStore.defaultRetentionDays)
        #expect(s.showActivityCountInMenuBar)
        #expect(s.notificationsEnabled)
    }

    @Test func retentionIsClamped() {
        let (s, d, suite) = makeStore(); defer { d.removePersistentDomain(forName: suite) }
        s.historyRetentionDays = 0
        #expect(s.historyRetentionDays == 1)
        s.historyRetentionDays = 99_999
        #expect(s.historyRetentionDays == SettingsStore.retentionRange.upperBound)
    }

    @Test func persistsAndResets() {
        let (s, d, suite) = makeStore(); defer { d.removePersistentDomain(forName: suite) }
        s.showActivityCountInMenuBar = false
        #expect(SettingsStore(defaults: d).showActivityCountInMenuBar == false)
        s.resetToDefaults()
        #expect(s.showActivityCountInMenuBar)
    }
}

@Suite("InMemoryHistoryStore")
struct HistoryStoreTests {
    @Test func newestFirstPagination() async {
        let store = InMemoryHistoryStore()
        await store.append((0..<10).map { makeEvent($0) })
        let page1 = await store.recentEvents(limit: 3, offset: 0).map(\.path)
        let page2 = await store.recentEvents(limit: 3, offset: 3).map(\.path)
        #expect(page1 == ["f9.txt", "f8.txt", "f7.txt"])
        #expect(page2 == ["f6.txt", "f5.txt", "f4.txt"])
        #expect(await store.recentEvents(limit: 5, offset: 8).map(\.path) == ["f1.txt", "f0.txt"])
    }

    @Test func invalidPagingReturnsEmpty() async {
        let store = InMemoryHistoryStore()
        await store.append([makeEvent(1)])
        #expect(await store.recentEvents(limit: 0, offset: 0).isEmpty)
        #expect(await store.recentEvents(limit: 5, offset: 1).isEmpty)
        #expect(await store.recentEvents(limit: 5, offset: -1).isEmpty)
    }

    @Test func capacityEvictsOldest() async {
        let store = InMemoryHistoryStore(capacity: 5)
        await store.append((0..<12).map { makeEvent($0) })
        #expect(await store.count() == 5)
        #expect(await store.recentEvents(limit: 10, offset: 0).last?.path == "f7.txt")
    }

    @Test func removeAll() async {
        let store = InMemoryHistoryStore()
        await store.append([makeEvent(1), makeEvent(2)])
        await store.removeAll()
        #expect(await store.count() == 0)
    }
}

@Suite("Broadcast")
struct BroadcastTests {
    @Test func replaysLatestToNewSubscribers() async {
        let b = Broadcast<Int>(replayLatest: true)
        b.send(1); b.send(2)
        var it = b.stream().makeAsyncIterator()
        #expect(await it.next() == 2)
    }

    @Test func deliversToAllSubscribers() async {
        let b = Broadcast<Int>(replayLatest: false)
        var a = b.stream().makeAsyncIterator()
        var c = b.stream().makeAsyncIterator()
        b.send(7)
        #expect(await a.next() == 7)
        #expect(await c.next() == 7)
    }

    @Test func finishEndsStreams() async {
        let b = Broadcast<Int>(replayLatest: false)
        var it = b.stream().makeAsyncIterator()
        b.finish()
        #expect(await it.next() == nil)
        #expect(b.subscriberCount == 0)
    }

    @Test func boundedBufferDropsOldest() async {
        let b = Broadcast<Int>(replayLatest: false, bufferSize: 2)
        var it = b.stream().makeAsyncIterator()
        for i in 1...5 { b.send(i) }
        #expect(await it.next() == 4)
        #expect(await it.next() == 5)
    }
}

@Suite("Monitoring services")
struct MonitoringServiceTests {
    @Test func mockRefusesRealFoldersInDemoMode() async {
        let s = MockMonitoringService(interval: nil)
        await #expect(throws: FileGuardError.unsupportedInDemoMode) {
            try await s.addFolder(at: URL(fileURLWithPath: "/tmp"))
        }
    }

    @Test func mockPauseRecordsADemoGap() async {
        let s = MockMonitoringService(interval: nil)
        await s.start()
        await s.pause()
        #expect(await s.recentGaps().first?.reason == .paused)
    }

    @Test func mockEventsAreAlwaysMarkedDemo() async {
        let s = MockMonitoringService(interval: nil)
        await s.start()
        for _ in 0..<12 {
            let e = await s.emitDemoEvent()
            #expect(e?.origin == .demo)
        }
    }

    @Test func mockEmitsNothingWhilePaused() async {
        let s = MockMonitoringService(interval: nil)
        await s.start()
        await s.pause()
        #expect(await s.currentStatus() == .paused)
        #expect(await s.emitDemoEvent() == nil)
        await s.resume()
        #expect(await s.emitDemoEvent() != nil)
    }

    @Test func mockEventsReachSubscribers() async {
        let s = MockMonitoringService(interval: nil)
        var it = s.events().makeAsyncIterator()
        await s.start()
        let sent = await s.emitDemoEvent()
        #expect(await it.next()?.first == sent)
    }

    @Test func mockTickerEmitsOnItsOwn() async {
        let s = MockMonitoringService(interval: .milliseconds(20))
        var it = s.events().makeAsyncIterator()
        await s.start()
        #expect(await it.next()?.first?.origin == .demo)
        await s.stop()
    }
}

@Suite("AppEnvironment")
struct AppEnvironmentTests {
    let dir = URL(fileURLWithPath: "/tmp/fg-env-test")

    @Test func liveUsesMonitoringEngine() {
        let env = AppEnvironment.make(configuration: .init(dataDirectory: dir, demoMode: false))
        #expect(env.monitoring is MonitoringEngine)
        #expect(!env.isDemo)
    }

    @Test func demoUsesMockMonitoring() {
        let env = AppEnvironment.make(configuration: .init(dataDirectory: dir, demoMode: true))
        #expect(env.monitoring is MockMonitoringService)
        #expect(env.isDemo)
    }
}
