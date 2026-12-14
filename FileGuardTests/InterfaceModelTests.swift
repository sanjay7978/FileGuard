import Foundation
import Testing
@testable import FileGuard
@testable import FileGuardCore

/// Phase 4: the screens' view models and the queries behind them, against a real in-memory database.
@MainActor
@Suite("Interface models")
struct InterfaceModelTests {
    let folder = MonitoredFolder(id: UUID(), displayName: "W", path: "/W", addedAt: Date(timeIntervalSince1970: 0), origin: .live)
    let now = Date(timeIntervalSince1970: 1_900_000_000)

    func db(events n: Int = 0) async throws -> FileGuardDatabase {
        let db = try FileGuardDatabase.inMemory()
        try await db.upsertFolder(folder)
        if n > 0 {
            // Split into typed steps: Swift 6.1 (CI) couldn't type-check the one-expression version in time.
            var events: [FileEvent] = []
            for i in 0..<n {
                let kind: FileEventKind = i % 5 == 0 ? .removed : .created
                let confidence: Confidence = i % 7 == 0 ? .inferredLow : .observed
                let ext = i % 2 == 0 ? "pdf" : "txt"
                let at = now.addingTimeInterval(-Double(n - i) * 60)
                events.append(FileEvent(folderID: folder.id, kind: kind, confidence: confidence, path: "f\(i).\(ext)",
                                        itemKind: .file, identity: FileIdentity(device: 1, inode: UInt64(i + 1)),
                                        observedAt: at, origin: .live))
            }
            try await db.append(events)
        }
        return db
    }

    // MARK: Queries used by the dashboard and details

    @Test func histogramAndSummary() async throws {
        let d = try await db(events: 120)   // one per minute over the last 2 hours
        let buckets = try await d.activityHistogram(since: now.addingTimeInterval(-86_400), bucket: 3_600)
        #expect(buckets.reduce(0) { $0 + $1.count } == 120)
        #expect(Set(buckets.map(\.kind)) == [.created, .removed])
        let s = try await d.summary(since: now.addingTimeInterval(-3_600))
        #expect(s.eventsInWindow == 60 && s.removalsInWindow == 12)
        #expect(s.openGaps == 0)
    }

    @Test func eventToRecordLookupAndConfidenceFilter() async throws {
        let d = try await db(events: 14)
        let e = try #require(try await d.recentEvents(limit: 1, offset: 0).first)
        #expect(try await d.recordID(forEvent: e.id) != nil)
        #expect(try await d.recordID(forEvent: UUID()) == nil)
        let uncertain = try await d.events(matching: EventQuery(confidences: [.inferredLow], limit: 100))
        #expect(uncertain.count == 2 && uncertain.allSatisfy { $0.confidence == .inferredLow })
    }

    // MARK: Activity

    @Test func activityQueryReflectsFilters() {
        let m = ActivityModel()
        #expect(!m.hasFilters)
        m.kinds = [.removed]; m.folderID = folder.id; m.text = "report"; m.uncertainOnly = true
        m.dateRange = .custom; m.customFrom = now; m.customTo = now.addingTimeInterval(-3_600)   // reversed on purpose
        let q = m.query(limit: 10, offset: 0, now: now)
        #expect(q.kinds == [.removed] && q.folderID == folder.id && q.text == "report")
        #expect(q.from == now.addingTimeInterval(-3_600) && q.to == now)        // swapped into order
        #expect(q.confidences == [.inferredLow, .unknown])
        m.dateRange = .day
        #expect(m.query(limit: 1, offset: 0, now: now).from == now.addingTimeInterval(-86_400))
        m.resetFilters()
        #expect(!m.hasFilters)
    }

    @Test func activityPaginatesAndKeepsRowsOnLiveReload() async throws {
        let d = try await db(events: 450)
        let m = ActivityModel()
        await m.reload(d)
        #expect(m.events.count == ActivityModel.pageSize && m.canLoadMore)
        await m.loadMore(d)
        #expect(m.events.count == 400 && m.canLoadMore)
        await m.loadMore(d)
        #expect(m.events.count == 450 && !m.canLoadMore)
        #expect(Set(m.events.map(\.id)).count == 450)              // no duplicates across pages
        await m.reload(d)                                          // live refresh keeps what was shown
        #expect(m.events.count == 450)
        m.kinds = [.removed]
        await m.reload(d)
        #expect(m.events.allSatisfy { $0.kind == .removed } && m.events.count == 90)
    }

    // MARK: Search & details

    @Test func searchModelFindsFormerNames() async throws {
        let d = try await db()
        try await d.append([
            FileEvent(folderID: folder.id, kind: .created, confidence: .observed, path: "Assignment.pdf", itemKind: .file,
                      identity: .init(device: 1, inode: 9), observedAt: now, origin: .live),
            FileEvent(folderID: folder.id, kind: .moved, confidence: .inferredHigh, path: "College/DBMS.pdf", previousPath: "Assignment.pdf",
                      itemKind: .file, identity: .init(device: 1, inode: 9), observedAt: now.addingTimeInterval(5), origin: .live),
        ])
        let m = SearchModel()
        m.text = "assign"
        await m.run(d)
        #expect(m.results.count == 1 && m.results[0].record.currentPath == "College/DBMS.pdf")
        #expect(m.results[0].matchedPreviousNameOnly)
        let recordID = m.results[0].record.id
        m.text = "  "
        await m.run(d)
        #expect(m.results.isEmpty)

        let f = folder.id
        let detail = InvestigationModel(recordID: recordID)
        await detail.load(InvestigationEngine(database: d, folderRoot: { _ in nil }, folderName: { $0 == f ? "W" : "?" }))
        let inv = try #require(detail.investigation)
        #expect(inv.record.currentName == "DBMS.pdf")
        #expect(inv.previousNames == ["Assignment.pdf"])
        #expect(inv.steps.map(\.kind) == [.event(.created), .event(.moved)])
        #expect(inv.overallConfidence == .inferredHigh)
        if case .unverified = inv.verdict {} else { Issue.record("folder not monitored here: must not claim verification") }
    }

    @Test func detailVerifiesLocationOnDisk() async throws {
        let ws = FileManager.default.temporaryDirectory.appendingPathComponent("fg-detail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ws) }
        let root = canonicalPath(ws)
        let d = try await db()
        try await d.append([FileEvent(folderID: folder.id, kind: .created, confidence: .observed, path: "here.txt", itemKind: .file,
                                      identity: nil, observedAt: now, origin: .live)])
        let engine = InvestigationEngine(database: d, folderRoot: { _ in root })
        let detail = InvestigationModel(recordID: 1)
        await detail.load(engine)
        #expect(detail.investigation?.verdict == .notAtLastKnownPath(path: "here.txt"))   // recorded, not on disk: never claims it is there
        FileManager.default.createFile(atPath: root + "/here.txt", contents: Data())
        await detail.load(engine)
        #expect(detail.investigation?.verdict == .verifiedPresent(path: "here.txt"))
        #expect(detail.investigation?.verdict.revealablePath == "here.txt")
    }

    @Test func searchModelCombinesCriteria() async throws {
        let d = try await db()
        try await d.append([FileEvent(folderID: folder.id, kind: .created, confidence: .observed, path: "Docs/a.pdf", itemKind: .file,
                                      identity: .init(device: 1, inode: 70), observedAt: Date(), origin: .live),
                            FileEvent(folderID: folder.id, kind: .created, confidence: .observed, path: "Other/b.txt", itemKind: .file,
                                      identity: .init(device: 1, inode: 71), observedAt: Date(), origin: .live)])
        let m = SearchModel()
        #expect(!m.hasCriteria)
        m.pathContains = "Docs"
        await m.run(d)
        #expect(m.results.map(\.record.currentName) == ["a.pdf"] && m.searchedText.contains("Docs"))
        m.pathContains = ""; m.fileExtension = "txt"
        await m.run(d)
        #expect(m.results.map(\.record.currentName) == ["b.txt"])
        m.fileExtension = ""; m.seen = .day
        await m.run(d)
        #expect(m.results.count == 2)
    }

    @Test func dashboardModelLoads() async throws {
        let d = try await db(events: 30)
        let m = DashboardModel()
        await m.load(d, now: now)
        #expect(m.loaded && m.summary?.eventsInWindow == 30 && !m.buckets.isEmpty)
        m.range = .week
        await m.load(d, now: now)
        #expect(m.buckets.reduce(0) { $0 + $1.count } == 30)
    }

    // MARK: Navigation, onboarding, demo labelling

    @Test func sidebarMarksUnbuiltScreensWithTheirPhase() {
        #expect(SidebarItem.available.allSatisfy { $0.plannedPhase == nil })
        #expect(SidebarItem.comingLater.isEmpty)               // Phase 8 delivered the last planned screen
        #expect(SidebarItem.available.contains(.developer))
        #expect(SidebarItem.available.contains(.recovery))
        #expect(SidebarItem.available.contains(.incidents))
        #expect(Set(SidebarItem.available).isDisjoint(with: SidebarItem.comingLater))
    }

    @Test func demoHistoryIsAlwaysLabelled() async throws {
        let d = try FileGuardDatabase.inMemory()
        try await DemoData.seed(d, now: now)
        let all = try await d.recentEvents(limit: 1_000, offset: 0)
        #expect(all.count > 20)
        #expect(all.allSatisfy { $0.origin == .demo && $0.notes.first == "Demo data — not real activity" })
        #expect(all.allSatisfy { $0.folderID == MockMonitoringService.demoFolder.id })
        #expect(try await d.searchFiles(FileSearchQuery(text: "Assignment")).first?.record.currentPath == "Documents/College/DBMS_Assignment.pdf")
        #expect(try await d.recentGaps().allSatisfy { $0.detail.hasPrefix("Demo data") })
    }

    @Test func onboardingFindAndInspectNavigation() async throws {
        let suite = "fileguard.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let ws = FileManager.default.temporaryDirectory.appendingPathComponent("fg-nav-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: ws) }
        let config = AppConfiguration(dataDirectory: ws, demoMode: false)
        var o = MonitoringEngine.Options(); o.firstMaintenanceDelay = .seconds(3600)
        let env = AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: defaults), options: o)
        let app = AppModel(environment: env)
        await app.start()
        #expect(app.showOnboarding)                       // live, first run, no folders
        app.completeOnboarding()
        #expect(!app.showOnboarding && env.settings.hasCompletedOnboarding)

        app.find("report")
        #expect(app.selection == .search && app.pendingSearchText == "report")

        try await env.database.upsertFolder(folder)
        let e = FileEvent(folderID: folder.id, kind: .created, confidence: .observed, path: "x.txt", itemKind: .file,
                          identity: .init(device: 1, inode: 1), observedAt: now, origin: .live)
        try await env.database.append([e])
        await app.inspect(e)
        #expect(app.inspectedRecordID != nil && app.showInspector)
        await app.shutdown()
    }

    @Test func demoModeNeverShowsOnboardingAndSeedsLabelledData() async throws {
        let suite = "fileguard.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = AppEnvironment.demo(configuration: .init(dataDirectory: URL(fileURLWithPath: "/tmp/fg-demo-ui"), demoMode: true),
                                      settings: SettingsStore(defaults: defaults), interval: nil)
        let app = AppModel(environment: env)
        await app.start()
        #expect(!app.showOnboarding)
        #expect(app.totalEventCount > 20)
        #expect(app.recentEvents.allSatisfy { $0.origin == .demo })
        await app.shutdown()
    }
}
