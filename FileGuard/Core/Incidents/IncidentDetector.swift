import Foundation

/// Explainable, rule-based detection over sliding time windows (Phase 6, ADR-0013).
///
/// A value type driven only by the events it is given (their observation times), so the same workload always
/// produces the same incidents — and tests can replay normal and unusual workloads exactly.
///
/// Grouping: once a rule's threshold is crossed, an incident opens with everything in the window. Further
/// matching changes that arrive within `groupingWindowSeconds` of the last evidence extend the SAME incident
/// (a 2,000-file deletion is one incident, not forty). After a quiet period the group closes.
public struct IncidentDetector: Sendable {
    public struct Key: Hashable, Sendable {
        public let folder: MonitoredFolder.ID
        public let rule: IncidentRule
    }

    struct Item: Sendable {
        let at: Date
        let path: String
        let eventID: UUID
        let kind: FileEventKind
        let flags: UInt32?
    }

    /// A time-ordered sliding window with O(1) amortised append/trim and a distinct-path count (Phase 9: the
    /// previous copy-on-every-event arrays made bursts quadratic inside the monitoring pipeline).
    struct TimeWindow: Sendable {
        private var items: [Item] = []
        private var head = 0
        private var pathCounts: [String: Int] = [:]
        var count: Int { items.count - head }
        var distinctPaths: Int { pathCounts.count }
        var all: ArraySlice<Item> { items[head...] }

        mutating func append(_ i: Item) {
            items.append(i)
            pathCounts[i.path, default: 0] += 1
        }

        /// Drops items observed before `cutoff` (from the oldest end; input is in observation order).
        mutating func trim(before cutoff: Date) {
            while head < items.count, items[head].at < cutoff {
                let p = items[head].path
                if let c = pathCounts[p], c > 1 { pathCounts[p] = c - 1 } else { pathCounts[p] = nil }
                head += 1
            }
            if head > 1024 && head * 2 > items.count {
                items.removeFirst(head)
                head = 0
            }
        }
    }

    typealias Touched = [Key: (wasNew: Bool, previousSeverity: IncidentSeverity?, newEvidence: [UUID])]

    struct Group: Sendable {
        var incident: Incident
        var paths: Set<String>
        var orderedPaths: [String]
        var eventIDs: [UUID]
        var movedOut = 0
        var unlinked = 0
        var removedUnknown = 0
        var totalEvents = 0
    }

    public struct Baseline: Sendable, Equatable {
        /// Average number of events per baseline window (e.g. per 10 minutes) over recent history.
        public let averagePerWindow: Double
        /// How much history the average is based on.
        public let historyHours: Double
        public init(averagePerWindow: Double, historyHours: Double) {
            self.averagePerWindow = averagePerWindow
            self.historyHours = historyHours
        }
    }

    public var settings: DetectionSettings
    private var windows: [Key: TimeWindow] = [:]
    private var groups: [Key: Group] = [:]
    private var activity: [MonitoredFolder.ID: TimeWindow] = [:]
    private var baselines: [MonitoredFolder.ID: Baseline] = [:]
    private var gapIncidents: [UUID: Incident] = [:]   // gap id → incident

    public init(settings: DetectionSettings = .default) { self.settings = settings }

    public mutating func setBaseline(_ b: Baseline?, for folder: MonitoredFolder.ID) { baselines[folder] = b }

    /// The user reviewed or dismissed an incident: stop extending it (new evidence opens a new incident).
    public mutating func close(incidentID: UUID) {
        for (k, g) in groups where g.incident.id == incidentID { groups[k] = nil }
    }

    /// Evidence (event ids) behind an open incident, for persistence.
    public func evidence(for incidentID: UUID) -> [UUID] {
        groups.values.first { $0.incident.id == incidentID }?.eventIDs ?? []
    }

    // MARK: - Events

    /// Feeds a batch of stored events. Returns incident updates (opened / grew) and, per incident, the ids of the
    /// events newly attached as evidence.
    public mutating func ingest(_ events: [FileEvent], folderName: (MonitoredFolder.ID) -> String) -> [(IncidentUpdate, [UUID])] {
        var touched: Touched = [:]
        for e in events.sorted(by: { $0.observedAt < $1.observedAt }) where e.origin == .live && e.kind != .transient {
            let excluded = settings.isExcluded(e.path) && (e.previousPath.map(settings.isExcluded) ?? true)
            if excluded { continue }
            let item = Item(at: e.observedAt, path: e.path, eventID: e.id, kind: e.kind, flags: e.rawFlags)
            for rule in rules(for: e) {
                guard let threshold = settings.threshold(for: rule), threshold.enabled else { continue }
                let key = Key(folder: e.folderID, rule: rule)
                // Take the window out of the dictionary while changing it, so it is uniquely owned and changed in
                // place (`dict[key]!.mutate()` copied it on every event in unoptimised builds — measured).
                var window = windows.removeValue(forKey: key) ?? TimeWindow()
                window.append(item)
                window.trim(before: item.at.addingTimeInterval(-Double(threshold.windowSeconds)))
                let distinct = window.distinctPaths
                windows[key] = window

                if let last = groups[key]?.incident.lastEventAt,
                   item.at.timeIntervalSince(last) <= Double(settings.groupingWindowSeconds) {
                    extend(key, with: item, touched: &touched)
                    continue
                }
                groups[key] = nil   // any previous group is finished
                guard distinct >= threshold.count else { continue }
                let w = windows[key]!.all
                var g = Group(incident: Incident(folderID: e.folderID, rule: rule, severity: .medium, openedAt: item.at,
                                                 title: rule.displayName, explanation: "",
                                                 thresholdDescription: threshold.description),
                              paths: [], orderedPaths: [], eventIDs: [])
                for i in w { add(i, to: &g) }
                groups[key] = g
                windows[key] = TimeWindow()   // window evidence now belongs to the incident
                touched[key] = (true, nil, w.map(\.eventID))
            }
            if settings.unusualActivity.enabled { trackActivity(item, folder: e.folderID, touched: &touched) }
        }

        var out: [(IncidentUpdate, [UUID])] = []
        for (key, t) in touched {
            guard var g = groups[key] else { continue }
            describe(&g, folderName: folderName(key.folder))
            groups[key] = g
            if t.wasNew {
                out.append((.opened(g.incident), t.newEvidence))
            } else {
                out.append((.grew(g.incident, escalated: (t.previousSeverity ?? g.incident.severity) < g.incident.severity), t.newEvidence))
            }
        }
        return out.sorted { $0.0.incident.openedAt < $1.0.incident.openedAt }
    }

    private func rules(for e: FileEvent) -> [IncidentRule] {
        var r: [IncidentRule] = []
        switch e.kind {
        case .removed: r.append(.bulkRemoval)
        case .modified, .replaced: r.append(.bulkModification)
        case .renamed, .moved: r.append(.massRename)
        default: break
        }
        let important = settings.importantPaths(for: e.folderID)
        if !important.isEmpty, [.removed, .renamed, .moved, .replaced, .modified].contains(e.kind) {
            let paths = [e.path] + (e.previousPath.map { [$0] } ?? [])
            if paths.contains(where: { p in important.contains { $0 == "." || p == $0 || p.hasPrefix($0 + "/") } }) {
                r.append(.importantFolderChange)
            }
        }
        return r
    }

    /// Adds evidence to an open group, mutating the stored group and the touched list in place (no copies).
    private mutating func extend(_ key: Key, with item: Item, touched: inout Touched) {
        guard var g = groups.removeValue(forKey: key) else { return }   // uniquely owned → changed in place
        var t = touched.removeValue(forKey: key) ?? (false, g.incident.severity, [])
        add(item, to: &g)
        t.newEvidence.append(item.eventID)
        groups[key] = g
        touched[key] = t
    }

    private func add(_ i: Item, to g: inout Group) {
        g.totalEvents += 1
        g.eventIDs.append(i.eventID)
        if g.paths.insert(i.path).inserted { g.orderedPaths.append(i.path) }
        if i.kind == .removed {
            let f = FSEventFlags(rawValue: i.flags ?? 0)
            if f.contains(.removed) { g.unlinked += 1 } else if f.contains(.renamed) { g.movedOut += 1 } else { g.removedUnknown += 1 }
        }
        g.incident.kindCounts[i.kind.rawValue, default: 0] += 1
        g.incident.firstEventAt = min(g.incident.firstEventAt ?? i.at, i.at)
        g.incident.lastEventAt = max(g.incident.lastEventAt ?? i.at, i.at)
        g.incident.updatedAt = max(g.incident.updatedAt, i.at)
    }

    // MARK: - Unusual activity vs. baseline

    private mutating func trackActivity(_ i: Item, folder: MonitoredFolder.ID,
                                        touched: inout Touched) {
        let cfg = settings.unusualActivity
        let key = Key(folder: folder, rule: .unusualActivity)
        var window = activity.removeValue(forKey: folder) ?? TimeWindow()
        window.append(i)
        window.trim(before: i.at.addingTimeInterval(-Double(cfg.windowMinutes * 60)))
        activity[folder] = window

        if let last = groups[key]?.incident.lastEventAt,
           i.at.timeIntervalSince(last) <= Double(settings.groupingWindowSeconds) {
            extend(key, with: i, touched: &touched)
            return
        }
        let w = window.all
        guard let b = baselines[folder], b.historyHours >= Double(cfg.minimumHistoryHours) else { return }
        let needed = max(Double(cfg.minimumEvents), cfg.multiplier * b.averagePerWindow)
        guard Double(w.count) >= needed else { return }
        var g = Group(incident: Incident(folderID: folder, rule: .unusualActivity, severity: .low, openedAt: i.at,
                                         title: IncidentRule.unusualActivity.displayName, explanation: "",
                                         thresholdDescription: "\(Int(needed.rounded(.up))) changes within \(cfg.windowMinutes) minutes (\(Self.number(cfg.multiplier))× the usual \(Self.number(b.averagePerWindow)))"),
                      paths: [], orderedPaths: [], eventIDs: [])
        for x in w { add(x, to: &g) }
        groups[key] = g
        activity[folder] = TimeWindow()
        touched[key] = (true, nil, w.map(\.eventID))
    }

    // MARK: - Monitoring gaps → access incidents

    /// Folder unavailable / access lost → a high-severity incident. When the gap ends, the incident notes it.
    public mutating func ingest(gap: MonitoringGap, folderName: (MonitoredFolder.ID) -> String) -> IncidentUpdate? {
        guard settings.folderAccess, gap.reason == .folderUnavailable else { return nil }
        let name = folderName(gap.folderID)
        if var existing = gapIncidents[gap.id] {
            guard let ended = gap.endedAt, !existing.explanation.contains("available again") else { return nil }
            existing.updatedAt = ended
            existing.explanation += " It became available again on \(ended.formatted(date: .abbreviated, time: .shortened)); monitoring resumed."
            gapIncidents[gap.id] = existing
            return .changed(existing)
        }
        let accessLost = gap.detail.localizedCaseInsensitiveContains("access")
        let rule: IncidentRule = accessLost ? .accessLost : .folderUnavailable
        let since = gap.startedAt ?? gap.detectedAt
        let incident = Incident(
            folderID: gap.folderID, rule: rule, severity: .high, openedAt: since, updatedAt: gap.detectedAt,
            title: accessLost ? "FileGuard lost access to “\(name)”" : "“\(name)” disappeared",
            explanation: accessLost
                ? "Since \(since.formatted(date: .abbreviated, time: .shortened)) FileGuard can't read “\(name)”, so changes there are not being recorded. Nothing is assumed deleted."
                : "Since \(since.formatted(date: .abbreviated, time: .shortened)) “\(name)” can't be found at its location — it may have been moved, renamed, deleted, or its disk disconnected. Changes there are not being recorded. Nothing is assumed deleted.",
            firstEventAt: since, lastEventAt: gap.detectedAt,
            recommendations: Self.recommendations(for: rule), thresholdDescription: "monitoring interrupted")
        gapIncidents[gap.id] = incident
        return .opened(incident)
    }

    // MARK: - Wording (evidence only)

    private func describe(_ g: inout Group, folderName: String) {
        let i = g.incident
        let n = g.paths.count
        let span = i.duration.map { Self.duration($0) } ?? "an instant"
        let threshold = settings.threshold(for: i.rule)
        // Severity from magnitude relative to the threshold (and importance).
        switch i.rule {
        case .importantFolderChange:
            g.incident.severity = (i.kindCounts[FileEventKind.removed.rawValue] ?? 0) > 0 ? .high : .medium
        case .unusualActivity:
            let needed = Double(max(settings.unusualActivity.minimumEvents, 1))
            g.incident.severity = Double(g.totalEvents) >= 3 * needed ? .medium : .low
        default:
            if let t = threshold { g.incident.severity = n >= 5 * t.count ? .high : .medium }
        }

        let f = "“\(folderName)”"
        var text: String
        switch i.rule {
        case .bulkRemoval:
            g.incident.title = "\(n) files removed from \(folderName)"
            var how: [String] = []
            if g.movedOut > 0 { how.append("\(g.movedOut) moved out of the folder (often to the Trash)") }
            if g.unlinked > 0 { how.append("\(g.unlinked) unlinked (for example deleted by a command or an app)") }
            if g.removedUnknown > 0 { how.append("\(g.removedUnknown) found missing (how is unknown)") }
            text = "\(n) files left \(f) within \(span). Of these, \(how.joined(separator: ", ")). Removed here means they are no longer in the folder — not that the data is permanently gone."
        case .bulkModification:
            g.incident.title = "\(n) files changed in \(folderName)"
            let replaced = i.kindCounts[FileEventKind.replaced.rawValue] ?? 0
            text = "\(n) files in \(f) were changed within \(span)\(replaced > 0 ? " (\(replaced) saved by replacement)" : ""). Builds, syncing, editors and version control often do this; on its own it is not evidence of anything harmful."
        case .massRename:
            g.incident.title = "\(n) files renamed or moved in \(folderName)"
            text = "\(n) files in \(f) were renamed or moved within \(span). Batch renames and reorganising folders do this. Their old names stay searchable."
        case .importantFolderChange:
            g.incident.title = "Change in an important location of \(folderName)"
            let kinds = i.kindCounts.sorted { $0.value > $1.value }.map { "\($0.value) \(FileEventKind(rawValue: $0.key)?.displayName.lowercased() ?? $0.key)" }
            text = "\(n) item\(n == 1 ? "" : "s") in a location you marked as important changed within \(span): \(kinds.joined(separator: ", "))."
        case .unusualActivity:
            g.incident.title = "Unusually high activity in \(folderName)"
            text = "\(g.totalEvents) changes touching \(n) files happened in \(f) within \(span) — far more than this folder's recent average. This alone doesn't say what caused it."
        default:
            text = i.explanation
        }
        text += " Threshold: \(i.thresholdDescription)."
        g.incident.explanation = text
        g.incident.affectedCount = n
        g.incident.samplePaths = Array(g.orderedPaths.prefix(Incident.sampleLimit))
        g.incident.recommendations = Self.recommendations(for: i.rule)
    }

    public static func recommendations(for rule: IncidentRule) -> [String] {
        switch rule {
        case .bulkRemoval:
            ["If this was you (for example cleaning up), mark it reviewed or dismiss it.",
             "Files moved to the Trash can be put back from the Trash in the Dock.",
             "If you didn't expect this, check Time Machine or your backup for these files before making more changes.",
             "Open Activity for this time to see every affected file."]
        case .bulkModification:
            ["If you just ran a build, a sync, an editor or a version-control command, this is probably expected.",
             "Open a few of the affected files to check they still open normally.",
             "If they don't, keep your backup safe and don't save over it until you know what happened."]
        case .massRename:
            ["Check that the new names are what you intended (batch rename, reorganising).",
             "Use Find a File with an old name to see where any file went."]
        case .importantFolderChange:
            ["Check that this change in an important location was intended.",
             "Investigate an affected file to see its full history."]
        case .unusualActivity:
            ["Compare with what was happening at the time (installing, syncing, building, importing).",
             "Open Activity for this time to see what changed."]
        case .accessLost, .folderUnavailable:
            ["If you moved, renamed or deleted the folder, or disconnected its disk, choose it again in Folders.",
             "Nothing is assumed deleted; monitoring resumes automatically if it comes back."]
        }
    }

    static func duration(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 1 { return "less than a second" }
        if s < 120 { return "\(s) second\(s == 1 ? "" : "s")" }
        return "\(s / 60) minutes"
    }

    static func number(_ x: Double) -> String { x == x.rounded() ? String(Int(x)) : String(format: "%.1f", x) }
}
