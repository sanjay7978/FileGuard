import Foundation

/// Builds a session report from stored events only (pure, deterministic; unit-tested).
public enum SessionReportBuilder {
    public static let eventCap = 50_000

    public static func build(session: DeveloperSession, events: [FileEvent], eventsTruncated: Bool, gaps: [MonitoringGap],
                             folderNames: [MonitoredFolder.ID: String], now: Date) -> SessionReport {
        let end = session.endedAt ?? now
        let ordered = events.sorted { ($0.observedAt, $0.id.uuidString) < ($1.observedAt, $1.id.uuidString) }
        var changes = netChanges(ordered)

        // Git cross-reference: the final snapshot's state for each changed path.
        let git = compareGit(session: session, observedPaths: Set(changes.flatMap { c in [key(c.folderID, c.path)] + (c.originalPath.map { [key(c.folderID, $0)] } ?? []) }))
        let finalByPath = gitStateByPath(session.gitFinal)
        let covered = session.gitFinal.filter(\.isAvailable)
        var untracked: [String] = []
        for i in changes.indices {
            let c = changes[i]
            guard covered.contains(where: { $0.folderID == c.folderID && inRepo(c.path, $0.repoPath) }) else { continue }
            if let s = finalByPath[key(c.folderID, c.path)] {
                changes[i].gitState = s
                if s == .untracked { untracked.append(displayPath(c, folderNames)) }
            } else if c.outcome != .temporary, !c.isDirectory {
                changes[i].gitReportedNothing = true
            }
        }

        var counts: [String: Int] = [:]
        for c in changes where !c.isDirectory { counts[c.outcome.rawValue, default: 0] += 1 }
        let span = max(1, end.timeIntervalSince(session.startedAt))
        let bucket = max(60, (span / 60).rounded(.up))
        var buckets: [Int: Int] = [:]
        for e in ordered { buckets[Int(e.observedAt.timeIntervalSince(session.startedAt) / bucket), default: 0] += 1 }
        let timeline = buckets.keys.sorted().map {
            SessionTimelineBucket(start: session.startedAt.addingTimeInterval(Double($0) * bucket), count: buckets[$0]!)
        }

        var statements = [SessionWording.observedOnly, SessionWording.attribution]
        if !gaps.isEmpty {
            statements.append("Monitoring had \(gaps.count) gap\(gaps.count == 1 ? "" : "s") during this session (listed below). Changes made during a gap may be missing or summarised by a later rescan.")
        }
        if eventsTruncated { statements.append("This session has more than \(eventCap) stored events; only the first \(eventCap) are included.") }
        if session.gitEnabled { statements.append(SessionWording.gitReadOnly) }
        if session.isActive { statements.append("The session is still running; this report covers it up to \(end.formatted(date: .abbreviated, time: .standard)).") }

        return SessionReport(session: session, generatedAt: now, windowEnd: end,
                             folderNames: Dictionary(uniqueKeysWithValues: folderNames.map { ($0.key.uuidString, $0.value) }),
                             changes: changes.sorted { ($0.lastObservedAt, $0.path) < ($1.lastObservedAt, $1.path) },
                             fileCounts: counts, folderChangeCount: changes.filter(\.isDirectory).count,
                             timeline: timeline, bucketSeconds: bucket, events: ordered, eventsTruncated: eventsTruncated,
                             gaps: gaps, git: git, untrackedChanged: untracked.sorted(), statements: statements)
    }

    // MARK: Net effect per item

    static func key(_ folder: MonitoredFolder.ID, _ path: String) -> String { folder.uuidString + "|" + path }

    /// Groups events by file record (or by path when there is none) and reduces each group to one outcome.
    static func netChanges(_ ordered: [FileEvent]) -> [SessionFileChange] {
        // Chain identity across renames/moves: an event whose previousPath is a tracked path continues that item.
        let bornHere: Set<FileEventKind> = [.created, .movedIntoScope, .hardLinkCreated]
        var groups: [String: [FileEvent]] = [:]
        var order: [String] = []
        var current: [String: String] = [:]   // folder|path → group key
        for e in ordered {
            var gk: String?
            if let prev = e.previousPath, let g = current.removeValue(forKey: key(e.folderID, prev)) {
                gk = g
            } else {
                gk = current[key(e.folderID, e.path)]
            }
            // A new item at a path whose previous item was removed is a different item.
            if let g = gk, bornHere.contains(e.kind), groups[g]?.last?.kind == .removed { gk = nil }
            let k = gk ?? key(e.folderID, e.path) + "#\(order.count)"
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(e)
            current[key(e.folderID, e.path)] = k
        }
        return order.compactMap { k in groups[k].flatMap(reduce) }
    }

    static func reduce(_ evs: [FileEvent]) -> SessionFileChange? {
        guard let first = evs.first, let last = evs.last else { return nil }
        let kinds = evs.map(\.kind)
        let startPath = first.previousPath ?? first.path
        let endPath = last.path
        let bornHere: Set<FileEventKind> = [.created, .movedIntoScope, .hardLinkCreated]
        let content: Set<FileEventKind> = [.modified, .replaced]
        let contentChanged = kinds.contains { content.contains($0) }
        let outcome: SessionFileChange.Outcome
        if kinds == [.transient] || kinds.allSatisfy({ $0 == .transient }) {
            outcome = .temporary
        } else if bornHere.contains(first.kind) || first.kind == .transient {
            outcome = last.kind == .removed ? .temporary : .created
        } else if last.kind == .removed {
            outcome = .removed
        } else if kinds.contains(where: { $0 == .moved || $0 == .renamed }) && startPath != endPath {
            outcome = .moved
        } else if contentChanged {
            outcome = .modified
        } else if kinds.allSatisfy({ $0 == .contentEvicted || $0 == .contentDownloaded }) {
            outcome = .cloudState
        } else if kinds.contains(where: { $0 == .moved || $0 == .renamed }) {
            outcome = .modified   // moved away and back: same path, still touched
        } else {
            outcome = .attributesOnly
        }
        return SessionFileChange(folderID: first.folderID, firstEventID: first.id, lastEventID: last.id, path: endPath,
                                 originalPath: startPath != endPath && !bornHere.contains(first.kind) ? startPath : nil,
                                 outcome: outcome, contentChanged: contentChanged,
                                 isDirectory: evs.contains { $0.itemKind == .directory },
                                 eventCount: evs.count, firstObservedAt: first.observedAt, lastObservedAt: last.observedAt,
                                 weakestConfidence: evs.map(\.confidence).max() ?? .unknown)
    }

    // MARK: Git

    static func inRepo(_ folderPath: String, _ repoPath: String) -> Bool {
        repoPath.isEmpty || folderPath == repoPath || folderPath.hasPrefix(repoPath + "/")
    }

    static func gitStateByPath(_ snaps: [GitSnapshot]) -> [String: GitChange] {
        var m: [String: GitChange] = [:]
        for s in snaps where s.isAvailable {
            for e in s.entries {
                // Untracked directories are never collapsed (--untracked-files=all), so every path is a file.
                m[key(s.folderID, s.folderPath(e.path))] = e.change
            }
        }
        return m
    }

    static func compareGit(session: DeveloperSession, observedPaths: Set<String>) -> [GitRepoComparison] {
        guard session.gitEnabled else { return [] }
        return session.gitBaseline.map { base in
            let fin = session.gitFinal.first { $0.folderID == base.folderID && $0.repoPath == base.repoPath }
            let reason = base.unavailableReason ?? fin?.unavailableReason
                ?? (fin == nil ? (session.isActive ? "The comparison is made when the session stops." : "No Git status was taken when the session stopped.") : nil)
            guard reason == nil, let fin else {
                return GitRepoComparison(folderID: base.folderID, repoPath: base.repoPath, branchAtStart: base.branch,
                                         branchAtEnd: fin?.branch, headAtStart: base.head, headAtEnd: fin?.head,
                                         commitsDuringSession: nil, newlyChanged: [], preExisting: [], noLongerChanged: [],
                                         notObserved: [], unavailableReason: reason)
            }
            func relocated(_ e: GitFileState, _ s: GitSnapshot) -> GitFileState {
                GitFileState(path: s.folderPath(e.path), originalPath: e.originalPath.map(s.folderPath), change: e.change, code: e.code)
            }
            let before = Dictionary(base.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            let after = Dictionary(fin.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            let newly = fin.entries.filter { before[$0.path] == nil }.map { relocated($0, fin) }
            let pre = fin.entries.filter { before[$0.path] != nil }.map { relocated($0, fin) }
            let gone = base.entries.filter { after[$0.path] == nil }.map { relocated($0, base) }
            let notObserved = newly.filter { e in
                !observedPaths.contains(key(base.folderID, e.path)) && !(e.originalPath.map { observedPaths.contains(key(base.folderID, $0)) } ?? false)
            }.map(\.path)
            return GitRepoComparison(folderID: base.folderID, repoPath: base.repoPath, branchAtStart: base.branch,
                                     branchAtEnd: fin.branch, headAtStart: base.head, headAtEnd: fin.head,
                                     commitsDuringSession: fin.commitsSinceBaseline, newlyChanged: newly, preExisting: pre,
                                     noLongerChanged: gone, notObserved: notObserved.sorted(), unavailableReason: nil)
        }
    }

    static func displayPath(_ c: SessionFileChange, _ names: [MonitoredFolder.ID: String]) -> String {
        "\(names[c.folderID] ?? "Folder")/\(c.path)"
    }
}
