import Foundation

// Automated controlled-filesystem tests. Everything happens inside a fresh mkdtemp() folder
// under $TMPDIR, which is deleted afterwards. No personal folders are touched.

final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [NormalizedEvent] = []
    private var raw = 0
    func add(_ e: NormalizedEvent) { lock.withLock { events.append(e) } }
    func addRaw(_ n: Int) { lock.withLock { raw += n } }
    func take() -> ([NormalizedEvent], Int) {
        lock.withLock { defer { events = []; raw = 0 }; return (events, raw) }
    }
}

enum Status: String { case pass = "PASS", fail = "FAIL", info = "INFO" }

struct Ctx {
    let root: String
    let outside: String
    let watcher: () -> Watcher
    let waitQuiet: () -> Void
    let restart: (Checkpoint?) -> Void
    let stopWatcher: () -> Checkpoint?
    func p(_ r: String) -> String { root + "/" + r }
}

struct Scenario {
    let id: String
    let name: String
    var setup: (Ctx) throws -> Void = { _ in }
    let ops: (Ctx) throws -> Void
    let check: ([NormalizedEvent], Int, Ctx) -> (Status, String)
}

// MARK: fs helpers (only ever called on paths inside the temp folder)

func write(_ path: String, _ s: String) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try Data(s.utf8).write(to: URL(fileURLWithPath: path))
}
func append(_ path: String, _ s: String) throws {
    let h = try FileHandle(forWritingTo: URL(fileURLWithPath: path)); defer { try? h.close() }
    try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8))
}
func mkdirs(_ path: String) throws { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
func mv(_ a: String, _ b: String) throws { guard rename(a, b) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno)!) } }
func rm(_ p: String) throws { try FileManager.default.removeItem(atPath: p) }
func ino(_ p: String) -> UInt64? { if case .entry(let e) = lstatEntry(p) { return e.key.ino }; return nil }

extension Array where Element == NormalizedEvent {
    func has(_ k: EventKind, _ path: String, prev: String? = nil, conf: Confidence? = nil) -> Bool {
        contains { $0.kind == k && $0.path == path && (prev == nil || $0.previousPath == prev) && (conf == nil || $0.confidence == conf) }
    }
    func count(_ k: EventKind) -> Int { filter { $0.kind == k }.count }
    var summary: String {
        map { "\($0.kind.rawValue)(\($0.confidence.rawValue)) \($0.previousPath.map { "\($0) → " } ?? "")\($0.path)" }
            .prefix(6).joined(separator: "; ") + (count > 6 ? "; … (+\(count - 6))" : "")
    }
}

func ok(_ cond: Bool, _ evs: [NormalizedEvent], _ extra: String = "") -> (Status, String) {
    (cond ? .pass : .fail, (extra.isEmpty ? "" : extra + " | ") + evs.summary)
}

// MARK: scenario list

func buildScenarios() -> [Scenario] {
    var s: [Scenario] = []

    s.append(Scenario(id: "S01", name: "Create file", setup: { try mkdirs($0.p("s01")) },
        ops: { try write($0.p("s01/new.txt"), "hello") },
        check: { e, _, _ in ok(e.has(.created, "s01/new.txt", conf: .observed), e) }))

    s.append(Scenario(id: "S02", name: "Modify file (append)", setup: { try write($0.p("s02/doc.txt"), "v1") },
        ops: { try append($0.p("s02/doc.txt"), " v2") },
        check: { e, _, _ in ok(e.has(.modified, "s02/doc.txt", conf: .observed), e) }))

    s.append(Scenario(id: "S03", name: "Rename in same folder", setup: { try write($0.p("s03/old.txt"), "x") },
        ops: { try mv($0.p("s03/old.txt"), $0.p("s03/new.txt")) },
        check: { e, _, _ in ok(e.has(.renamed, "s03/new.txt", prev: "s03/old.txt", conf: .inferredHigh), e) }))

    s.append(Scenario(id: "S04", name: "Move into subfolder",
        setup: { try write($0.p("s04/a.txt"), "x"); try mkdirs($0.p("s04/sub")) },
        ops: { try mv($0.p("s04/a.txt"), $0.p("s04/sub/a.txt")) },
        check: { e, _, _ in ok(e.has(.moved, "s04/sub/a.txt", prev: "s04/a.txt"), e) }))

    s.append(Scenario(id: "S05", name: "Spec example: rename then move (separate steps)",
        setup: { try write($0.p("s05/Desktop/Assignment.pdf"), "%PDF"); try mkdirs($0.p("s05/Documents/College")) },
        ops: { c in
            try mv(c.p("s05/Desktop/Assignment.pdf"), c.p("s05/Desktop/DBMS_Assignment.pdf"))
            c.waitQuiet()
            try mv(c.p("s05/Desktop/DBMS_Assignment.pdf"), c.p("s05/Documents/College/DBMS_Assignment.pdf"))
        },
        check: { e, _, _ in
            let a = e.first { $0.kind == .renamed && $0.previousPath == "s05/Desktop/Assignment.pdf" }
            let b = e.first { $0.kind == .moved && $0.path == "s05/Documents/College/DBMS_Assignment.pdf" }
            return ok(a != nil && b != nil && a?.key == b?.key, e, "chain linked by same inode: \(a?.key == b?.key)")
        }))

    s.append(Scenario(id: "S06", name: "Rename + move within one batch (no pause)",
        setup: { try write($0.p("s06/Desktop/Assignment.pdf"), "%PDF"); try mkdirs($0.p("s06/Documents/College")) },
        ops: { c in
            try mv(c.p("s06/Desktop/Assignment.pdf"), c.p("s06/Desktop/DBMS_Assignment.pdf"))
            try mv(c.p("s06/Desktop/DBMS_Assignment.pdf"), c.p("s06/Documents/College/DBMS_Assignment.pdf"))
        },
        check: { e, _, _ in
            let fin = e.first { $0.path == "s06/Documents/College/DBMS_Assignment.pdf" && ($0.kind == .moved || $0.kind == .renamed) }
            let linked = fin?.previousPath == "s06/Desktop/Assignment.pdf" || fin?.previousPath == "s06/Desktop/DBMS_Assignment.pdf"
            return ok(fin != nil && linked, e, "intermediate name noted: \(fin?.notes.contains { $0.contains("intermediate") } ?? false)")
        }))

    s.append(Scenario(id: "S07", name: "Delete file (unlink)", setup: { try write($0.p("s07/gone.txt"), "x") },
        ops: { try rm($0.p("s07/gone.txt")) },
        check: { e, _, _ in
            let r = e.first { $0.kind == .removed && $0.path == "s07/gone.txt" }
            return ok(r != nil && r!.notes.contains { $0.contains("unlinked") }, e)
        }))

    s.append(Scenario(id: "S08", name: "Atomic save (write temp, rename over original)",
        setup: { try write($0.p("s08/report.txt"), "draft 1") },
        ops: { c in try write(c.p("s08/.report.txt.tmp"), "draft 2"); try mv(c.p("s08/.report.txt.tmp"), c.p("s08/report.txt")) },
        check: { e, _, _ in ok(e.has(.replaced, "s08/report.txt") && !e.contains { $0.kind == .removed && $0.path == "s08/report.txt" }, e) }))

    s.append(Scenario(id: "S09", name: "Copy file (byte copy)", setup: { try write($0.p("s09/src.txt"), "payload") },
        ops: { c in try write(c.p("s09/copy.txt"), try String(contentsOfFile: c.p("s09/src.txt"), encoding: .utf8)) },
        check: { e, _, _ in
            let (st, d) = ok(e.has(.created, "s09/copy.txt") && !e.contains { $0.path == "s09/src.txt" }, e)
            return (st, d + " | copy source NOT determinable from FSEvents (limitation)")
        }))

    s.append(Scenario(id: "S10", name: "Copy file via FileManager (APFS clone)", setup: { try write($0.p("s10/src.txt"), "payload") },
        ops: { c in try FileManager.default.copyItem(atPath: c.p("s10/src.txt"), toPath: c.p("s10/clone.txt")) },
        check: { e, _, _ in
            let c = e.first { $0.path == "s10/clone.txt" && $0.kind == .created }
            let cloned = c?.notes.contains { $0.contains("Cloned") } ?? false
            return (c == nil ? .fail : .pass, "Cloned flag observed: \(cloned) | " + e.summary)
        }))

    s.append(Scenario(id: "S11", name: "Nested folder creation", setup: { try mkdirs($0.p("s11")) },
        ops: { c in try mkdirs(c.p("s11/a/b/c")); try write(c.p("s11/a/b/c/deep.txt"), "x") },
        check: { e, _, _ in ok(e.has(.created, "s11/a") && e.has(.created, "s11/a/b/c/deep.txt") || e.has(.created, "s11/a") && e.first { $0.path == "s11/a" }!.notes.contains { $0.contains("deep.txt") }, e) }))

    s.append(Scenario(id: "S12", name: "Rename folder containing files",
        setup: { c in try write(c.p("s12/proj/x.txt"), "x"); try write(c.p("s12/proj/y/z.txt"), "z") },
        ops: { try mv($0.p("s12/proj"), $0.p("s12/proj-renamed")) },
        check: { e, _, _ in
            let d = e.first { $0.kind == .renamed && $0.path == "s12/proj-renamed" && $0.previousPath == "s12/proj" }
            return ok(d != nil && e.count == 1, e, d?.notes.last ?? "")
        }))

    s.append(Scenario(id: "S13", name: "Delete folder recursively",
        setup: { c in for i in 1...3 { try write(c.p("s13/trash-me/f\(i).txt"), "x") } },
        ops: { try rm($0.p("s13/trash-me")) },
        check: { e, _, _ in
            let d = e.first { $0.kind == .removed && $0.path == "s13/trash-me" }
            return ok(d != nil && e.count(.removed) == 1, e, d?.notes.last ?? "")
        }))

    s.append(Scenario(id: "S14", name: "Create hard link", setup: { try write($0.p("s14/orig.txt"), "x") },
        ops: { c in guard link(c.p("s14/orig.txt"), c.p("s14/link.txt")) == 0 else { throw POSIXError(.EIO) } },
        check: { e, _, _ in ok(e.has(.hardLinkCreated, "s14/link.txt", prev: "s14/orig.txt"), e) }))

    s.append(Scenario(id: "S15", name: "Symlinks pointing outside (must not be followed)", setup: { try mkdirs($0.p("s15")) },
        ops: { c in
            guard symlink("/etc", c.p("s15/to-etc")) == 0, symlink("/etc/hosts", c.p("s15/to-hosts")) == 0 else { throw POSIXError(.EIO) }
        },
        check: { e, _, c in
            let escaped = c.watcher().snapshotPaths().contains { $0.hasPrefix(c.p("s15/to-etc/")) }
            let links = e.filter { $0.itemKind == .symlink }.count
            return ok(links == 2 && !escaped, e, "symlink events: \(links); traversal outside root: \(escaped)")
        }))

    s.append(Scenario(id: "S16", name: "Unicode filenames (NFD input, emoji, CJK)", setup: { try mkdirs($0.p("s16")) },
        ops: { c in
            try write(c.p("s16/Re\u{0301}sume\u{0301}.txt"), "x")   // decomposed (NFD) é
            c.waitQuiet()
            try mv(c.p("s16/Re\u{0301}sume\u{0301}.txt"), c.p("s16/日本語 ファイル 📄.txt"))
        },
        check: { e, _, _ in ok(e.has(.created, "s16/Résumé.txt") && e.has(.renamed, "s16/日本語 ファイル 📄.txt", prev: "s16/Résumé.txt"), e) }))

    s.append(Scenario(id: "S17", name: "Duplicate filenames in different folders (identity, not name)",
        setup: { c in try write(c.p("s17/a/report.txt"), "AAAA"); try write(c.p("s17/b/report.txt"), "BB") },
        ops: { c in try rm(c.p("s17/a/report.txt")); c.waitQuiet(); try mv(c.p("s17/b/report.txt"), c.p("s17/a/report.txt")) },
        check: { e, _, _ in
            let r = e.first { $0.kind == .removed && $0.path == "s17/a/report.txt" }
            let m = e.first { $0.kind == .moved && $0.path == "s17/a/report.txt" && $0.previousPath == "s17/b/report.txt" }
            return ok(r != nil && m != nil && r?.key != m?.key, e, "distinct identities kept apart: \(r?.key != m?.key)")
        }))

    s.append(Scenario(id: "S18", name: "Rapid repeated writes (200 appends)", setup: { try write($0.p("s18/hot.txt"), "") },
        ops: { c in for i in 0..<200 { try append(c.p("s18/hot.txt"), "\(i)\n") } },
        check: { e, raw, _ in
            let m = e.count(.modified)
            return (m >= 1 && e.allSatisfy { $0.path == "s18/hot.txt" } ? .pass : .fail,
                    "200 writes → \(raw) raw events → \(m) normalized 'modified' (FSEvents coalesces; individual writes are not countable)")
        }))

    s.append(Scenario(id: "S19", name: "Burst: create 2,000 files", setup: { try mkdirs($0.p("s19")) },
        ops: { c in for i in 0..<2000 { try write(c.p("s19/f\(i).dat"), "\(i)") } },
        check: { e, raw, _ in
            let n = Set(e.filter { $0.kind == .created }.map(\.path)).count
            return (n == 2000 ? .pass : .fail, "created detected: \(n)/2000, raw events: \(raw), gaps: \(e.count(.monitoringGap))")
        }))

    s.append(Scenario(id: "S20", name: "Burst: delete the 2,000 files",
        ops: { c in for i in 0..<2000 { try rm(c.p("s19/f\(i).dat")) } },
        check: { e, raw, _ in
            let n = Set(e.filter { $0.kind == .removed }.map(\.path)).count
            return (n == 2000 ? .pass : .fail, "removed detected: \(n)/2000, raw events: \(raw), gaps: \(e.count(.monitoringGap))")
        }))

    s.append(Scenario(id: "S21", name: "Move file OUT of monitored folder", setup: { try write($0.p("s21/leaving.txt"), "x") },
        ops: { c in try mv(c.p("s21/leaving.txt"), c.outside + "/leaving.txt") },
        check: { e, _, _ in
            let r = e.first { $0.kind == .removed && $0.path == "s21/leaving.txt" }
            return ok(r != nil && r!.notes.contains { $0.contains("Renamed") }, e, "reported as left-scope (not 'deleted'): \(r?.notes.first ?? "-")")
        }))

    s.append(Scenario(id: "S22", name: "Move file INTO monitored folder",
        setup: { c in try mkdirs(c.p("s22")); try write(c.outside + "/arriving.txt", "x") },
        ops: { c in try mv(c.outside + "/arriving.txt", c.p("s22/arriving.txt")) },
        check: { e, _, _ in ok(e.has(.movedIntoScope, "s22/arriving.txt", conf: .inferredLow), e) }))

    s.append(Scenario(id: "S23", name: "Metadata change (chmod + xattr)", setup: { try write($0.p("s23/meta.txt"), "x") },
        ops: { c in
            guard chmod(c.p("s23/meta.txt"), 0o600) == 0 else { throw POSIXError(.EIO) }
            let v = "1"; _ = setxattr(c.p("s23/meta.txt"), "com.fileguard.poc", v, v.utf8.count, 0, XATTR_NOFOLLOW)
        },
        check: { e, _, _ in ok(e.has(.metadataChanged, "s23/meta.txt", conf: .observed), e) }))

    s.append(Scenario(id: "S24", name: "Case-only rename on case-insensitive APFS", setup: { try write($0.p("s24/readme.txt"), "x") },
        ops: { try mv($0.p("s24/readme.txt"), $0.p("s24/README.txt")) },
        check: { e, _, _ in ok(e.has(.renamed, "s24/README.txt", prev: "s24/readme.txt"), e) }))

    s.append(Scenario(id: "S25", name: "Create then rename before inspection", setup: { try mkdirs($0.p("s25")) },
        ops: { c in try write(c.p("s25/draft.txt"), "x"); try mv(c.p("s25/draft.txt"), c.p("s25/final.txt")) },
        check: { e, _, _ in ok(e.has(.created, "s25/final.txt", prev: "s25/draft.txt") || e.has(.created, "s25/final.txt"), e) }))

    s.append(Scenario(id: "S26", name: "Inode reuse probe (create, delete, create 500)", setup: { try mkdirs($0.p("s26")) },
        ops: { c in
            try write(c.p("s26/x.txt"), "x"); let first = ino(c.p("s26/x.txt"))!; try rm(c.p("s26/x.txt"))
            var reused = false
            for i in 0..<500 { try write(c.p("s26/n\(i)"), "x"); if ino(c.p("s26/n\(i)")) == first { reused = true } }
            try write(c.p("s26/.result"), reused ? "reused" : "not-reused")
        },
        check: { _, _, c in
            let r = (try? String(contentsOfFile: c.p("s26/.result"), encoding: .utf8)) ?? "?"
            return (.info, "inode of deleted file \(r) within 500 subsequent creates (APFS)")
        }))

    s.append(Scenario(id: "S27", name: "Stop, change files while stopped, resume from checkpoint",
        setup: { c in try write(c.p("s27/existing.txt"), "x"); try write(c.p("s27/to-delete.txt"), "x") },
        ops: { c in
            let cp = c.stopWatcher()
            try write(c.p("s27/offline-new.txt"), "x")
            try mv(c.p("s27/existing.txt"), c.p("s27/renamed-offline.txt"))
            try rm(c.p("s27/to-delete.txt"))
            Thread.sleep(forTimeInterval: 0.5)
            c.restart(cp)
        },
        check: { e, _, _ in
            ok(e.has(.created, "s27/offline-new.txt") && e.has(.renamed, "s27/renamed-offline.txt", prev: "s27/existing.txt")
               && e.contains { $0.kind == .removed && $0.path == "s27/to-delete.txt" } && e.count(.historyDone) >= 1, e,
               "history replay worked: \(e.count(.historyDone) >= 1)")
        }))

    s.append(Scenario(id: "S28", name: "SIMULATED dropped events → rescan + reconcile",
        setup: { c in for n in ["a", "c", "d"] { try write(c.p("s28/\(n).txt"), "x") } },
        ops: { c in
            let w = c.watcher()
            w.pauseStream()   // events in this window are genuinely lost (not replayed)
            try append(c.p("s28/a.txt"), "more")
            try write(c.p("s28/b.txt"), "new")
            try mv(c.p("s28/c.txt"), c.p("s28/c2.txt"))
            try rm(c.p("s28/d.txt"))
            w.inject([RawEvent(id: 0, path: c.root, flags: Flag.userDropped | Flag.mustScanSubDirs, fileID: nil)])
            try w.resumeLive()
        },
        check: { e, _, _ in
            ok(e.count(.monitoringGap) == 1 && e.has(.modified, "s28/a.txt") && e.has(.created, "s28/b.txt", conf: .inferredLow)
               && e.has(.renamed, "s28/c2.txt", prev: "s28/c.txt") && e.contains { $0.kind == .removed && $0.path == "s28/d.txt" }
               && !e.contains { $0.confidence == .observed && $0.kind != .monitoringGap && $0.kind != .removed }, e)
        }))
    return s
}

// MARK: runner

func runScenarios(_ args: [String]) -> Int32 {
    setvbuf(stdout, nil, _IOLBF, 0)
    let keep = args.contains("--keep")
    let reportPath = args.firstIndex(of: "--report").flatMap { args[safe: $0 + 1] }
    var template = ((realPath(NSTemporaryDirectory()) ?? "/tmp") + "/fgpoc.XXXXXX").utf8CString
    guard let base = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }).map({ String(cString: $0) }) else {
        print("mkdtemp failed"); return 1
    }
    let root = base + "/watched", outside = base + "/outside"
    try! mkdirs(root); try! mkdirs(outside)
    print("Test sandbox: \(base)  (deleted afterwards\(keep ? " — kept due to --keep" : ""))")

    let collector = Collector()
    func newWatcher() -> Watcher {
        let w = Watcher(root: root, latency: 0.1, grace: 1.0) { (e: NormalizedEvent) in collector.add(e) }
        w.onRawBatch = { (b: [RawEvent]) in collector.addRaw(b.count) }
        return w
    }
    var watcher = newWatcher()
    try! watcher.start()

    func waitQuiet() {
        Thread.sleep(forTimeInterval: 0.6)
        let deadline = Date().addingTimeInterval(20)
        while !watcher.isQuiet(for: 0.5) && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    }
    let ctx = Ctx(root: root, outside: outside, watcher: { watcher }, waitQuiet: waitQuiet,
                  restart: { cp in watcher = newWatcher(); try! watcher.start(checkpoint: cp) },
                  stopWatcher: { watcher.stop() })
    waitQuiet(); _ = collector.take()

    var rows: [(Scenario, Status, String, Double)] = []
    for sc in buildScenarios() {
        do {
            try sc.setup(ctx); waitQuiet(); _ = collector.take()
            let t0 = Date()
            try sc.ops(ctx); waitQuiet()
            let elapsed = Date().timeIntervalSince(t0)
            let (evs, raw) = collector.take()
            let (st, detail) = sc.check(evs, raw, ctx)
            rows.append((sc, st, detail, elapsed))
            print("[\(st.rawValue)] \(sc.id) \(sc.name) (\(String(format: "%.2f", elapsed))s)\n       \(detail)")
            if st == .fail { for e in evs { print("       " + format(e).replacingOccurrences(of: "\n", with: "\n       ")) } }
        } catch {
            rows.append((sc, .fail, "error: \(error)", 0))
            print("[FAIL] \(sc.id) \(sc.name): \(error)")
        }
    }
    _ = watcher.stop()

    var ru = rusage(); getrusage(RUSAGE_SELF, &ru)
    let maxRSSMB = Double(ru.ru_maxrss) / 1_048_576   // bytes on macOS
    let cpu = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6 + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
    let passed = rows.filter { $0.1 == .pass }.count, failed = rows.filter { $0.1 == .fail }.count
    let summary = "\(passed) passed, \(failed) failed, \(rows.count - passed - failed) informational; peak RSS \(String(format: "%.1f", maxRSSMB)) MB; total CPU \(String(format: "%.2f", cpu)) s"
    print("\n" + summary)

    if let reportPath {
        var md = "# FSEvents PoC — scenario results\n\n"
        md += "_Generated by `fgpoc scenarios` on \(ISO8601DateFormatter().string(from: Date())). Host: \(ProcessInfo.processInfo.operatingSystemVersionString), \(ProcessInfo.processInfo.processorCount) cores. Paths are relative to a disposable temp folder._\n\n"
        md += "**\(summary)**\n\n| ID | Scenario | Result | Time (s) | Detail |\n|---|---|---|---|---|\n"
        for (sc, st, d, t) in rows {
            md += "| \(sc.id) | \(sc.name) | \(st.rawValue) | \(String(format: "%.2f", t)) | \(d.replacingOccurrences(of: "|", with: "\\|")) |\n"
        }
        md += "\nTime includes ~1.1 s of fixed settle/grace waiting per step, so it is NOT a latency measurement.\n"
        try? md.write(toFile: reportPath, atomically: true, encoding: .utf8)
        print("Report written: \(reportPath)")
    }
    if !keep { try? FileManager.default.removeItem(atPath: base) }
    return failed == 0 ? 0 : 1
}
