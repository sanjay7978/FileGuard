import Foundation
import Testing
@testable import FileGuardCore

/// Phase 5 end to end: real FSEvents → engine → SQLite → InvestigationEngine with on-disk verification.
@Suite("Investigation integration (real FSEvents)", .serialized)
struct InvestigationIntegrationTests {
    struct Env {
        let ws: TemporaryWorkspace
        let engine: MonitoringEngine
        let db: FileGuardDatabase
        let a: URL
        let b: URL
        let outside: URL

        func investigator() async -> InvestigationEngine {
            let roots = Dictionary(uniqueKeysWithValues: await engine.folderStatuses().map { ($0.folder.id, $0.folder.path) })
            return InvestigationEngine(database: db, folderRoot: { roots[$0] }, folderName: { id in roots[id].map { ($0 as NSString).lastPathComponent } ?? "?" })
        }

        func has(_ text: String, status: RecordStatus? = nil) async -> Bool {
            ((try? await record(text, status: status)) ?? nil) != nil
        }

        func record(_ text: String, status: RecordStatus? = nil) async throws -> FileRecord? {
            try await db.searchFiles(FileSearchQuery(text: text)).first { status == nil || $0.record.status == status }?.record
        }
    }

    func makeEnv(secondFolder: Bool = false) async throws -> Env {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let a = ws.url.appendingPathComponent("Home", isDirectory: true)
        let b = ws.url.appendingPathComponent("Archive", isDirectory: true)
        let outside = ws.url.appendingPathComponent("Trash-like", isDirectory: true)
        for u in [a, b, outside] { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true) }
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
        await engine.start()
        try await engine.addFolder(at: a)
        if secondFolder { try await engine.addFolder(at: b) }
        let n = secondFolder ? 2 : 1
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: n) })
        return Env(ws: ws, engine: engine, db: db, a: a, b: b, outside: outside)
    }

    func write(_ u: URL, _ s: String = "x") throws {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: u)
    }

    @Test func specScenarioWithFolderRenameIsReconstructedAndVerified() async throws {
        let env = try await makeEnv()
        let fm = FileManager.default
        try write(env.a.appendingPathComponent("Desktop/Assignment.pdf"), "%PDF")
        #expect(await waitUntil { (try? await env.record("Assignment.pdf")) != nil })
        try fm.moveItem(at: env.a.appendingPathComponent("Desktop/Assignment.pdf"), to: env.a.appendingPathComponent("Desktop/DBMS_Assignment.pdf"))
        #expect(await waitUntil { (try? await env.record("DBMS_Assignment"))?.currentPath == "Desktop/DBMS_Assignment.pdf" })
        try fm.createDirectory(at: env.a.appendingPathComponent("Documents/College"), withIntermediateDirectories: true)
        try fm.moveItem(at: env.a.appendingPathComponent("Desktop/DBMS_Assignment.pdf"), to: env.a.appendingPathComponent("Documents/College/DBMS_Assignment.pdf"))
        #expect(await waitUntil { (try? await env.record("DBMS_Assignment"))?.currentPath == "Documents/College/DBMS_Assignment.pdf" })
        try fm.moveItem(at: env.a.appendingPathComponent("Documents"), to: env.a.appendingPathComponent("Docs"))       // directory rename
        #expect(await waitUntil { (try? await env.record("DBMS_Assignment"))?.currentPath == "Docs/College/DBMS_Assignment.pdf" })

        let rec = try #require(try await env.record("Assignment.pdf"))                 // found by the ORIGINAL name
        let inv = try #require(try await env.investigator().investigate(recordID: rec.id))
        #expect(inv.steps.map(\.kind) == [.event(.created), .event(.renamed), .event(.moved),
                                          .movedWithFolder(folderFrom: "Documents", folderTo: "Docs")])
        #expect(inv.verdict == .verifiedPresent(path: "Docs/College/DBMS_Assignment.pdf"))
        #expect(inv.steps.allSatisfy { !$0.evidence.eventIDs.isEmpty && !$0.evidence.fsEventIDs.isEmpty })
        #expect(inv.names == ["Assignment.pdf", "DBMS_Assignment.pdf"])
        await env.engine.stop()
    }

    @Test func realAtomicSaveAndDuplicateNames() async throws {
        let env = try await makeEnv()
        try write(env.a.appendingPathComponent("one/report.txt"), "A")
        try write(env.a.appendingPathComponent("two/report.txt"), "B")
        #expect(await waitUntil { ((try? await env.db.searchFiles(FileSearchQuery(text: "report.txt"))) ?? []).count == 2 })
        try write(env.a.appendingPathComponent("one/.report.txt.sb-tmp"), "A2")
        _ = rename(env.a.appendingPathComponent("one/.report.txt.sb-tmp").path, env.a.appendingPathComponent("one/report.txt").path)
        #expect(await waitUntil {
            guard let r = try? await env.db.searchFiles(FileSearchQuery(text: "report.txt", pathContains: "one/")).first?.record else { return false }
            return ((try? await env.db.history(ofRecord: r.id)) ?? []).contains { $0.kind == .replaced }
        })
        let one = try #require(try await env.db.searchFiles(FileSearchQuery(text: "report.txt", pathContains: "one/")).first?.record)
        let inv = try #require(try await env.investigator().investigate(recordID: one.id))
        #expect(inv.steps.contains { $0.kind == .event(.replaced) })
        #expect(inv.findings.contains { $0.topic == .atomicSave })
        #expect(inv.verdict == .verifiedPresent(path: "one/report.txt"))              // identity follows the new content
        #expect(inv.related.contains { $0.relation == .sameName && $0.record.currentPath == "two/report.txt" })
        await env.engine.stop()
    }

    @Test func leavingAndMovingBetweenFolders() async throws {
        let env = try await makeEnv(secondFolder: true)
        let fm = FileManager.default
        try write(env.a.appendingPathComponent("draft.txt"))
        try write(env.a.appendingPathComponent("photo.heic"), "IMG")
        #expect(await waitUntil { let p = await env.has("photo.heic"); let d = await env.has("draft.txt"); return p && d })
        try fm.moveItem(at: env.a.appendingPathComponent("draft.txt"), to: env.outside.appendingPathComponent("draft.txt"))   // like Move to Trash
        try fm.moveItem(at: env.a.appendingPathComponent("photo.heic"), to: env.b.appendingPathComponent("photo.heic"))       // to another monitored folder
        #expect(await waitUntil {
            let d = await env.has("draft.txt", status: .removed); let p = await env.has("photo.heic", status: .removed); return d && p
        })

        let inv = await env.investigator()
        let draftRecord = try #require(try await env.record("draft.txt"))
        let draft = try #require(try await inv.investigate(recordID: draftRecord.id))
        if case .leftMonitoredFolder = draft.verdict {} else { Issue.record("expected leftMonitoredFolder, got \(draft.verdict)") }
        #expect(draft.findings.contains { $0.topic == .fateUnknown })

        let photoRecord = try #require(try await env.record("photo.heic", status: .removed))
        let photo = try #require(try await inv.investigate(recordID: photoRecord.id))
        let next = try #require(photo.related.first { $0.relation == .continuedInAnotherFolder })
        #expect(next.record.status == .present && next.record.currentPath == "photo.heic")
        await env.engine.stop()
    }
}
