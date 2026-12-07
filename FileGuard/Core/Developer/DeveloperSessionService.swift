import Foundation

/// DeveloperSessionEngine (Phase 8, ADR-0015). One session can be active at a time. Starting and stopping only
/// writes FileGuard's own database; with Git comparison on, it reads `git status` (read-only) at start and stop.
public actor DeveloperSessionService {
    public enum SessionError: Error, Equatable, LocalizedError {
        case alreadyActive(name: String)
        case noFolders
        case notFound
        case stopping

        public var errorDescription: String? {
            switch self {
            case .alreadyActive(let n): "The session “\(n)” is still running. Stop it before starting another."
            case .noFolders: "Choose at least one monitored folder for the session."
            case .notFound: "That session no longer exists."
            case .stopping: "The session is already being stopped."
            }
        }
    }

    /// A folder chosen for a session, with its root when it is being monitored now (nil: unavailable/demo).
    public struct FolderInput: Sendable {
        public let id: MonitoredFolder.ID
        public let name: String
        public let root: String?
        public init(id: MonitoredFolder.ID, name: String, root: String?) { self.id = id; self.name = name; self.root = root }
    }

    let database: FileGuardDatabase
    let git: GitInspector?
    /// Waited after "Stop" so changes made just before it are delivered (FSEvents latency + normalisation).
    let settleDelay: Duration
    let now: @Sendable () -> Date
    private var starting = false
    private var stopping: Set<Int64> = []

    public init(database: FileGuardDatabase, git: GitInspector? = GitInspector.locate(), settleDelay: Duration = .milliseconds(1500),
                now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.git = git
        self.settleDelay = settleDelay
        self.now = now
    }

    public nonisolated var gitAvailable: Bool { git != nil }
    public nonisolated var gitExecutable: String? { git?.executable }

    public func activeSession() async throws -> DeveloperSession? { try await database.activeSession() }
    public func sessions() async throws -> [DeveloperSession] { try await database.sessions() }

    public func start(name: String, folders: [FolderInput], compareGit: Bool) async throws -> DeveloperSession {
        guard !folders.isEmpty else { throw SessionError.noFolders }
        // Reserved before any await: a double "Start" can't create two running sessions (Phase 9 fix).
        guard !starting else { throw SessionError.alreadyActive(name: "a session that is starting") }
        starting = true
        defer { starting = false }
        if let a = try await database.activeSession() { throw SessionError.alreadyActive(name: a.name) }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = now()
        let title = trimmed.isEmpty ? "Session \(start.formatted(date: .abbreviated, time: .shortened))" : String(trimmed.prefix(120))
        let baseline = compareGit ? await gitSnapshots(folders) : []
        return try await database.insertSession(name: title, folderIDs: folders.map(\.id), startedAt: start,
                                                gitEnabled: compareGit, gitBaseline: baseline)
    }

    /// Stops a session: waits `settleDelay` for in-flight events, then records the end and the final Git status.
    public func stop(_ id: Int64, folders: [FolderInput]) async throws -> DeveloperSession {
        guard !stopping.contains(id) else { throw SessionError.stopping }
        stopping.insert(id)
        defer { stopping.remove(id) }
        guard let s = try await database.session(id) else { throw SessionError.notFound }
        guard s.isActive else { return s }
        try? await Task.sleep(for: settleDelay)
        let end = now()
        var final: [GitSnapshot] = []
        if s.gitEnabled {
            final = await gitSnapshots(folders.filter { s.folderIDs.contains($0.id) },
                                       only: Set(s.gitBaseline.map { "\($0.folderID.uuidString)|\($0.repoPath)" }))
            for i in final.indices {
                guard let base = s.gitBaseline.first(where: { $0.folderID == final[i].folderID && $0.repoPath == final[i].repoPath }),
                      let a = base.head, let b = final[i].head, let git,
                      let root = folders.first(where: { $0.id == final[i].folderID })?.root else { continue }
                final[i].commitsSinceBaseline = a == b ? 0 : await git.commitCount(from: a, to: b, folderRoot: root, repoPath: final[i].repoPath)
            }
        }
        guard let ended = try await database.endSession(id, at: end, gitFinal: final) else { throw SessionError.notFound }
        return ended
    }

    public func rename(_ id: Int64, to name: String, note: String?) async throws {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        try await database.renameSession(id, to: String(t.prefix(120)), note: note?.isEmpty == true ? nil : note)
    }

    /// Removes the session record only; the file history it covered is kept.
    public func delete(_ id: Int64) async throws { try await database.deleteSession(id) }

    public func report(_ id: Int64, folderNames: [MonitoredFolder.ID: String]) async throws -> SessionReport {
        guard let s = try await database.session(id) else { throw SessionError.notFound }
        let t = now()
        let end = s.endedAt ?? t
        let (events, truncated) = try await database.events(folderIDs: s.folderIDs, from: s.startedAt, to: end,
                                                            limit: SessionReportBuilder.eventCap)
        var gaps: [MonitoringGap] = []
        for f in s.folderIDs { gaps += try await database.gaps(folderID: f, overlapping: s.startedAt, end) }
        return SessionReportBuilder.build(session: s, events: events, eventsTruncated: truncated,
                                          gaps: gaps.sorted { $0.detectedAt < $1.detectedAt }, folderNames: folderNames, now: t)
    }

    // MARK: Git

    /// One snapshot per repository found in each folder. A repository is skipped (with the reason recorded) when Git
    /// isn't installed, the folder isn't readable now, or it contains cloud placeholders Git could download.
    func gitSnapshots(_ folders: [FolderInput], only: Set<String>? = nil) async -> [GitSnapshot] {
        var out: [GitSnapshot] = []
        for f in folders {
            let t = now()
            guard let root = f.root else {
                if let only {   // keep a final entry for every baseline repository so the report can say why
                    for key in only where key.hasPrefix(f.id.uuidString + "|") {
                        out.append(GitSnapshot(folderID: f.id, repoPath: String(key.dropFirst(f.id.uuidString.count + 1)), takenAt: t,
                                               unavailableReason: "The folder wasn't available when the session stopped."))
                    }
                }
                continue
            }
            var repos = GitInspector.repositories(in: root)
            if let only { repos = repos.filter { only.contains("\(f.id.uuidString)|\($0)") } }
            for repo in repos {
                let abs = repo.isEmpty ? root : root + "/" + repo
                guard let git else {
                    out.append(GitSnapshot(folderID: f.id, repoPath: repo, takenAt: t,
                                           unavailableReason: "Git isn't installed (Xcode Command Line Tools or Homebrew Git). FileGuard doesn't use /usr/bin/git, which can't run inside the App Sandbox."))
                    continue
                }
                let placeholders = (try? await database.placeholderCount(folderID: f.id, under: abs)) ?? 0
                if placeholders > 0 {
                    out.append(GitSnapshot(folderID: f.id, repoPath: repo, takenAt: t,
                                           unavailableReason: "Skipped: \(placeholders) file\(placeholders == 1 ? " is a cloud placeholder" : "s are cloud placeholders"), and Git could download them while checking."))
                    continue
                }
                out.append(await git.snapshot(folderID: f.id, folderRoot: root, repoPath: repo, now: t))
            }
        }
        return out
    }
}
