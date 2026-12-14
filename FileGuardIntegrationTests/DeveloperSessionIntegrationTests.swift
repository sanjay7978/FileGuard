import CryptoKit
import Foundation
import Testing
@testable import FileGuardCore

/// Phase 8 on real Git and real FSEvents, only inside disposable temp folders. Tests that need Git are skipped
/// (with a recorded reason) when no real Git is installed.
@Suite("Developer sessions & Git (real FSEvents)", .serialized)
struct DeveloperSessionIntegrationTests {
    static let git = GitInspector.locate()

    /// Runs Git for TEST SETUP only (this is where the disposable repository is written).
    @discardableResult
    func setupGit(_ args: [String], in dir: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: try #require(Self.git).executable)
        p.arguments = ["-c", "user.name=Test", "-c", "user.email=test@invalid", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"] + args
        p.currentDirectoryURL = dir
        p.environment = ["GIT_CONFIG_NOSYSTEM": "1", "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run(); p.waitUntilExit()
        let s = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(p.terminationStatus == 0, "git \(args.joined(separator: " ")): \(s)")
        return s
    }

    func write(_ url: URL, _ s: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(s.utf8).write(to: url)
    }

    /// Every file under .git: relative path → (sha256 of contents, mtime, size). Used to prove nothing was written.
    func fingerprint(_ gitDir: URL) throws -> [String: String] {
        var out: [String: String] = [:]
        let fm = FileManager.default
        let e = try #require(fm.enumerator(at: gitDir, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]))
        for case let u as URL in e {
            let v = try u.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            let rel = String(u.path.dropFirst(gitDir.path.count))
            if v.isRegularFile == true {
                let d = try Data(contentsOf: u)
                out[rel] = SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() + "@\(v.contentModificationDate!.timeIntervalSince1970)"
            } else {
                out[rel] = "dir"
            }
        }
        return out
    }

    /// A repository that tries to make `git status` run programs (content filter + fsmonitor hook) and to refresh the index.
    func hostileRepo(in ws: TemporaryWorkspace, name: String = "repo") throws -> (repo: URL, markers: [URL]) {
        let repo = ws.url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try setupGit(["init", "-q", "."], in: repo)
        try write(repo.appendingPathComponent("touched.txt"), "same content\n")
        try write(repo.appendingPathComponent("edited.txt"), "v1\n")
        try write(repo.appendingPathComponent("removed.txt"), "bye\n")
        try setupGit(["add", "-A"], in: repo)
        try setupGit(["commit", "-q", "-m", "init"], in: repo)
        // Configure hostile settings only after committing (so setup itself doesn't trigger them).
        let filterMarker = ws.url.appendingPathComponent("FILTER-RAN"), monitorMarker = ws.url.appendingPathComponent("FSMONITOR-RAN")
        let hook = ws.url.appendingPathComponent("fsmonitor.sh")
        try write(hook, "#!/bin/sh\ntouch '\(monitorMarker.path)'\nexit 1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try setupGit(["config", "filter.evil.clean", "touch '\(filterMarker.path)'; cat"], in: repo)
        try setupGit(["config", "filter.evil.required", "true"], in: repo)
        try setupGit(["config", "core.fsmonitor", hook.path], in: repo)
        try write(repo.appendingPathComponent(".git/info/attributes"), "* filter=evil\n")
        // Make the index stale: same contents but a new mtime forces Git to look at file contents.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: repo.appendingPathComponent("touched.txt").path)
        try write(repo.appendingPathComponent("edited.txt"), "v2 is longer\n")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("removed.txt"))
        try write(repo.appendingPathComponent("new dir/untracked file.txt"), "new\n")
        return (repo, [filterMarker, monitorMarker])
    }

    @Test(.enabled(if: git != nil, "No real Git installed (Command Line Tools / Homebrew)"))
    func gitStatusIsReadOnlyAndRunsNoRepositoryPrograms() async throws {
        let ws = try TemporaryWorkspace()
        let (repo, markers) = try hostileRepo(in: ws)
        let before = try fingerprint(repo.appendingPathComponent(".git"))
        let inspector = try #require(Self.git)
        let s = await inspector.snapshot(folderID: UUID(), folderRoot: repo.path, repoPath: "")
        #expect(s.unavailableReason == nil, "\(s.unavailableReason ?? "")")
        let states = Dictionary(uniqueKeysWithValues: s.entries.map { ($0.path, $0.change) })
        #expect(states["edited.txt"] == .modified)
        #expect(states["removed.txt"] == .deleted)
        #expect(states["new dir/untracked file.txt"] == .untracked)
        #expect(states["touched.txt"] == nil)          // same content: clean (compared without running the filter)
        #expect(s.branch == "main" && s.head?.count == 40)
        for m in markers { #expect(!FileManager.default.fileExists(atPath: m.path), "\(m.lastPathComponent) must not exist") }
        let after = try fingerprint(repo.appendingPathComponent(".git"))
        #expect(after == before, "git status changed files inside .git: \(Set(after.keys).symmetricDifference(before.keys)) / \(after.filter { before[$0.key] != $0.value }.keys)")
        #expect(await inspector.commitCount(from: s.head!, to: s.head!, folderRoot: repo.path, repoPath: "") == 0)
        #expect(await inspector.commitCount(from: "HEAD", to: "main; rm -rf /", folderRoot: repo.path, repoPath: "") == nil)
    }

    @Test(.enabled(if: git != nil, "No real Git installed"))
    func oddlyNamedFilterMeansGitIsNotRun() async throws {
        let ws = try TemporaryWorkspace()
        let (repo, markers) = try hostileRepo(in: ws)
        try setupGit(["config", "filter.x=y.clean", "touch '\(markers[0].path)'; cat"], in: repo)
        try write(repo.appendingPathComponent(".git/info/attributes"), "* filter=x=y\n")
        let s = await Self.git!.snapshot(folderID: UUID(), folderRoot: repo.path, repoPath: "")
        #expect(s.unavailableReason?.contains("unusual name") == true && s.entries.isEmpty)
        for m in markers { #expect(!FileManager.default.fileExists(atPath: m.path)) }
    }

    @Test(.enabled(if: git != nil, "No real Git installed"))
    func missingOrBrokenRepositoryIsReportedNotGuessed() async throws {
        let ws = try TemporaryWorkspace()
        let fake = ws.url.appendingPathComponent("broken", isDirectory: true)
        try write(fake.appendingPathComponent(".git/HEAD"), "garbage")
        #expect(GitInspector.repositories(in: fake.path) == [""])
        let s = await Self.git!.snapshot(folderID: UUID(), folderRoot: fake.path, repoPath: "")
        #expect(s.unavailableReason != nil && s.entries.isEmpty)
        let none = GitInspector.locate(candidates: [ws.url.appendingPathComponent("no-git").path])
        #expect(none == nil)
    }

    @Test func repositoryDiscoveryIsShallowAndSkipsSymlinks() throws {
        let ws = try TemporaryWorkspace()
        let root = ws.url.appendingPathComponent("Projects", isDirectory: true)
        try write(root.appendingPathComponent("a/.git/HEAD"), "ref: refs/heads/main\n")
        try write(root.appendingPathComponent("b/c/.git/HEAD"), "x")          // too deep
        try write(root.appendingPathComponent(".hidden/.git/HEAD"), "x")
        try write(ws.url.appendingPathComponent("outside/.git/HEAD"), "x")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: ws.url.appendingPathComponent("outside"))
        #expect(GitInspector.repositories(in: root.path) == ["a"])
    }

    // MARK: End to end

    struct Env {
        let ws: TemporaryWorkspace
        let engine: MonitoringEngine
        let db: FileGuardDatabase
        let home: URL
        let folderID: MonitoredFolder.ID
        let sessions: DeveloperSessionService
        var input: DeveloperSessionService.FolderInput { .init(id: folderID, name: "Home", root: canonicalPath(home)) }
    }

    func makeEnv(git: GitInspector?) async throws -> Env {
        let ws = try TemporaryWorkspace()
        let config = AppConfiguration(dataDirectory: ws.url.appendingPathComponent("AppData", isDirectory: true), demoMode: false)
        let home = ws.url.appendingPathComponent("Home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var o = MonitoringEngine.Options()
        o.monitor.latency = 0.05; o.monitor.removalGrace = testRemovalGrace; o.monitor.tickInterval = .milliseconds(100)
        o.firstMaintenanceDelay = .seconds(3600)
        let db = try FileGuardDatabase.open(at: config.databaseURL)
        let engine = MonitoringEngine(configuration: config, database: db, access: FolderAccessManager(securityScoped: false), options: o)
        await engine.start()
        try await engine.addFolder(at: home)
        #expect(await waitUntil { await engine.currentStatus() == .monitoring(folderCount: 1) })
        let id = try #require(await engine.folderStatuses().first?.folder.id)
        return Env(ws: ws, engine: engine, db: db, home: home, folderID: id,
                   sessions: DeveloperSessionService(database: db, git: git, settleDelay: .milliseconds(1200)))
    }

    @Test(.enabled(if: git != nil, "No real Git installed"))
    func sessionReportMatchesObservedChangesAndGit() async throws {
        let env = try await makeEnv(git: Self.git)
        let repo = env.home.appendingPathComponent("app", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try setupGit(["init", "-q", "."], in: repo)
        for (n, c) in [("keep.txt", "k\n"), ("edit.swift", "1\n"), ("rename-me.txt", "r\n"), ("delete-me.txt", "d\n"), ("dirty-before.txt", "a\n")] {
            try write(repo.appendingPathComponent(n), c)
        }
        try write(repo.appendingPathComponent(".gitignore"), "*.log\n")
        try setupGit(["add", "-A"], in: repo)
        try setupGit(["commit", "-q", "-m", "init"], in: repo)
        try write(repo.appendingPathComponent("dirty-before.txt"), "changed before the session\n")
        try await Task.sleep(for: .seconds(1.5))           // let pre-session events settle outside the window
        let gitBefore = try fingerprint(repo.appendingPathComponent(".git"))

        let s = try await env.sessions.start(name: "Agent run", folders: [env.input], compareGit: true)
        #expect(s.gitBaseline.count == 1 && s.gitBaseline[0].repoPath == "app" && s.gitBaseline[0].unavailableReason == nil)
        try await Task.sleep(for: .milliseconds(300))
        try write(repo.appendingPathComponent("edit.swift"), "2 changed\n")
        try write(repo.appendingPathComponent("src/new.swift"), "new\n")
        try FileManager.default.moveItem(at: repo.appendingPathComponent("rename-me.txt"), to: repo.appendingPathComponent("renamed.txt"))
        try FileManager.default.removeItem(at: repo.appendingPathComponent("delete-me.txt"))
        try write(repo.appendingPathComponent("debug.log"), "ignored\n")
        try write(env.home.appendingPathComponent("notes.md"), "outside the repo\n")
        let ended = try await env.sessions.stop(s.id, folders: [env.input])
        #expect(!ended.isActive && ended.gitFinal.count == 1 && ended.gitFinal[0].commitsSinceBaseline == 0)

        let r = try await env.sessions.report(s.id, folderNames: [env.folderID: "Home"])
        func change(_ p: String) -> SessionFileChange? { r.changes.first { $0.path == p && !$0.isDirectory } }
        #expect(change("app/edit.swift")?.outcome == .modified)
        #expect(change("app/edit.swift")?.gitState == .modified)
        #expect(change("app/src/new.swift")?.outcome == .created)
        #expect(change("app/src/new.swift")?.gitState == .untracked)
        #expect(change("app/renamed.txt")?.outcome == .moved && change("app/renamed.txt")?.originalPath == "app/rename-me.txt")
        #expect(change("app/delete-me.txt")?.outcome == .removed && change("app/delete-me.txt")?.gitState == .deleted)
        #expect(change("app/debug.log")?.outcome == .created && change("app/debug.log")?.gitReportedNothing == true)   // ignored by Git
        #expect(change("notes.md")?.outcome == .created && change("notes.md")?.gitState == nil)
        #expect(change("app/dirty-before.txt") == nil, "a change made before the session must not be reported as a session change")
        #expect(r.untrackedChanged.contains("Home/app/src/new.swift"))
        let g = try #require(r.git.first)
        #expect(g.unavailableReason == nil)
        #expect(g.preExisting.map(\.path) == ["app/dirty-before.txt"])
        #expect(g.notObserved.isEmpty, "\(g.notObserved)")
        #expect(r.statements.contains(SessionWording.attribution))
        #expect(try fingerprint(repo.appendingPathComponent(".git")) == gitBefore, "the session must not change the repository")
        await env.engine.stop()
    }

    @Test func gitIsSkippedWhenTheRepositoryHasCloudPlaceholders() async throws {
        let ws = try TemporaryWorkspace()
        let db = try FileGuardDatabase.open(at: ws.url.appendingPathComponent("db.sqlite"))
        let root = canonicalPath(ws.url)
        try write(ws.url.appendingPathComponent(".git/HEAD"), "ref: refs/heads/main\n")
        let folder = MonitoredFolder(displayName: "Cloud", path: root, addedAt: Date(), origin: .live)
        try await db.upsertFolder(folder)
        let placeholder = FileEntry(path: root + "/big.bin", identity: FileIdentity(device: 1, inode: 9), kind: .file, size: 1 << 30,
                                    modifiedNs: 1, changedNs: 1, linkCount: 1, mode: 0o644, fileFlags: 0x4000_0000)
        try await db.saveCheckpoint(CheckpointUpdate(folderID: folder.id, rootPath: root, volumeUUID: nil, lastEventID: 1, savedAt: Date(),
                                                     pending: [], snapshot: .full([placeholder])))
        #expect(try await db.placeholderCount(folderID: folder.id, under: root) == 1)
        let counts = try await db.cloudCounts(folderID: folder.id)
        #expect(counts.files == 1 && counts.placeholders == 1 && counts.placeholderBytes == 1 << 30)
        // A real Git is never invoked: the inspector path does not even exist.
        let svc = DeveloperSessionService(database: db, git: GitInspector(executable: "/nonexistent/git"), settleDelay: .zero)
        let s = try await svc.start(name: "c", folders: [.init(id: folder.id, name: "Cloud", root: root)], compareGit: true)
        #expect(s.gitBaseline.first?.unavailableReason?.contains("cloud placeholder") == true)
    }

    @Test func schemaV4MigrationKeepsEarlierData() async throws {
        let ws = try TemporaryWorkspace()
        let url = ws.url.appendingPathComponent("h.sqlite")
        do {
            let old = try FileGuardDatabase.open(at: url, migrator: Migrator(Array(Schema.migrations.prefix(3))))
            let f = MonitoredFolder(displayName: "F", path: "/tmp/f", addedAt: Date(), origin: .live)
            try await old.upsertFolder(f)
            try await old.append([FileEvent(folderID: f.id, kind: .created, confidence: .observed, path: "a", observedAt: Date(), origin: .live)])
        }
        let db = try FileGuardDatabase.open(at: url)
        #expect(try await db.count() == 1)
        #expect(try await db.sessions().isEmpty)
        let s = try await db.insertSession(name: "n", folderIDs: [UUID()], startedAt: Date(), gitEnabled: false, gitBaseline: [])
        #expect(try await db.activeSession()?.id == s.id)
    }
}
