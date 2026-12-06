import Foundation

/// Reconstructs what happened to one file from recorded evidence (ADR-0012).
///
/// Rules:
///  - Every step comes from a stored event of this file, or from a stored folder move/rename that changed its
///    path (cited). Path changes with no surviving evidence are reported as a finding — never invented as a step.
///  - The current location is checked on disk and confirmed by identity (device + inode) before it is
///    called "verified". Only verified paths may be revealed in Finder.
///  - Other files that share a name, identity or timing are listed as *candidates* with a reason and a
///    confidence. They are never merged into this file's history.
///  - Missing knowledge is stated: where history starts, unknown origin, unknown destination, gaps.
public struct InvestigationEngine: Sendable {
    public let database: FileGuardDatabase
    public let probe: any FileSystemProbe
    /// Absolute root of a folder that is being monitored now (nil: not monitored / unavailable / demo).
    public let folderRoot: @Sendable (MonitoredFolder.ID) -> String?
    public let folderName: @Sendable (MonitoredFolder.ID) -> String
    public let isDemoFolder: @Sendable (MonitoredFolder.ID) -> Bool
    /// How close in time two records must be to be suggested as the same file moving between places.
    public var continuationWindow: TimeInterval = 120

    public init(database: FileGuardDatabase, probe: any FileSystemProbe = LocalFileSystemProbe(),
                folderRoot: @escaping @Sendable (MonitoredFolder.ID) -> String?,
                folderName: @escaping @Sendable (MonitoredFolder.ID) -> String = { _ in "the folder" },
                isDemoFolder: @escaping @Sendable (MonitoredFolder.ID) -> Bool = { _ in false }) {
        self.database = database
        self.probe = probe
        self.folderRoot = folderRoot
        self.folderName = folderName
        self.isDemoFolder = isDemoFolder
    }

    public func investigate(recordID: Int64, now: Date = Date()) async throws -> Investigation? {
        guard let record = try await database.record(id: recordID) else { return nil }
        let events = try await database.history(ofRecord: recordID)
        let visits = try await database.pathHistory(ofRecord: recordID)
        let end = record.removedAt ?? now

        var findings: [Finding] = []
        var steps = eventSteps(events)
        let (folderSteps, unexplained) = try await folderMoveSteps(record: record, visits: visits, events: events)
        steps += folderSteps
        steps.sort { $0.at != $1.at ? $0.at < $1.at : $0.id < $1.id }
        if !unexplained.isEmpty {
            findings.append(Finding(topic: .retention, severity: .uncertain, title: "Part of the history is no longer available",
                                    detail: "FileGuard knows this file was at \(unexplained.map { "“\($0)”" }.joined(separator: ", ")), but the change that moved it there is no longer recorded (older events may have been removed by history retention). No step is shown for it.",
                                    evidence: Evidence(basis: ["recorded paths without a surviving event"])))
        }

        let locations = segments(visits, removedAt: record.removedAt)
        let verdict = try await locate(record, events: events)
        let gaps = try await database.gaps(folderID: record.folderID, overlapping: record.firstSeenAt, end)
        var related = try await relatedFiles(record, events: events, verdict: verdict, findings: &findings)
        related.sort { ($0.relation.rawValue, $0.record.id) < ($1.relation.rawValue, $1.record.id) }

        findings += startAndEndFindings(record, events: events, verdict: verdict)
        findings += eventPatternFindings(events, steps: steps)
        if !gaps.isEmpty {
            findings.append(Finding(topic: .gaps, severity: .uncertain,
                                    title: "\(gaps.count) monitoring gap\(gaps.count == 1 ? "" : "s") during this file's history",
                                    detail: "During \(gaps.count == 1 ? "this period" : "these periods") (\(Set(gaps.map(\.reason.displayName)).sorted().joined(separator: ", "))) changes may be missing, merged or found only by a rescan.",
                                    evidence: Evidence(basis: gaps.map { "\($0.reason.displayName) at \($0.detectedAt.formatted(date: .abbreviated, time: .shortened))" })))
        }
        findings.sort { $0.severity != $1.severity ? $0.severity > $1.severity : $0.title < $1.title }

        var overall = steps.map(\.confidence).max() ?? .unknown
        if related.contains(where: { [.reusedIdentity, .hardLink, .probablySameFileReturning].contains($0.relation) }) {
            overall = max(overall, .inferredLow)
        }
        let names = orderedNames(visits, current: record.currentName)
        return Investigation(record: record, steps: steps, locations: locations, verdict: verdict, findings: findings,
                             related: related, gaps: gaps, names: names, overallConfidence: overall,
                             summary: summarize(record, steps: steps, names: names, verdict: verdict, findings: findings, overall: overall),
                             investigatedAt: now)
    }

    // MARK: - Steps

    private func eventSteps(_ events: [FileEvent]) -> [InvestigationStep] {
        events.map { e in
            InvestigationStep(id: "e-\(e.id.uuidString)", kind: .event(e.kind), at: e.observedAt, fromPath: e.previousPath,
                              toPath: e.path, confidence: e.confidence, summary: describe(e),
                              evidence: .event(e, basisFor(e)))
        }
    }

    private func describe(_ e: FileEvent) -> String {
        let name = Self.name(e.path)
        switch e.kind {
        case .created: return e.previousPath.map { "Created as “\(Self.name($0))”, then named “\(name)”" } ?? "Created as “\(name)”"
        case .modified: return "Contents changed"
        case .metadataChanged: return "Attributes or permissions changed"
        case .renamed: return "Renamed from “\(Self.name(e.previousPath ?? ""))” to “\(name)”"
        case .moved: return "Moved from \(Self.parent(e.previousPath ?? "")) to \(Self.parent(e.path))"
        case .replaced: return "Saved by replacing the file (its identity changed)"
        case .hardLinkCreated: return "Got another name (hard link) “\(name)”"
        case .removed: return "Left the monitored folder or was removed"
        case .movedIntoScope: return "Arrived in the monitored folder"
        case .transient: return "Existed briefly"
        case .contentEvicted: return "Contents removed from this Mac; the file stayed in the folder as a cloud placeholder"
        case .contentDownloaded: return "Contents downloaded to this Mac"
        }
    }

    private func basisFor(_ e: FileEvent) -> String {
        switch e.confidence {
        case .observed: "macOS reported this change and the file's state confirmed it"
        case .inferredHigh: "Reconstructed from the file's identity (device and inode)"
        case .inferredLow: "Reconstructed with limited evidence"
        case .unknown: "Basis unknown"
        }
    }

    /// Paths the file had that its own events don't explain: find the folder rename/move that caused each.
    private func folderMoveSteps(record: FileRecord, visits: [FileGuardDatabase.PathVisit],
                                 events: [FileEvent]) async throws -> ([InvestigationStep], [String]) {
        let explained = Set(events.map(\.path))
        var steps: [InvestigationStep] = []
        var unexplained: [String] = []
        for (i, v) in visits.enumerated() where i > 0 && !explained.contains(v.path) {
            let moves = try await database.folderMoves(folderID: record.folderID, from: v.firstSeen.addingTimeInterval(-2),
                                                       to: v.firstSeen.addingTimeInterval(2))
            let earlier = Set(visits[..<i].map(\.path))
            let cause = moves.first { m in
                guard let prev = m.previousPath, v.path.hasPrefix(m.path + "/") else { return false }
                return earlier.contains(prev + v.path.dropFirst(m.path.count))
            }
            if let m = cause, let prev = m.previousPath {
                let from = prev + v.path.dropFirst(m.path.count)
                let conf = max(m.confidence, .inferredHigh)
                steps.append(InvestigationStep(id: "f-\(m.id.uuidString)-\(i)", kind: .movedWithFolder(folderFrom: prev, folderTo: m.path),
                                               at: m.observedAt, fromPath: from, toPath: v.path, confidence: conf,
                                               summary: "Moved with its folder “\(prev)” → “\(m.path)”",
                                               evidence: Evidence(eventIDs: [m.id], fsEventIDs: m.sourceEventIDs,
                                                                  basis: ["The folder containing it was \(m.kind == .renamed ? "renamed" : "moved"); macOS sends no separate event for items inside"])))
            } else {
                unexplained.append(v.path)
            }
        }
        return (steps, unexplained)
    }

    private func segments(_ visits: [FileGuardDatabase.PathVisit], removedAt: Date?) -> [LocationSegment] {
        visits.enumerated().map { i, v in
            LocationSegment(path: v.path, since: v.firstSeen, until: i + 1 < visits.count ? visits[i + 1].firstSeen : removedAt)
        }
    }

    private func orderedNames(_ visits: [FileGuardDatabase.PathVisit], current: String) -> [String] {
        var seen = Set<String>()
        var out = visits.map { Self.name($0.path) }.filter { seen.insert($0).inserted }
        if !seen.contains(current) { out.append(current) }
        return out
    }

    // MARK: - Location

    private func locate(_ r: FileRecord, events: [FileEvent]) async throws -> LocationVerdict {
        if isDemoFolder(r.folderID) { return .demo(path: r.currentPath) }
        switch r.status {
        case .merged:
            return .mergedIntoAnother(recordID: try await database.mergedInto(recordID: r.id) ?? r.id)
        case .removed:
            let at = r.removedAt ?? r.lastSeenAt
            guard let last = events.last, last.kind == .removed, let raw = last.rawFlags else {
                return .removedUnknown(lastPath: r.currentPath, at: at)
            }
            let flags = FSEventFlags(rawValue: raw)
            if flags.contains(.removed) { return .unlinked(lastPath: r.currentPath, at: at) }
            if flags.contains(.renamed) { return .leftMonitoredFolder(lastPath: r.currentPath, at: at) }
            return .removedUnknown(lastPath: r.currentPath, at: at)
        case .present:
            guard let root = folderRoot(r.folderID) else {
                return .unverified(path: r.currentPath, reason: "its folder isn't being monitored or is unavailable right now")
            }
            let abs = r.currentPath == "." ? root : root + "/" + r.currentPath
            switch probe.stat(abs) {
            case .entry(let e):
                if r.identity == nil || e.identity == r.identity { return .verifiedPresent(path: r.currentPath) }
                return .differentItemAtPath(path: r.currentPath)
            case .inaccessible:
                return .unverified(path: r.currentPath, reason: "FileGuard can't read that location")
            case .missing:
                if let id = r.identity {
                    for p in try await database.snapshotPaths(folderID: r.folderID, identity: id) {
                        if case .entry(let e) = probe.stat(p), e.identity == id {
                            return .foundElsewhere(path: SnapshotScanner.relative(p, to: root))
                        }
                    }
                }
                return .notAtLastKnownPath(path: r.currentPath)
            }
        }
    }

    // MARK: - Related files (candidates only)

    private func relatedFiles(_ r: FileRecord, events: [FileEvent], verdict: LocationVerdict,
                              findings: inout [Finding]) async throws -> [RelatedFile] {
        var out: [RelatedFile] = []
        var seen = Set<Int64>()
        let end = r.removedAt ?? Date.distantFuture

        // Temporary files of atomic saves first: they share the new content's identity, so they must not be
        // mistaken for hard links or a reused identifier below.
        for m in try await database.recordsMerged(into: r.id) {
            out.append(RelatedFile(record: m, relation: .mergedTemporary, confidence: .inferredHigh,
                                   reason: "A temporary file that an app renamed over this file when saving."))
            seen.insert(m.id)
        }
        let mergedTarget = r.status == .merged ? try await database.mergedInto(recordID: r.id) : nil

        // Same identity elsewhere: cross-folder move, hard link, or a reused identifier.
        if let id = r.identity {
            for o in try await database.records(withIdentity: id, excluding: r.id) where !seen.contains(o.id) && o.id != mergedTarget {
                let oEnd = o.removedAt ?? Date.distantFuture
                let overlaps = o.firstSeenAt < end && r.firstSeenAt < oEnd
                if o.folderID != r.folderID, let gone = r.removedAt,
                   o.firstSeenAt >= gone.addingTimeInterval(-2), o.firstSeenAt <= gone.addingTimeInterval(continuationWindow) {
                    out.append(RelatedFile(record: o, relation: .continuedInAnotherFolder, confidence: .inferredHigh,
                                           reason: "The same file identity appeared in \(folderName(o.folderID)) \(Self.seconds(o.firstSeenAt.timeIntervalSince(gone))) after it left. This looks like a move between monitored folders."))
                } else if o.folderID != r.folderID, let oGone = o.removedAt,
                          r.firstSeenAt >= oGone.addingTimeInterval(-2), r.firstSeenAt <= oGone.addingTimeInterval(continuationWindow) {
                    out.append(RelatedFile(record: o, relation: .cameFromAnotherFolder, confidence: .inferredHigh,
                                           reason: "A file with the same identity left \(folderName(o.folderID)) \(Self.seconds(r.firstSeenAt.timeIntervalSince(oGone))) before this one arrived."))
                } else if overlaps && o.folderID == r.folderID {
                    out.append(RelatedFile(record: o, relation: .hardLink, confidence: .observed,
                                           reason: "Exists at the same time with the same identity: another name for the same file."))
                } else {
                    // Same folder, different time. If the later of the two ARRIVED by a move (not created), it is
                    // probably the same file coming back; if it was created, the identifier was reused.
                    let later = o.firstSeenAt > r.firstSeenAt ? o : r
                    let laterArrival = later.id == r.id ? events.first : try await database.firstEvent(ofRecord: o.id)
                    if laterArrival?.kind == .movedIntoScope {
                        out.append(RelatedFile(record: o, relation: .probablySameFileReturning, confidence: .inferredLow,
                                               reason: o.firstSeenAt > r.firstSeenAt
                                                ? "The same identity came back into this folder later. It is probably this file returning (for example restored from the Trash), but FileGuard can't be sure."
                                                : "An earlier file with the same identity left this folder before this one arrived. It is probably the same file returning, but FileGuard can't be sure."))
                    } else {
                        out.append(RelatedFile(record: o, relation: .reusedIdentity, confidence: .unknown,
                                               reason: "Had the same identity at a different time, but was created separately. The filesystem reused the identifier; treat it as a different file."))
                    }
                }
                seen.insert(o.id)
            }
        }
        if out.contains(where: { $0.relation == .reusedIdentity }) {
            findings.append(Finding(topic: .identityReused, severity: .uncertain, title: "Its file identifier was reused",
                                    detail: "Another file had the same device and inode at a different time. FileGuard did not merge them, but matching by identity alone is less reliable for this file.",
                                    evidence: Evidence(basis: ["identical device and inode on records with non-overlapping lifetimes"])))
        }
        if out.contains(where: { $0.relation == .probablySameFileReturning }) {
            findings.append(Finding(topic: .identityReused, severity: .uncertain, title: "It may have left and come back",
                                    detail: "Another record in this folder has the same identity at a different time and arrived by a move. They are probably the same file, but FileGuard keeps them separate because it can't prove it.",
                                    evidence: Evidence(basis: ["same device and inode", "the later record arrived via a move"])))
        }
        if out.contains(where: { $0.relation == .hardLink }) || events.contains(where: { $0.kind == .hardLinkCreated }) {
            findings.append(Finding(topic: .hardLink, severity: .uncertain, title: "This file has more than one name",
                                    detail: "Hard links are several names for the same data. A change through one name affects them all, and which name a change was made through is ambiguous.",
                                    evidence: Evidence(eventIDs: events.filter { $0.kind == .hardLinkCreated }.map(\.id), basis: ["same identity under different names at the same time"])))
        }
        if out.contains(where: { $0.relation == .continuedInAnotherFolder || $0.relation == .cameFromAnotherFolder }) {
            findings.append(Finding(topic: .crossFolder, severity: .info, title: "It moved between monitored folders",
                                    detail: "FileGuard keeps a separate history per folder; the linked record continues the story (same identity, close in time).",
                                    evidence: Evidence(basis: ["same device and inode", "appeared within \(Int(continuationWindow)) s"])))
        }

        // Possible continuation where identity can't link (other volume, unmonitored hop, copy): name + size only.
        let leftOrRemoved: Bool = switch verdict {
        case .leftMonitoredFolder, .unlinked, .removedUnknown: true
        default: false
        }
        if leftOrRemoved, let gone = r.removedAt {
            for o in try await database.records(firstSeenFrom: gone.addingTimeInterval(-2), to: gone.addingTimeInterval(continuationWindow), excluding: r.id)
            where !seen.contains(o.id) && o.currentName.searchNormalized == r.currentName.searchNormalized && o.identity != r.identity
                && (r.size == nil || o.size == nil || r.size == o.size) {
                out.append(RelatedFile(record: o, relation: .possibleContinuation, confidence: .inferredLow,
                                       reason: "A file with the same name\(r.size != nil && r.size == o.size ? " and size" : "") appeared in \(folderName(o.folderID)) \(Self.seconds(o.firstSeenAt.timeIntervalSince(gone))) later, with a different identity. It could be this file moved to another disk, or a copy. Not confirmed."))
                seen.insert(o.id)
            }
        }
        if let first = events.first, first.kind == .movedIntoScope || first.kind == .created {
            for o in try await database.records(removedFrom: r.firstSeenAt.addingTimeInterval(-continuationWindow), to: r.firstSeenAt.addingTimeInterval(2), excluding: r.id)
            where !seen.contains(o.id) && o.currentName.searchNormalized == r.currentName.searchNormalized && o.identity != r.identity
                && (r.size == nil || o.size == nil || r.size == o.size) {
                out.append(RelatedFile(record: o, relation: .possibleContinuation, confidence: .inferredLow,
                                       reason: "A file with the same name\(r.size != nil && r.size == o.size ? " and size" : "") left \(folderName(o.folderID)) shortly before this one appeared. This one may have come from there (a move across disks, or a copy). Not confirmed."))
                seen.insert(o.id)
            }
        }

        // Same name, different file.
        let names = Array(Set([r.currentName] + (try await database.pathHistory(ofRecord: r.id)).map { Self.name($0.path) }))
        let namesakes = try await database.records(sharingNames: names, excluding: r.id).filter { !seen.contains($0.id) }
        for o in namesakes {
            out.append(RelatedFile(record: o, relation: .sameName, confidence: .unknown,
                                   reason: "Has had the same name, but it is a different file (different identity or history). Names alone don't identify files."))
        }
        if !namesakes.isEmpty {
            findings.append(Finding(topic: .sameName, severity: .info,
                                    title: "\(namesakes.count) other file\(namesakes.count == 1 ? " has" : "s have") had the same name",
                                    detail: "FileGuard tells them apart by file identity and history, not by name. They are listed under “Possibly related”, not merged.",
                                    evidence: Evidence(basis: ["same name, different identity or history"])))
        }
        return out
    }

    // MARK: - Findings about the edges of knowledge

    private func startAndEndFindings(_ r: FileRecord, events: [FileEvent], verdict: LocationVerdict) -> [Finding] {
        var out: [Finding] = []
        let first = events.first
        let createdHere = first.map { [.created, .hardLinkCreated].contains($0.kind) && $0.confidence != .inferredLow } ?? false
        if let first, first.kind == .movedIntoScope {
            out.append(Finding(topic: .originUnknown, severity: .uncertain, title: "Where it came from is unknown",
                               detail: "It arrived in the monitored folder on \(first.observedAt.formatted(date: .abbreviated, time: .shortened)) from a location FileGuard doesn't monitor.",
                               evidence: .event(first, "first event: moved in")))
        } else if !createdHere {
            let how = first.map { "(first event: \($0.kind.displayName.lowercased()))" } ?? "(no events remain)"
            out.append(Finding(topic: .historyStart, severity: .info, title: "History starts when FileGuard first saw it",
                               detail: "FileGuard first recorded this file on \(r.firstSeenAt.formatted(date: .abbreviated, time: .shortened)) \(how). What happened before that is not known.",
                               evidence: first.map { .event($0) } ?? Evidence(basis: ["record first seen"])))
        }
        switch verdict {
        case .leftMonitoredFolder(let p, let at):
            out.append(Finding(topic: .fateUnknown, severity: .uncertain, title: "Where it went is unknown",
                               detail: "On \(at.formatted(date: .abbreviated, time: .shortened)) it was moved or renamed out of \(Self.parent(p)). This usually means the Trash or another folder. FileGuard can't see the destination. This is not proof it was deleted.",
                               evidence: events.last.map { .event($0, "macOS reported a rename on its old path") } ?? Evidence()))
        case .unlinked(_, let at):
            out.append(Finding(topic: .fateUnknown, severity: .info, title: "Removed — but not necessarily gone",
                               detail: "On \(at.formatted(date: .abbreviated, time: .shortened)) macOS reported it unlinked from the folder (for example by rm or an app). A backup, copy or the Trash may still have it.",
                               evidence: events.last.map { .event($0, "macOS reported it removed") } ?? Evidence()))
        case .removedUnknown(_, let at):
            out.append(Finding(topic: .fateUnknown, severity: .uncertain, title: "How it disappeared is unknown",
                               detail: "FileGuard found it missing on \(at.formatted(date: .abbreviated, time: .shortened)) (for example with its folder, by being overwritten, or during a rescan). It doesn't know what happened to it.",
                               evidence: events.last.map { .event($0) } ?? Evidence(basis: ["record marked removed"])))
        case .notAtLastKnownPath(let p):
            out.append(Finding(topic: .locationCheck, severity: .uncertain, title: "Not where FileGuard last saw it",
                               detail: "Nothing is at “\(p)” right now, and FileGuard hasn't recorded where it went yet (the change may still be processing, or it happened during a gap).",
                               evidence: Evidence(basis: ["checked on disk just now"])))
        case .differentItemAtPath(let p):
            out.append(Finding(topic: .locationCheck, severity: .uncertain, title: "Something else is at its last known path",
                               detail: "An item exists at “\(p)”, but it has a different identity, so it may be a new version saved by an app, or an unrelated file.",
                               evidence: Evidence(basis: ["checked on disk just now: identity differs"])))
        default:
            break
        }
        return out
    }

    private func eventPatternFindings(_ events: [FileEvent], steps: [InvestigationStep]) -> [Finding] {
        var out: [Finding] = []
        let replaced = events.filter { $0.kind == .replaced }
        if !replaced.isEmpty {
            out.append(Finding(topic: .atomicSave, severity: .info,
                               title: "Saved by replacement \(replaced.count) time\(replaced.count == 1 ? "" : "s")",
                               detail: "The app that saved it wrote a new file and swapped it in, which gives the file a new identity. FileGuard follows it by its path across these saves.",
                               evidence: Evidence(eventIDs: replaced.map(\.id), fsEventIDs: replaced.flatMap(\.sourceEventIDs), basis: ["identity changed at the same path"])))
        }
        let clones = events.filter { $0.notes.contains { $0.contains("clone") } }
        if !clones.isEmpty {
            out.append(Finding(topic: .copy, severity: .info, title: "Created as a copy",
                               detail: "macOS marked it as an APFS clone of another file. The original isn't identified.",
                               evidence: Evidence(eventIDs: clones.map(\.id), fsEventIDs: clones.flatMap(\.sourceEventIDs), basis: ["ItemCloned flag"])))
        }
        let weak = steps.filter { $0.confidence >= .inferredLow }
        if !weak.isEmpty {
            out.append(Finding(topic: .inferredSteps, severity: .uncertain,
                               title: "\(weak.count) step\(weak.count == 1 ? " is" : "s are") uncertain",
                               detail: "These steps are plausible but rest on limited evidence (for example an unknown source, or a rescan after missed events).",
                               evidence: Evidence(eventIDs: weak.flatMap(\.evidence.eventIDs), basis: weak.map(\.summary))))
        } else if steps.contains(where: { $0.confidence == .inferredHigh }) {
            let n = steps.filter { $0.confidence == .inferredHigh }.count
            out.append(Finding(topic: .inferredSteps, severity: .info,
                               title: "\(n) step\(n == 1 ? " was" : "s were") reconstructed from the file's identity",
                               detail: "macOS doesn't say which old name became which new one; FileGuard matched them because the file kept the same identity.",
                               evidence: Evidence(basis: ["same device and inode before and after"])))
        }
        return out
    }

    // MARK: - Summary (facts only)

    private func summarize(_ r: FileRecord, steps: [InvestigationStep], names: [String], verdict: LocationVerdict,
                           findings: [Finding], overall: Confidence) -> String {
        var parts: [String] = []
        let firstName = names.first ?? r.currentName
        let startedHere = findings.allSatisfy { $0.topic != .historyStart && $0.topic != .originUnknown }
        parts.append(startedHere
            ? "“\(firstName)” was first recorded on \(r.firstSeenAt.formatted(date: .abbreviated, time: .shortened))."
            : "FileGuard first saw “\(firstName)” on \(r.firstSeenAt.formatted(date: .abbreviated, time: .shortened)); its earlier history is unknown.")
        let renames = steps.filter { if case .event(.renamed) = $0.kind { return true }; return false }.count
        let moves = steps.filter {
            switch $0.kind {
            case .event(.moved), .movedWithFolder: return true
            default: return false
            }
        }.count
        if renames + moves > 0 {
            var bits: [String] = []
            if renames > 0 { bits.append("renamed \(renames) time\(renames == 1 ? "" : "s")") }
            if moves > 0 { bits.append("moved \(moves) time\(moves == 1 ? "" : "s")") }
            parts.append("It was \(bits.joined(separator: " and "))\(names.count > 1 ? " (\(names.joined(separator: " → ")))" : "").")
        }
        switch verdict {
        case .verifiedPresent(let p): parts.append("It is at “\(p)” — checked on disk just now.")
        case .foundElsewhere(let p): parts.append("It is now at “\(p)” (checked on disk), which FileGuard hasn't recorded as a move yet.")
        case .unverified(let p, let why): parts.append("It was last recorded at “\(p)”; this can't be checked because \(why).")
        case .notAtLastKnownPath(let p): parts.append("It was last recorded at “\(p)”, but it isn't there now.")
        case .differentItemAtPath(let p): parts.append("A different item is now at “\(p)”.")
        case .leftMonitoredFolder(let p, _): parts.append("It left the monitored folder from “\(p)”; the destination is unknown (often the Trash).")
        case .unlinked(let p, _): parts.append("It was removed from “\(p)”. That is not proof the data is gone.")
        case .removedUnknown(let p, _): parts.append("It is no longer at “\(p)”, and how it disappeared is unknown.")
        case .mergedIntoAnother: parts.append("It was a temporary file that became another file's new version.")
        case .demo: parts.append("This is demo data, not a file on this Mac.")
        }
        if overall >= .inferredLow || findings.contains(where: { $0.severity == .uncertain }) {
            parts.append("Parts of this history are uncertain — see the notes below.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Helpers

    static func name(_ p: String) -> String { (p as NSString).lastPathComponent }
    static func parent(_ p: String) -> String {
        let d = (p as NSString).deletingLastPathComponent
        return d.isEmpty ? "the top of the folder" : "“\(d)”"
    }
    static func seconds(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.rounded()))
        return s < 90 ? "\(s) s" : "\(s / 60) min"
    }
}
