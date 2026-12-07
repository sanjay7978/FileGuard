import Foundation
import Testing
@testable import FileGuardCore

/// Phase 9: deterministic tests for fixes found in the security / concurrency audit.
@Suite("Phase 9 — audit fixes (deterministic)")
struct ReliabilityUnitTests {
    let folder = UUID()
    let t0 = Date(timeIntervalSince1970: 3_000_000)

    // MARK: Exclusions

    @Test func userExclusionsParseSafely() {
        let (r, rejected) = ExclusionRules.parseUserRules("node_modules\n*.log\nbuild/\n/docs/drafts/\n\n*\n.\n../escape\nok/../x\n  .git  \nnode_modules\n")
        #expect(r.namePatterns == ["node_modules", "*.log", ".git"])
        #expect(r.relativePaths == ["build", "docs/drafts"])
        #expect(rejected == ["*", ".", "../escape", "ok/../x"])
        #expect(r.isExcluded(relativePath: "app/node_modules/x/y.js"))
        #expect(r.isExcluded(relativePath: "logs/today.log"))
        #expect(r.isExcluded(relativePath: "build/out.o") && !r.isExcluded(relativePath: "src/build.swift"))
        #expect(r.isExcluded(relativePath: "docs/drafts/a.md") && !r.isExcluded(relativePath: "docs/final.md"))
        #expect(!r.isExcluded(relativePath: "."))                                   // the folder itself never
        let merged = ExclusionRules.default.merged(with: r)
        #expect(merged.isExcluded(relativePath: ".DS_Store") && merged.isExcluded(relativePath: "a.log"))
        #expect(ExclusionRules.parseUserRules(r.userText).rules == r)               // round trip through the editor
        let many = (0..<500).map { "n\($0)" }.joined(separator: "\n")
        #expect(ExclusionRules.parseUserRules(many).rules.namePatterns.count == ExclusionRules.maxUserRules)
    }

    // MARK: Incident detector scales linearly

    @Test func incidentDetectionOfALargeBurstIsFast() {
        var d = IncidentDetector()
        let clock = ContinuousClock()
        let start = clock.now
        var opened = 0
        for batch in 0..<100 {   // 50,000 removals in 100 batches over ~50 s
            let events = (0..<500).map { i -> FileEvent in
                let n = batch * 500 + i
                return FileEvent(folderID: folder, kind: .removed, confidence: .observed, path: "dir\(n % 50)/f\(n).txt", itemKind: .file,
                                 observedAt: t0.addingTimeInterval(Double(n) / 1000), origin: .live, rawFlags: FSEventFlags.removed.rawValue)
            }
            opened += d.ingest(events, folderName: { _ in "F" }).filter { if case .opened = $0.0 { true } else { false } }.count
        }
        let elapsed = clock.now - start
        #expect(opened == 1)                                     // one grouped incident, not hundreds
        // Before the fix each event copied the whole window and group (≈ quadratic: tens of seconds here).
        #expect(elapsed < .seconds(5), "50,000-event burst took \(elapsed)")
    }

    @Test func slidingWindowTrimsAndCountsDistinctPaths() {
        var w = IncidentDetector.TimeWindow()
        for i in 0..<3000 {
            w.append(.init(at: t0.addingTimeInterval(Double(i)), path: "p\(i % 7)", eventID: UUID(), kind: .removed, flags: nil))
        }
        #expect(w.count == 3000 && w.distinctPaths == 7)
        w.trim(before: t0.addingTimeInterval(2995))
        #expect(w.count == 5 && w.distinctPaths == 5)
        #expect(w.all.first?.at == t0.addingTimeInterval(2995))
        w.trim(before: t0.addingTimeInterval(10_000))
        #expect(w.count == 0 && w.distinctPaths == 0)
    }

    // MARK: Broadcast

    @Test func broadcastNeverLeavesASubscriberOnAnOlderValue() async {
        for _ in 0..<50 {
            let b = Broadcast<Int>(replayLatest: true, bufferSize: 4)
            b.send(0)
            let streams = await withTaskGroup(of: AsyncStream<Int>.self) { g -> [AsyncStream<Int>] in
                g.addTask { for i in 1...200 { b.send(i) }; return AsyncStream { $0.finish() } }
                for _ in 0..<8 { g.addTask { b.stream() } }
                var out: [AsyncStream<Int>] = []
                for await s in g { out.append(s) }
                return out
            }
            b.finish()
            for s in streams {
                var last: Int?
                for await v in s { last = v }
                if let last { #expect(last == 200) }   // the newest value is always the last one seen
            }
        }
    }

    // MARK: Retention in slices

    @Test func retentionWorksInBoundedSlices() async throws {
        let db = try FileGuardDatabase.inMemory()
        try await db.upsertFolder(MonitoredFolder(id: folder, displayName: "F", path: "/F", addedAt: t0, origin: .live))
        let old = t0.addingTimeInterval(-400 * 86_400)
        for b in 0..<5 {
            try await db.append((0..<5_000).map { i in
                FileEvent(folderID: folder, kind: .created, confidence: .observed, path: "b\(b)/f\(i)", itemKind: .file,
                          identity: FileIdentity(device: 1, inode: UInt64(b * 5_000 + i + 1)), observedAt: old, origin: .live)
            })
        }
        let policy = RetentionPolicy(maxAgeDays: 90, maxDatabaseBytes: 1 << 40)
        let first = try await db.applyRetention(policy, now: t0, maxChunks: 1)
        #expect(!first.complete && first.eventsDeleted == 10_000)
        var total = first.eventsDeleted, calls = 1
        var r = first
        while !r.complete && calls < 10 { r = try await db.applyRetention(policy, now: t0, maxChunks: 1); total += r.eventsDeleted; calls += 1 }
        #expect(r.complete && total == 25_000 && calls == 3)
        #expect(try await db.count() == 0)
    }

    // MARK: Version store paths

    @Test func versionObjectPathsCannotEscape() {
        let store = VersionStore(database: try! FileGuardDatabase.inMemory(), dataDirectory: URL(fileURLWithPath: "/tmp/fg-v"))
        let good = String(repeating: "ab", count: 32)
        #expect(store.objectURL(good).path.hasSuffix("/Versions/objects/ab/" + good))
        for bad in ["../../etc/passwd", "AB" + String(repeating: "0", count: 62), "", "zz" + String(repeating: "0", count: 62)] {
            #expect(store.objectURL(bad).lastPathComponent == "invalid", "\(bad)")
        }
    }
}
