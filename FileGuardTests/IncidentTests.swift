import Foundation
import Testing
@testable import FileGuardCore

/// Synthetic workloads for the detector. Times are observation times, so every run is deterministic.
struct Workload {
    let folder: MonitoredFolder.ID
    let t0: Date
    private(set) var events: [FileEvent] = []
    private var n = 0

    init(folder: MonitoredFolder.ID, t0: Date = Date(timeIntervalSince1970: 2_000_000_000)) {
        self.folder = folder
        self.t0 = t0
    }

    mutating func add(_ kind: FileEventKind, _ path: String, prev: String? = nil, at s: Double, flags: FSEventFlags? = nil, origin: DataOrigin = .live) {
        n += 1
        events.append(FileEvent(folderID: folder, kind: kind, confidence: .observed, path: path, previousPath: prev, itemKind: .file,
                                identity: FileIdentity(device: 1, inode: UInt64(n)), observedAt: t0.addingTimeInterval(s),
                                sourceEventIDs: [UInt64(n)], origin: origin, rawFlags: (flags ?? (kind == .removed ? [.removed] : [])).rawValue))
    }

    /// `count` events of `kind` spread evenly over `seconds`, starting at `start`.
    mutating func burst(_ kind: FileEventKind, count: Int, over seconds: Double, start: Double = 0, dir: String = "d",
                        flags: FSEventFlags? = nil) {
        for i in 0..<count {
            let at = start + (count == 1 ? 0 : seconds * Double(i) / Double(count - 1))
            if kind == .renamed { add(.renamed, "\(dir)/new_\(i).txt", prev: "\(dir)/old_\(i).txt", at: at) } else {
                add(kind, "\(dir)/f\(i).dat", at: at, flags: flags)
            }
        }
    }
}

@Suite("IncidentDetector — normal workloads stay quiet")
struct NormalWorkloadTests {
    let folder = UUID()
    func run(_ w: Workload, settings: DetectionSettings = .default) -> [IncidentUpdate] {
        var d = IncidentDetector(settings: settings)
        // Feed in realistic small batches (as FSEvents would).
        var out: [IncidentUpdate] = []
        for chunk in stride(from: 0, to: w.events.count, by: 7).map({ Array(w.events[$0..<min($0 + 7, w.events.count)]) }) {
            out += d.ingest(chunk) { _ in "Projects" }.map(\.0)
        }
        return out
    }

    @Test func developerEditingSession() {
        var w = Workload(folder: folder)
        for i in 0..<40 { w.add(.modified, "src/file\(i % 8).swift", at: Double(i) * 30) }   // 40 saves over 20 min
        for i in 0..<5 { w.add(.created, "src/new\(i).swift", at: 100 + Double(i)) }
        w.add(.renamed, "src/Renamed.swift", prev: "src/Old.swift", at: 300)
        w.add(.removed, "src/dead.swift", at: 400)
        #expect(run(w).isEmpty)
    }

    @Test func photoImportOfManyNewFiles() {
        var w = Workload(folder: folder)
        w.burst(.created, count: 800, over: 20, dir: "Photos/2026")        // creations are never an alert by themselves
        #expect(run(w).isEmpty)
    }

    @Test func smallCleanupAndGitCheckout() {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 30, over: 20, dir: "Downloads")            // 30 < 50
        w.burst(.modified, count: 150, over: 15, start: 600, dir: "repo")   // 150 < 200
        w.burst(.renamed, count: 40, over: 30, start: 1200, dir: "notes")   // 40 < 50
        #expect(run(w).isEmpty)
    }

    @Test func removalsSpreadOutDoNotTrigger() {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 60, over: 120)                            // never 50 within 30 s
        #expect(run(w).isEmpty)
    }

    @Test func excludedLocationsNeverAlert() {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 500, over: 5, dir: "app/node_modules/pkg")
        w.burst(.modified, count: 400, over: 10, start: 100, dir: ".git/objects")
        #expect(run(w).isEmpty)
    }

    @Test func demoEventsAreIgnored() {
        var w = Workload(folder: folder)
        for i in 0..<100 { w.add(.removed, "x/\(i)", at: Double(i) * 0.1, origin: .demo) }
        #expect(run(w).isEmpty)
    }

    @Test func disabledRuleStaysQuiet() {
        var s = DetectionSettings.default
        s.bulkRemoval.enabled = false
        var w = Workload(folder: folder)
        w.burst(.removed, count: 300, over: 5)
        #expect(run(w, settings: s).isEmpty)
    }
}

@Suite("IncidentDetector — unusual workloads")
struct UnusualWorkloadTests {
    let folder = UUID()

    func run(_ w: Workload, settings: DetectionSettings = .default, batch: Int = 25,
             baseline: IncidentDetector.Baseline? = nil) -> (updates: [IncidentUpdate], evidence: [UUID: Set<UUID>]) {
        var d = IncidentDetector(settings: settings)
        if let baseline { d.setBaseline(baseline, for: folder) }
        var out: [IncidentUpdate] = []
        var ev: [UUID: Set<UUID>] = [:]
        for chunk in stride(from: 0, to: w.events.count, by: batch).map({ Array(w.events[$0..<min($0 + batch, w.events.count)]) }) {
            for (u, e) in d.ingest(chunk, folderName: { _ in "Photos" }) {
                out.append(u)
                ev[u.incident.id, default: []].formUnion(e)
            }
        }
        return (out, ev)
    }

    func opened(_ u: [IncidentUpdate]) -> [Incident] {
        u.compactMap { if case .opened(let i) = $0 { return i }; return nil }
    }

    func latest(_ u: [IncidentUpdate], _ id: UUID) -> Incident? { u.last { $0.incident.id == id }?.incident }

    @Test func specExampleFiftyRemovalsInThirtySeconds() throws {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 50, over: 29)
        let r = run(w)
        let incidents = opened(r.updates)
        #expect(incidents.count == 1)
        let i = try #require(latest(r.updates, incidents[0].id))
        #expect(i.rule == .bulkRemoval && i.affectedCount == 50 && i.severity == .medium)
        #expect(i.samplePaths.count == 50 && i.samplePaths.first == "d/f0.dat")
        #expect(r.evidence[i.id]?.count == 50)                               // every affected event is evidence
        #expect(i.explanation.contains("50 files left") && i.explanation.contains("Threshold: 50 files within 30 seconds"))
        #expect(i.explanation.contains("not that the data is permanently gone"))
    }

    @Test func fortyNineIsBelowTheThreshold() {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 49, over: 10)
        #expect(opened(run(w).updates).isEmpty)
    }

    @Test func aLargeDeletionIsOneGroupedIncident() throws {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 2_000, over: 40, flags: [.renamed])         // e.g. a folder emptied to the Trash
        let r = run(w)
        let incidents = opened(r.updates)
        #expect(incidents.count == 1)                                        // grouped, not 40 incidents
        let i = try #require(latest(r.updates, incidents[0].id))
        #expect(i.affectedCount == 2_000 && i.severity == .high)
        #expect(i.samplePaths.count == Incident.sampleLimit)
        #expect(r.evidence[i.id]?.count == 2_000)
        #expect(i.explanation.contains("2000 moved out of the folder (often to the Trash)"))
        #expect(r.updates.contains { if case .grew(_, true) = $0 { return true }; return false })   // escalated medium → high
    }

    @Test func separateBurstsAfterAQuietPeriodAreSeparateIncidents() {
        var w = Workload(folder: folder)
        w.burst(.removed, count: 60, over: 10, dir: "a")
        w.burst(.removed, count: 60, over: 10, start: 900, dir: "b")         // 15 min later
        #expect(opened(run(w).updates).count == 2)
    }

    @Test func massModificationIsExplainedWithoutAccusations() throws {
        var w = Workload(folder: folder)
        w.burst(.modified, count: 350, over: 50, dir: "Documents")
        let r = run(w)
        let i = try #require(opened(r.updates).first.flatMap { latest(r.updates, $0.id) })
        #expect(i.rule == .bulkModification && i.affectedCount == 350)
        let text = (i.title + i.explanation + i.recommendations.joined()).lowercased()
        #expect(!text.contains("malware") && !text.contains("ransomware") && !text.contains("virus") && !text.contains("attack"))
        #expect(i.explanation.contains("not evidence of anything harmful"))
    }

    @Test func massRenameAndMixedRules() {
        var w = Workload(folder: folder)
        w.burst(.renamed, count: 60, over: 30, dir: "Music")
        w.burst(.removed, count: 55, over: 20, start: 10, dir: "Old")
        let rules = Set(opened(run(w).updates).map(\.rule))
        #expect(rules == [.massRename, .bulkRemoval])
    }

    @Test func importantLocationAlertsOnASingleRemoval() throws {
        var s = DetectionSettings.default
        s.importantPaths[folder.uuidString] = ["Thesis"]
        var w = Workload(folder: folder)
        w.add(.modified, "Other/notes.md", at: 0)
        w.add(.removed, "Thesis/chapter3.docx", at: 5)
        let r = run(w, settings: s)
        let i = try #require(opened(r.updates).first)
        #expect(i.rule == .importantFolderChange)
        #expect(latest(r.updates, i.id)?.severity == .high)
    }

    @Test func customThresholdsApply() {
        var s = DetectionSettings.default
        s.bulkRemoval = .init(count: 10, windowSeconds: 10)
        var w = Workload(folder: folder)
        w.burst(.removed, count: 10, over: 9)
        #expect(opened(run(w, settings: s).updates).count == 1)
        #expect(opened(run(w).updates).isEmpty)                              // default 50/30 s: quiet
    }

    @Test func unusualActivityNeedsABaselineAndAMinimum() {
        var w = Workload(folder: folder)
        w.burst(.created, count: 600, over: 240)                             // 600 creations in 4 minutes
        let calm = IncidentDetector.Baseline(averagePerWindow: 5, historyHours: 72)
        let unusual = opened(run(w, baseline: calm).updates)
        #expect(unusual.map(\.rule) == [.unusualActivity])
        #expect(unusual[0].thresholdDescription.contains("the usual 5"))
        #expect(opened(run(w, baseline: IncidentDetector.Baseline(averagePerWindow: 5, historyHours: 3)).updates).isEmpty)  // too little history
        #expect(opened(run(w, baseline: IncidentDetector.Baseline(averagePerWindow: 400, historyHours: 72)).updates).isEmpty) // busy folder: normal
        var small = Workload(folder: folder)
        small.burst(.created, count: 120, over: 60)
        #expect(opened(run(small, baseline: calm).updates).isEmpty)          // below minimum events
    }

    @Test func lostAccessAndDisappearedFolder() throws {
        var d = IncidentDetector()
        let since = Date(timeIntervalSince1970: 2_000_000_000)
        var gap = MonitoringGap(folderID: folder, reason: .folderUnavailable, detectedAt: since, startedAt: since,
                                detail: "FileGuard cannot observe this folder: the folder is missing or cannot be read.")
        let u = try #require(d.ingest(gap: gap) { _ in "Thesis" })
        #expect(u.incident.rule == .folderUnavailable && u.incident.severity == .high)
        #expect(u.incident.explanation.contains("Nothing is assumed deleted"))
        gap.endedAt = since.addingTimeInterval(600)
        let back = try #require(d.ingest(gap: gap) { _ in "Thesis" })
        if case .changed(let i) = back { #expect(i.explanation.contains("available again")) } else { Issue.record("expected changed") }
        let again = d.ingest(gap: gap) { _ in "Thesis" }
        #expect(again == nil)                                                // no duplicate note
        let access = MonitoringGap(folderID: folder, reason: .folderUnavailable, detectedAt: since,
                                   detail: "Access to this folder could not be restored. Select it again to continue monitoring.")
        let lost = d.ingest(gap: access) { _ in "X" }
        #expect(lost?.incident.rule == .accessLost)
        let other = MonitoringGap(folderID: folder, reason: .eventsDropped, detectedAt: since, detail: "x")
        let dropped = d.ingest(gap: other) { _ in "X" }
        #expect(dropped == nil)                                              // dropped events are gaps, not incidents
    }
}

@Suite("NotificationPolicy")
struct NotificationPolicyTests {
    let folder = UUID()
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func incident(_ rule: IncidentRule = .bulkRemoval, demo: Bool = false) -> Incident {
        Incident(folderID: folder, rule: rule, severity: .medium, openedAt: now, title: "t", explanation: "e", isDemo: demo)
    }

    @Test func alertsOnceThenCooldownThenAgain() {
        var p = NotificationPolicy()
        let s = DetectionSettings.default
        let a = incident()
        do { let r = p.shouldNotify(.opened(a), settings: s, now: now); #expect(r) }
        do { let r = p.shouldNotify(.opened(a), settings: s, now: now); #expect(!r) }                                  // same incident
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now.addingTimeInterval(120)); #expect(!r) }  // duplicate within cooldown
        do { let r = p.shouldNotify(.opened(incident(.massRename)), settings: s, now: now.addingTimeInterval(120)); #expect(r) }  // other rule
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now.addingTimeInterval(700)); #expect(r) }   // after cooldown
    }

    @Test func reviewingAnIncidentResetsTheCooldown() {
        var p = NotificationPolicy()
        let s = DetectionSettings.default
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now); #expect(r) }
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now.addingTimeInterval(60)); #expect(!r) }   // cooldown
        p.acknowledge(folder: folder, rule: .bulkRemoval)                                                              // user reviewed it
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now.addingTimeInterval(90)); #expect(r) }    // new info alerts
    }

    @Test func escalationAlertsOnceAndGrowthIsSilent() {
        var p = NotificationPolicy()
        let s = DetectionSettings.default
        let a = incident()
        do { let r = p.shouldNotify(.opened(a), settings: s, now: now); #expect(r) }
        do { let r = p.shouldNotify(.grew(a, escalated: false), settings: s, now: now.addingTimeInterval(5)); #expect(!r) }
        do { let r = p.shouldNotify(.grew(a, escalated: true), settings: s, now: now.addingTimeInterval(10)); #expect(r) }
        do { let r = p.shouldNotify(.grew(a, escalated: true), settings: s, now: now.addingTimeInterval(20)); #expect(!r) }
        do { let r = p.shouldNotify(.changed(a), settings: s, now: now.addingTimeInterval(30)); #expect(!r) }
    }

    @Test func demoDisabledAndHourlyCap() {
        var p = NotificationPolicy()
        var s = DetectionSettings.default
        do { let r = p.shouldNotify(.opened(incident(demo: true)), settings: s, now: now); #expect(!r) }
        s.notificationsEnabled = false
        do { let r = p.shouldNotify(.opened(incident()), settings: s, now: now); #expect(!r) }
        s.notificationsEnabled = true
        s.maxNotificationsPerHour = 3
        var sent = 0
        for (i, rule) in IncidentRule.allCases.enumerated() where p.shouldNotify(.opened(incident(rule)), settings: s, now: now.addingTimeInterval(Double(i))) { sent += 1 }
        #expect(sent == 3)
    }
}

@Suite("IncidentService")
struct IncidentServiceTests {
    let folder = MonitoredFolder(id: UUID(), displayName: "Photos", path: "/P", addedAt: Date(timeIntervalSince1970: 0), origin: .live)

    func makeService() async throws -> (IncidentService, FileGuardDatabase, RecordingNotifier) {
        let db = try FileGuardDatabase.inMemory()
        try await db.upsertFolder(folder)
        let n = RecordingNotifier()
        let s = IncidentService(database: db, notifier: n, clock: { Date(timeIntervalSince1970: 2_000_000_000) })
        await s.setFolderNames([folder.id: "Photos"])
        return (s, db, n)
    }

    @Test func burstAcrossManyBatchesIsOneStoredIncidentAndOneOrTwoAlerts() async throws {
        let (svc, db, notifier) = try await makeService()
        var w = Workload(folder: folder.id)
        w.burst(.removed, count: 600, over: 20, dir: "Old")
        try await db.append(w.events)
        for chunk in stride(from: 0, to: w.events.count, by: 40).map({ Array(w.events[$0..<min($0 + 40, w.events.count)]) }) {
            await svc.process(chunk)
        }
        let stored = await svc.incidents()
        #expect(stored.count == 1 && stored[0].affectedCount == 600 && stored[0].severity == .high)
        #expect(try await db.evidenceCount(forIncident: stored[0].id) == 600)
        #expect(await svc.evidence(for: stored[0].id, limit: 1_000).count == 600)
        #expect(await notifier.count == 2)                                   // opened + one escalation (medium → high), never more
    }

    @Test func reviewDismissReopenAndIgnoreLocation() async throws {
        let (svc, db, _) = try await makeService()
        var w = Workload(folder: folder.id)
        w.burst(.removed, count: 60, over: 5, dir: "Cache/thumbs")
        try await db.append(w.events)
        await svc.process(w.events)
        let i = try #require(await svc.incidents(statuses: [.open]).first)
        await svc.markReviewed(i.id, note: "expected")
        #expect(await svc.incidents(statuses: [.open]).isEmpty)
        #expect(try await db.incident(id: i.id)?.reviewNote == "expected")
        await svc.reopen(i.id)
        #expect(await svc.openCount() == 1)
        await svc.dismiss(i.id, note: "cache", ignoreLocation: commonLocation(of: i.samplePaths))
        #expect(try await db.incident(id: i.id)?.status == .dismissed)
        #expect(await svc.settings.exclusions.contains("Cache/thumbs/"))
        #expect(try await db.detectionSettings().exclusions.contains("Cache/thumbs/"))   // persisted
        // The same thing again is now ignored:
        var w2 = Workload(folder: folder.id, t0: Date(timeIntervalSince1970: 2_000_010_000))
        w2.burst(.removed, count: 80, over: 5, dir: "Cache/thumbs")
        try await db.append(w2.events)
        await svc.process(w2.events)
        #expect(await svc.incidents().count == 1)
    }

    @Test func settingsPersistAndClearHistoryRemovesIncidents() async throws {
        let (svc, db, _) = try await makeService()
        var s = DetectionSettings.default
        s.bulkRemoval = .init(count: 5, windowSeconds: 10)
        try await svc.updateSettings(s)
        let reloaded = IncidentService(database: db, notifier: RecordingNotifier())
        await reloaded.loadSettings()
        #expect(await reloaded.settings.bulkRemoval.count == 5)
        var w = Workload(folder: folder.id)
        w.burst(.removed, count: 6, over: 2)
        try await db.append(w.events)
        await svc.process(w.events)
        #expect(await svc.incidents().count == 1)
        try await db.removeAll()
        #expect(await svc.incidents().isEmpty)
        #expect(try await db._scalar("SELECT count(*) FROM incident_events") == 0)
    }

    @Test func commonLocationSuggestion() {
        #expect(commonLocation(of: ["a/b/1", "a/b/2", "a/b/3", "x/4"]) == "a/b")
        #expect(commonLocation(of: ["a/1", "b/2", "c/3"]) == nil)
        #expect(commonLocation(of: ["top.txt"]) == nil)
    }
}
