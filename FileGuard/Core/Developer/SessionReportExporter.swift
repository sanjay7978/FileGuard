import Foundation

/// Exports a session report. Contains only what the report shows (paths and metadata of observed changes) —
/// never file contents. The user chooses where the file is saved.
public enum SessionReportExporter {
    public enum Format: String, CaseIterable, Sendable {
        case markdown, json
        public var fileExtension: String { self == .markdown ? "md" : "json" }
    }

    public static func data(_ r: SessionReport, format: Format) throws -> Data {
        switch format {
        case .markdown: Data(markdown(r).utf8)
        case .json: try json(r)
        }
    }

    public static func suggestedFileName(_ r: SessionReport, format: Format) -> String {
        let safe = r.session.name.map { "/:\\\n\r\t".contains($0) ? "-" : $0 }
        return "FileGuard Session – \(String(safe).prefix(80)).\(format.fileExtension)"
    }

    public static func json(_ r: SessionReport) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return try e.encode(r)
    }

    public static func markdown(_ r: SessionReport) -> String {
        let s = r.session
        func t(_ d: Date) -> String { d.formatted(.iso8601) }
        func esc(_ p: String) -> String { p.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "`", with: "'") }
        func folder(_ id: MonitoredFolder.ID) -> String { r.folderNames[id.uuidString] ?? "Folder" }
        var md = "# FileGuard developer session: \(esc(s.name))\n\n"
        md += "- Started: \(t(s.startedAt))\n"
        md += "- Ended: \(s.endedAt.map(t) ?? "still running (report up to \(t(r.windowEnd)))")\n"
        md += "- Folders: \(s.folderIDs.map(folder).joined(separator: ", "))\n"
        md += "- Report generated: \(t(r.generatedAt))\n"
        if let n = s.note, !n.isEmpty { md += "- Note: \(esc(n))\n" }
        md += "\n## Summary\n\n"
        for o in SessionFileChange.Outcome.allCases where r.count(o) > 0 { md += "- \(o.displayName): \(r.count(o)) file\(r.count(o) == 1 ? "" : "s")\n" }
        if r.totalFileChanges == 0 { md += "- No file changes were observed.\n" }
        if r.folderChangeCount > 0 { md += "- Folders created, moved or removed: \(r.folderChangeCount)\n" }
        md += "- Stored events: \(r.events.count)\(r.eventsTruncated ? " (truncated)" : "")\n"
        md += "\n## About this report\n\n" + r.statements.map { "- \($0)\n" }.joined()

        md += "\n## Changed files\n\n"
        if r.changes.isEmpty { md += "None observed.\n" } else {
            md += "| Outcome | Folder | Path | Was | Git at stop | Events | Confidence | Last observed |\n|---|---|---|---|---|---|---|---|\n"
            for c in r.changes {
                let git = c.gitState?.displayName ?? (c.gitReportedNothing ? "not reported" : "—")
                md += "| \(c.outcome.displayName)\(c.isDirectory ? " (folder)" : "")\(c.contentChanged && c.outcome == .moved ? " + edited" : "") | \(esc(folder(c.folderID))) | `\(esc(c.path))` | \(c.originalPath.map { "`\(esc($0))`" } ?? "") | \(git) | \(c.eventCount) | \(c.weakestConfidence.displayName) | \(t(c.lastObservedAt)) |\n"
            }
        }
        if !r.untrackedChanged.isEmpty {
            md += "\n## Untracked files changed during the session (per Git at stop)\n\n" + r.untrackedChanged.map { "- `\(esc($0))`\n" }.joined()
        }
        if !r.git.isEmpty {
            md += "\n## Git comparison (read-only)\n\n"
            for g in r.git {
                md += "### \(esc(folder(g.folderID)))\(g.repoPath.isEmpty ? "" : "/" + esc(g.repoPath))\n\n"
                if let why = g.unavailableReason { md += "Not available: \(esc(why))\n\n"; continue }
                md += "- Branch: \(g.branchAtStart ?? "detached/none") → \(g.branchAtEnd ?? "detached/none")\n"
                md += "- HEAD: \(g.headAtStart.map { String($0.prefix(12)) } ?? "none") → \(g.headAtEnd.map { String($0.prefix(12)) } ?? "none")"
                md += g.commitsDuringSession.map { " (\($0) new commit\($0 == 1 ? "" : "s"))" } ?? (g.headChanged ? " (commit count unknown)" : "")
                md += "\n- Newly changed: \(g.newlyChanged.count), already changed at start: \(g.preExisting.count), no longer changed: \(g.noLongerChanged.count)\n"
                for e in g.newlyChanged { md += "  - \(e.change.displayName): `\(esc(e.path))`\n" }
                if !g.notObserved.isEmpty {
                    md += "- Reported by Git but not observed by FileGuard during the session (changed before monitoring, during a gap, or only in the index):\n"
                    md += g.notObserved.map { "  - `\(esc($0))`\n" }.joined()
                }
                md += "\n"
            }
        }
        if !r.gaps.isEmpty {
            md += "\n## Monitoring gaps during the session\n\n"
            for g in r.gaps { md += "- \(t(g.startedAt ?? g.detectedAt)) – \(g.endedAt.map(t) ?? "open"): \(g.reason.displayName). \(esc(g.detail))\n" }
        }
        md += "\n## Timeline (events per \(Int(r.bucketSeconds / 60)) min)\n\n"
        md += r.timeline.isEmpty ? "No events.\n" : r.timeline.map { "- \(t($0.start)): \($0.count)\n" }.joined()
        return md
    }
}
