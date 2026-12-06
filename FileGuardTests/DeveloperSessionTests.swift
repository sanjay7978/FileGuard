import Foundation
import Testing
@testable import FileGuardCore

@Suite("Developer sessions — Git parsing, net changes, reports")
struct DeveloperSessionTests {
    let folder = UUID()
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    func ev(_ kind: FileEventKind, _ path: String, from: String? = nil, at s: Double, dir: Bool = false,
            confidence: Confidence = .observed) -> FileEvent {
        FileEvent(folderID: folder, kind: kind, confidence: confidence, path: path, previousPath: from,
                  itemKind: dir ? .directory : .file, observedAt: t0.addingTimeInterval(s), origin: .live)
    }

    func session(git: Bool = false, base: [GitSnapshot] = [], final: [GitSnapshot] = [], ended: Bool = true) -> DeveloperSession {
        DeveloperSession(id: 1, name: "Agent run", folderIDs: [folder], startedAt: t0, endedAt: ended ? t0.addingTimeInterval(600) : nil,
                         gitEnabled: git, gitBaseline: base, gitFinal: final)
    }

    // MARK: Git porcelain v2

    @Test func parsesPorcelainV2WithSpacesRenamesConflictsAndUntracked() {
        let sha = String(repeating: "a", count: 40)
        let raw = [
            "# branch.oid \(sha)", "# branch.head main",
            "1 .M N... 100644 100644 100644 \(sha) \(sha) src/my file.swift",
            "1 A. N... 000000 100644 100644 \(sha) \(sha) new.txt",
            "1 .D N... 100644 100644 000000 \(sha) \(sha) gone.txt",
            "2 R. N... 100644 100644 100644 \(sha) \(sha) R100 renamed.txt", "old name.txt",
            "u UU N... 100644 100644 100644 100644 \(sha) \(sha) \(sha) both.txt",
            "? notes/todo 1.md",
        ].joined(separator: "\0") + "\0"
        let p = GitInspector.parseStatus(Data(raw.utf8))
        #expect(p.head == sha && p.branch == "main")
        #expect(p.entries.map(\.path) == ["src/my file.swift", "new.txt", "gone.txt", "renamed.txt", "both.txt", "notes/todo 1.md"])
        #expect(p.entries.map(\.change) == [.modified, .added, .deleted, .renamed, .conflicted, .untracked])
        #expect(p.entries[3].originalPath == "old name.txt")
        let initial = GitInspector.parseStatus(Data("# branch.oid (initial)\0# branch.head (detached)\0".utf8))
        #expect(initial.head == nil && initial.branch == nil && initial.entries.isEmpty)
        let capped = GitInspector.parseStatus(Data(raw.utf8), maxEntries: 2)
        #expect(capped.entries.count == 2 && capped.truncated)
    }

    @Test func everyConfiguredFilterIsNeutralised() {
        let cfg = "filter.lfs.clean\ngit-lfs clean -- %f\0filter.lfs.process\ngit-lfs filter-process\0filter.evil.smudge\nrm -rf ~\0"
        let o = try! #require(GitInspector.filterOverrides(fromConfig: Data(cfg.utf8)))
        // A name that would break "-c key=value" parsing means Git is not run at all.
        #expect(GitInspector.filterOverrides(fromConfig: Data("filter.a=b.clean\nevil\0".utf8)) == nil)
        #expect(GitInspector.filterOverrides(fromConfig: Data("filter.a b.clean\nevil\0".utf8)) == nil)
        #expect(GitInspector.filterOverrides(fromConfig: Data()) == [])
        #expect(o.contains("filter.lfs.clean=") && o.contains("filter.lfs.process=") && o.contains("filter.lfs.smudge="))
        #expect(o.contains("filter.evil.clean=") && o.contains("filter.evil.required=false"))
        #expect(o.count == 16)   // 2 filters × 4 "-c key=" pairs
        #expect(GitInspector.hardening.contains("--no-optional-locks") && GitInspector.hardening.contains("core.fsmonitor=false"))
        #expect(!GitInspector.candidates.contains("/usr/bin/git"))
        #expect(GitInspector.environment(for: "/a/b")["GIT_OPTIONAL_LOCKS"] == "0")
        #expect(GitInspector.isObjectID(String(repeating: "f", count: 40)) && !GitInspector.isObjectID("HEAD; rm -rf /"))
    }

    // MARK: Net effect per file

    @Test func netOutcomesFollowEachFileThroughTheSession() {
        let events = [
            ev(.created, "a.txt", at: 1), ev(.modified, "a.txt", at: 2),                       // created (edited)
            ev(.modified, "b.txt", at: 3),                                                     // modified
            ev(.renamed, "c2.txt", from: "c.txt", at: 4), ev(.moved, "dir/c3.txt", from: "c2.txt", at: 5), ev(.modified, "dir/c3.txt", at: 6),
            ev(.removed, "d.txt", at: 7),                                                      // removed
            ev(.created, "tmp.o", at: 8), ev(.removed, "tmp.o", at: 9),                        // temporary
            ev(.removed, "e.txt", at: 10), ev(.created, "e.txt", at: 11),                      // removed, then a new file
            ev(.contentEvicted, "cloud.pdf", at: 12),                                          // cloud state only
            ev(.metadataChanged, "perm.sh", at: 13),
            ev(.created, "build", at: 14, dir: true),
            ev(.transient, "lock", at: 15),
        ]
        let c = SessionReportBuilder.netChanges(events)
        func outcome(_ p: String) -> [SessionFileChange.Outcome] { c.filter { $0.path == p }.map(\.outcome) }
        #expect(outcome("a.txt") == [.created] && c.first { $0.path == "a.txt" }!.contentChanged)
        #expect(outcome("b.txt") == [.modified])
        let moved = c.first { $0.path == "dir/c3.txt" }!
        #expect(moved.outcome == .moved && moved.originalPath == "c.txt" && moved.contentChanged && moved.eventCount == 3)
        #expect(outcome("d.txt") == [.removed])
        #expect(outcome("tmp.o") == [.temporary])
        #expect(outcome("e.txt") == [.removed, .created])
        #expect(outcome("cloud.pdf") == [.cloudState])
        #expect(outcome("perm.sh") == [.attributesOnly])
        #expect(outcome("lock") == [.temporary])
        #expect(c.first { $0.path == "build" }!.isDirectory)

        let r = SessionReportBuilder.build(session: session(), events: events.shuffled(), eventsTruncated: false, gaps: [],
                                           folderNames: [folder: "Repo"], now: t0.addingTimeInterval(900))
        #expect(r.count(.created) == 2 && r.count(.removed) == 2 && r.count(.temporary) == 2 && r.count(.moved) == 1)
        #expect(r.folderChangeCount == 1)                  // directories are not counted as files
        #expect(r.events.map(\.observedAt) == r.events.map(\.observedAt).sorted())
        #expect(r.timeline.map(\.count).reduce(0, +) == events.count)
        #expect(r.statements.contains(SessionWording.attribution))
    }

    @Test func emptySessionSaysNothingWasObserved() {
        let r = SessionReportBuilder.build(session: session(), events: [], eventsTruncated: false, gaps: [], folderNames: [:], now: t0)
        #expect(r.changes.isEmpty && r.totalFileChanges == 0)
        #expect(SessionReportExporter.markdown(r).contains("No file changes were observed."))
    }

    @Test func reportNeverAttributesChangesToAnAgent() {
        let r = SessionReportBuilder.build(session: session(), events: [ev(.modified, "x.swift", at: 1)], eventsTruncated: false,
                                           gaps: [], folderNames: [:], now: t0)
        let text = SessionReportExporter.markdown(r).lowercased()
        #expect(text.contains("not attributed"))
        for claim in ["made by claude", "made by codex", "caused by", "malware", "attack"] { #expect(!text.contains(claim)) }
    }

    // MARK: Git cross-reference

    @Test func gitComparisonSeparatesNewPreExistingAndUnobservedChanges() {
        let head1 = String(repeating: "1", count: 40), head2 = String(repeating: "2", count: 40)
        let base = GitSnapshot(folderID: folder, repoPath: "app", takenAt: t0, head: head1, branch: "main", entries: [
            GitFileState(path: "old-dirty.txt", change: .modified, code: ".M"),
            GitFileState(path: "fixed.txt", change: .modified, code: ".M"),
        ])
        var fin = GitSnapshot(folderID: folder, repoPath: "app", takenAt: t0.addingTimeInterval(600), head: head2, branch: "main", entries: [
            GitFileState(path: "old-dirty.txt", change: .modified, code: ".M"),
            GitFileState(path: "src/new.swift", change: .untracked, code: "??"),
            GitFileState(path: "src/edit.swift", change: .modified, code: ".M"),
            GitFileState(path: "index-only.txt", change: .added, code: "A."),
        ])
        fin.commitsSinceBaseline = 1
        let events = [ev(.created, "app/src/new.swift", at: 1), ev(.modified, "app/src/edit.swift", at: 2),
                      ev(.modified, "app/ignored.log", at: 3), ev(.modified, "elsewhere.txt", at: 4)]
        let r = SessionReportBuilder.build(session: session(git: true, base: [base], final: [fin]), events: events,
                                           eventsTruncated: false, gaps: [], folderNames: [folder: "Projects"], now: t0)
        let g = try! #require(r.git.first)
        #expect(g.newlyChanged.map(\.path).sorted() == ["app/index-only.txt", "app/src/edit.swift", "app/src/new.swift"])
        #expect(g.preExisting.map(\.path) == ["app/old-dirty.txt"])
        #expect(g.noLongerChanged.map(\.path) == ["app/fixed.txt"])
        #expect(g.notObserved == ["app/index-only.txt"])
        #expect(g.headChanged && g.commitsDuringSession == 1)
        func change(_ p: String) -> SessionFileChange { r.changes.first { $0.path == p }! }
        #expect(change("app/src/new.swift").gitState == .untracked)
        #expect(change("app/src/edit.swift").gitState == .modified)
        #expect(change("app/ignored.log").gitState == nil && change("app/ignored.log").gitReportedNothing)
        #expect(change("elsewhere.txt").gitState == nil && !change("elsewhere.txt").gitReportedNothing)   // outside the repo
        #expect(r.untrackedChanged == ["Projects/app/src/new.swift"])
        // A pre-existing change FileGuard did not observe is NOT reported as a session change.
        #expect(!r.changes.contains { $0.path == "app/old-dirty.txt" })
        #expect(r.statements.contains(SessionWording.gitReadOnly))
    }

    @Test func unavailableGitIsExplainedNotFaked() {
        let base = GitSnapshot(folderID: folder, repoPath: "", takenAt: t0, unavailableReason: "Git isn't installed")
        let r = SessionReportBuilder.build(session: session(git: true, base: [base], final: []), events: [ev(.modified, "a", at: 1)],
                                           eventsTruncated: false, gaps: [], folderNames: [:], now: t0)
        #expect(r.git.first?.unavailableReason == "Git isn't installed")
        #expect(r.git.first?.newlyChanged.isEmpty == true)
        #expect(r.changes.first?.gitState == nil && r.changes.first?.gitReportedNothing == false)
        let running = SessionReportBuilder.build(session: session(git: true, base: [GitSnapshot(folderID: folder, repoPath: "", takenAt: t0)], ended: false),
                                                 events: [], eventsTruncated: false, gaps: [], folderNames: [:], now: t0)
        #expect(running.git.first?.unavailableReason?.contains("when the session stops") == true)
    }

    @Test func gapsAndTruncationAreDisclosed() {
        let gap = MonitoringGap(folderID: folder, reason: .folderUnavailable, detectedAt: t0, startedAt: t0, endedAt: t0.addingTimeInterval(5), detail: "x")
        let r = SessionReportBuilder.build(session: session(), events: [], eventsTruncated: true, gaps: [gap], folderNames: [:], now: t0)
        #expect(r.statements.contains { $0.contains("1 gap") })
        #expect(r.statements.contains { $0.contains("first \(SessionReportBuilder.eventCap)") })
        #expect(SessionReportExporter.markdown(r).contains("Monitoring gaps during the session"))
    }

    // MARK: Export

    @Test func exportsMarkdownAndJSONWithoutContents() throws {
        let r = SessionReportBuilder.build(session: session(), events: [ev(.created, "a|b`c.txt", at: 1)], eventsTruncated: false,
                                           gaps: [], folderNames: [folder: "Repo"], now: t0)
        let md = SessionReportExporter.markdown(r)
        #expect(md.contains("# FileGuard developer session: Agent run"))
        #expect(md.contains("a\\|b'c.txt"))                  // table-safe escaping
        let json = try SessionReportExporter.json(r)
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        let back = try d.decode(SessionReport.self, from: json)
        #expect(back.changes.count == 1 && back.session.name == "Agent run")
        #expect(SessionReportExporter.suggestedFileName(r, format: .json) == "FileGuard Session – Agent run.json")
        var odd = session(); odd.name = "a/b:c"
        let r2 = SessionReportBuilder.build(session: odd, events: [], eventsTruncated: false, gaps: [], folderNames: [:], now: t0)
        #expect(!SessionReportExporter.suggestedFileName(r2, format: .markdown).contains("/"))
    }

    // MARK: Database & service

    @Test func sessionsPersistAndOnlyOneRunsAtATime() async throws {
        let db = try FileGuardDatabase.inMemory()
        let clock = Clock(t0)
        let svc = DeveloperSessionService(database: db, git: nil, settleDelay: .zero, now: { clock.now })
        let f = DeveloperSessionService.FolderInput(id: folder, name: "Repo", root: nil)
        await #expect(throws: DeveloperSessionService.SessionError.noFolders) { try await svc.start(name: "x", folders: [], compareGit: false) }
        let s = try await svc.start(name: "  Refactor  ", folders: [f], compareGit: false)
        #expect(s.name == "Refactor" && s.isActive && s.folderIDs == [folder])
        await #expect(throws: DeveloperSessionService.SessionError.alreadyActive(name: "Refactor")) {
            try await svc.start(name: "second", folders: [f], compareGit: false)
        }
        try await db.upsertFolder(MonitoredFolder(id: folder, displayName: "Repo", path: "/x", addedAt: t0, origin: .live))
        try await db.append([ev(.created, "before.txt", at: -5), ev(.created, "during.txt", at: 10), ev(.modified, "during.txt", at: 20)])
        clock.now = t0.addingTimeInterval(30)
        let ended = try await svc.stop(s.id, folders: [f])
        #expect(ended.endedAt == clock.now && !ended.isActive)
        try await db.append([ev(.created, "after.txt", at: 40)])
        let r = try await svc.report(s.id, folderNames: [folder: "Repo"])
        #expect(r.changes.map(\.path) == ["during.txt"])     // only what was observed inside the window
        #expect(try await svc.activeSession() == nil)
        try await svc.rename(s.id, to: "Renamed", note: "agent test")
        #expect(try await db.session(s.id)?.name == "Renamed")
        try await svc.delete(s.id)
        #expect(try await svc.sessions().isEmpty)
        #expect(try await db.count() == 4)                   // deleting a session keeps the history
        // Starting with Git on but no Git installed records why, instead of pretending.
        let g = try await svc.start(name: "g", folders: [DeveloperSessionService.FolderInput(id: folder, name: "Repo", root: nil)], compareGit: true)
        #expect(g.gitEnabled && g.gitBaseline.isEmpty)
    }

    final class Clock: @unchecked Sendable { var now: Date; init(_ d: Date) { now = d } }
}

@Suite("Cloud diagnostics")
struct CloudDiagnosticsTests {
    let home = "/Users/u"

    @Test func classifiesProvidersByLocationWithoutAccountNames() {
        let i = CloudDiagnostics.classify(path: home + "/Library/Mobile Documents/com~apple~CloudDocs/Notes", home: home)
        #expect(i.kind == .iCloudDrive && i.basis.basis == .fact)
        let g = CloudDiagnostics.classify(path: home + "/Library/CloudStorage/GoogleDrive-me@example.com/My Drive", home: home)
        #expect(g.kind == .fileProvider && g.provider == "Google Drive" && !g.title.contains("example"))
        let other = CloudDiagnostics.classify(path: home + "/Library/CloudStorage/Acme-Corp/x", home: home)
        #expect(other.provider == "Acme")
        #expect(CloudDiagnostics.classify(path: home + "/Documents", home: home, isUbiquitous: true).kind == .iCloudDrive)
        #expect(CloudDiagnostics.classify(path: "/Volumes/NAS/x", home: home, isUbiquitous: false, volumeIsLocal: false).kind == .networkVolume)
        #expect(CloudDiagnostics.classify(path: "/Volumes/USB/x", home: home, isUbiquitous: false, volumeIsLocal: true, volumeIsRemovable: true).kind == .externalVolume)
        let local = CloudDiagnostics.classify(path: home + "/Code", home: home)
        #expect(local.kind == .local && local.basis.basis == .inference)   // nothing asked of macOS → not a confirmed fact
        #expect(CloudDiagnostics.classify(path: home + "/Code", home: home, isUbiquitous: false, volumeIsLocal: true).basis.basis == .fact)
    }

    @Test func statementsSeparateFactsInferencesAndUnknowns() {
        let loc = CloudDiagnostics.classify(path: home + "/Library/CloudStorage/Dropbox/x", home: home)
        let s = CloudDiagnostics.statements(for: FileCloudStatus(isPlaceholder: true, isCloudItem: true, downloaded: false, uploaded: nil,
                                                                 uploading: nil, downloading: nil, hasConflicts: true, excludedFromSync: nil),
                                            location: loc)
        #expect(s.first?.basis == .fact && s.first!.text.contains("not downloaded"))
        #expect(s.contains { $0.basis == .fact && $0.text.contains("conflicts") })
        #expect(s.contains { $0.basis == .unknown && $0.text.contains("upload state") })

        let d = CloudDiagnostics.diagnose(location: loc, files: 10, placeholders: 4, placeholderBytes: 4096, recentEvictions: 2,
                                          recentDownloads: 1, isUnavailable: true)
        #expect(d.statements.contains { $0.basis == .fact && $0.text.contains("4 of 10") })
        #expect(d.statements.contains { $0.basis == .fact && $0.text.contains("local copy removed") && $0.text.contains("still exists") })
        #expect(d.statements.contains { $0.basis == .inference && $0.text.contains("not necessarily that files were deleted") })
        #expect(d.statements.contains { $0.basis == .unknown })
        let localGone = CloudDiagnostics.diagnose(location: CloudDiagnostics.classify(path: "/x", home: home, isUbiquitous: false, volumeIsLocal: true),
                                                  files: 0, placeholders: 0, placeholderBytes: 0, recentEvictions: 0, recentDownloads: 0, isUnavailable: true)
        #expect(!localGone.statements.contains { $0.basis == .inference })
        #expect(CloudDiagnostics.removalStatements(location: loc, hadEvictionBefore: true).count == 3)
        #expect(CloudDiagnostics.removalStatements(location: localGone.location, hadEvictionBefore: false).isEmpty)
    }

    @Test func normalizerReportsEvictionAndDownloadWithoutCallingThemRemovals() {
        let root = "/Vol/Cloud"
        let fs = FakeFileSystem(root: root)
        fs.create(root + "/paper.pdf", size: 100)
        let scan = SnapshotScanner(probe: fs, exclusions: .default).scan(root, root: root)
        var n = EventNormalizer(folderID: UUID(), root: root, snapshot: SnapshotStore(scan.entries), probe: fs, exclusions: .default, grace: 1)
        var f = EventFactory(fs: fs)
        let t = Date()
        fs.setDataless(root + "/paper.pdf", true)
        var ev = n.process([f.make(root + "/paper.pdf", [.inodeMetaMod, .xattrMod, .isFile])], now: t).events
        #expect(ev.map(\.kind) == [.contentEvicted] && ev[0].confidence == .observed)
        #expect(ev[0].notes.contains { $0.contains("not a deletion") })
        fs.setDataless(root + "/paper.pdf", false)
        ev = n.process([f.make(root + "/paper.pdf", [.inodeMetaMod, .isFile])], now: t).events
        #expect(ev.map(\.kind) == [.contentDownloaded])
        fs.write(root + "/paper.pdf", size: 120)          // a real edit is still a modification
        ev = n.process([f.make(root + "/paper.pdf", [.modified, .isFile])], now: t).events
        #expect(ev.map(\.kind) == [.modified])
    }
}
