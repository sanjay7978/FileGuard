import FileGuardCore
import Foundation

/// `FileGuard --self-test`: verifies, INSIDE the sandboxed app, that FSEvents monitoring and
/// security-scoped bookmarks work. Uses a disposable folder in the app's own container temp directory
/// (never a user folder), prints a JSON report and exits (0 = pass).
enum SandboxSelfTest {
    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [FileEvent] = []
        func add(_ e: [FileEvent]) { lock.withLock { events += e } }
        var all: [FileEvent] { lock.withLock { events } }
    }

    static func run() async -> Int32 {
        var report: [String: String] = [:]
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("fileguard-selftest-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("watched", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        do { try fm.createDirectory(at: root, withIntermediateDirectories: true) } catch {
            print(#"{"result":"fail","reason":"cannot create temp folder"}"#); return 1
        }
        report["sandboxed"] = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil ? "yes" : "no"
        let rootPath = canonicalPath(root)

        // 1. Security-scoped bookmark round trip.
        let access = FolderAccessManager(securityScoped: true)
        do {
            let b = try access.makeBookmark(for: root)
            let r = try access.resolve(b, displayName: "selftest")
            report["bookmark"] = canonicalPath(r.url) == rootPath ? "ok" : "resolved-elsewhere"
        } catch {
            report["bookmark"] = "failed: \(error)"
        }

        // 2. Real FolderMonitor (FSEvents) on the disposable folder.
        let collector = Collector()
        let database: FileGuardDatabase
        do { database = try FileGuardDatabase.open(at: base.appendingPathComponent("selftest.sqlite")) } catch {
            print(#"{"result":"fail","reason":"cannot open SQLite database in sandbox"}"#); return 1
        }
        let folder = MonitoredFolder(displayName: "selftest", path: rootPath, addedAt: Date(), origin: .live)
        try? await database.upsertFolder(folder)
        let monitor = FolderMonitor(folder: folder, root: rootPath, checkpoints: database) { out in
            if case .events(let e) = out {
                collector.add(e)
                try? await database.append(e)
            }
        }
        await monitor.start()
        let state = await monitor.state
        report["monitorState"] = state.title
        try? await Task.sleep(for: .milliseconds(500))

        let a = root.appendingPathComponent("a.txt"), b = root.appendingPathComponent("b.txt")
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try? Data("x".utf8).write(to: a)
        try? await Task.sleep(for: .milliseconds(700))
        try? fm.moveItem(at: a, to: b)
        try? await Task.sleep(for: .milliseconds(700))
        try? fm.createDirectory(at: sub, withIntermediateDirectories: false)
        try? fm.moveItem(at: b, to: sub.appendingPathComponent("b.txt"))
        try? await Task.sleep(for: .milliseconds(700))
        try? fm.removeItem(at: sub.appendingPathComponent("b.txt"))
        try? await Task.sleep(for: .seconds(2))
        await monitor.stop()

        let ev = collector.all
        func has(_ k: FileEventKind, _ p: String) -> Bool { ev.contains { $0.kind == k && $0.path == p } }
        let checks: [(String, Bool)] = [
            ("created a.txt", has(.created, "a.txt")),
            ("renamed to b.txt", has(.renamed, "b.txt")),
            ("moved to sub/b.txt", has(.moved, "sub/b.txt")),
            ("removed sub/b.txt", has(.removed, "sub/b.txt")),
        ]
        for (name, ok) in checks { report[name] = ok ? "ok" : "MISSING" }
        report["eventCount"] = "\(ev.count)"
        let stored = (try? await database.count()) ?? 0
        let found = (try? await database.searchFiles(FileSearchQuery(text: "a.txt"))) ?? []
        report["sqlite"] = stored == ev.count && found.first?.record.currentPath == "sub/b.txt" ? "ok (\(stored) events, search follows rename)" : "MISMATCH"
        report["checkpoint"] = await database.loadCheckpoint(folder.id) != nil ? "ok" : "MISSING"
        // 3. Phase 8: read-only Git status inside the sandbox (optional: "unavailable" when no real Git is installed).
        report["git"] = await gitCheck(base.appendingPathComponent("repo", isDirectory: true))
        let pass = checks.allSatisfy(\.1) && report["bookmark"] == "ok" && report["sqlite"]?.hasPrefix("ok") == true
            && report["checkpoint"] == "ok" && report["git"]?.hasPrefix("fail") != true
        report["result"] = pass ? "pass" : "fail"
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return pass ? 0 : 1
    }

    /// Creates a disposable repository in the container (setup only), then checks that GitInspector reads it.
    private static func gitCheck(_ repo: URL) async -> String {
        guard let git = GitInspector.locate() else { return "unavailable (no Git installed)" }
        do {
            try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: git.executable)
            p.arguments = ["init", "-q", repo.path]
            try p.run(); p.waitUntilExit()
            guard p.terminationStatus == 0 else { return "fail: git init exited \(p.terminationStatus)" }
            try Data("x".utf8).write(to: repo.appendingPathComponent("new file.txt"))
        } catch { return "fail: setup \(error.localizedDescription)" }
        let s = await git.snapshot(folderID: UUID(), folderRoot: canonicalPath(repo), repoPath: "")
        if let why = s.unavailableReason { return "fail: \(why)" }
        return s.entries.contains { $0.path == "new file.txt" && $0.change == .untracked } ? "ok (\(git.executable))" : "fail: unexpected status \(s.entries)"
    }
}
