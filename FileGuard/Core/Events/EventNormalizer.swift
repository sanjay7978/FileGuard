import Foundation

/// Output of one normalization step.
public struct NormalizationResult: Sendable {
    public var events: [FileEvent] = []
    public var gaps: [MonitoringGap] = []
    /// FSEvents finished replaying stored history (sent after a `sinceWhen` start).
    public var historyDone = false
    /// The monitored folder itself (or a parent) moved, was deleted or unmounted. The caller must re-check it.
    public var rootChanged = false
    /// Absolute paths that exist but could not be read.
    public var inaccessible: [String] = []
}

/// Turns raw FSEvents batches into normalized, confidence-labelled `FileEvent`s for ONE monitored folder.
///
/// Strategy — "state-based reconciliation" (ADR-0001, ADR-0002):
///  1. FSEvents only says which paths were touched (plus coalesced, unordered hint flags).
///  2. For each touched path, compare the OLD state (snapshot) with the NEW state (lstat now).
///  3. Match items by identity (device + inode), never by name. Same identity at a new path ⇒ rename/move.
///  4. Vanished items wait in `pending` for a grace period (the other half of a move may come next batch),
///     then become `removed` — with their fate (deleted? moved out? Trash?) left explicitly open.
///  5. Reprocessing a path is harmless (idempotent), which closes the startup race and makes rescans safe.
///
/// A value type with no I/O except through `probe`: deterministic and unit-testable with a fake filesystem.
public struct EventNormalizer: Sendable {
    public struct PendingRemoval: Codable, Sendable {
        public let entry: FileEntry
        public let descendants: [FileEntry]
        public let since: Date
        public let flags: UInt32
        public let evidence: [UInt64]
        public let fromRescan: Bool
    }

    public let folderID: MonitoredFolder.ID
    public let root: String
    public let probe: any FileSystemProbe
    public let exclusions: ExclusionRules
    public let grace: TimeInterval
    public private(set) var snapshot: SnapshotStore
    private var pending: [FileIdentity: [PendingRemoval]] = [:]

    public init(folderID: MonitoredFolder.ID, root: String, snapshot: SnapshotStore, probe: any FileSystemProbe,
                exclusions: ExclusionRules = .default, grace: TimeInterval = 1.0, pending: [PendingRemoval] = []) {
        self.folderID = folderID
        self.root = root
        self.snapshot = snapshot
        self.probe = probe
        self.exclusions = exclusions
        self.grace = grace
        for p in pending { self.pending[p.entry.identity, default: []].append(p) }
    }

    public var pendingCount: Int { pending.values.reduce(0) { $0 + $1.count } }

    /// Snapshot changes since the last call (for incremental checkpoint persistence).
    public mutating func drainSnapshotChanges() -> (upserts: [FileEntry], deletes: [String]) { snapshot.drainChanges() }
    public mutating func clearSnapshotChanges() { snapshot.clearChanges() }
    public var pendingRemovals: [PendingRemoval] { pending.values.flatMap { $0 } }

    // MARK: - Path helpers

    func rel(_ p: String) -> String { SnapshotScanner.relative(p, to: root) }
    private func inScope(_ p: String) -> Bool { p == root || p.hasPrefix(root + "/") }
    private static func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    private static func depth(_ p: String) -> Int { p.utf8.reduce(0) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 } }
    private func isExcluded(_ p: String) -> Bool { p != root && exclusions.isExcluded(relativePath: rel(p)) }

    /// Nearest ancestor of `p` (excluding `p`) that is in `set`, walking up to the root.
    private func ancestor(of p: String, in set: Set<String>) -> String? {
        guard !set.isEmpty else { return nil }
        var cur = Self.parent(p)
        while cur.count >= root.count {
            if set.contains(cur) { return cur }
            if cur == root { break }
            cur = Self.parent(cur)
        }
        return nil
    }

    /// lstat() is case-insensitive on default APFS: "readme.txt" still "exists" after renaming it to
    /// "README.txt". Confirm the exact name in the parent listing. Swift String equality is
    /// Unicode-canonical, so NFC/NFD spellings compare equal — matching APFS normalization-insensitivity.
    private func statExact(_ p: String, cache: inout [String: Set<String>]) -> ProbeResult {
        let r = probe.stat(p)
        guard case .entry = r, p != root else { return r }
        let dir = Self.parent(p)
        if cache[dir] == nil { cache[dir] = Set((try? probe.contentsOfDirectory(dir)) ?? []) }
        return cache[dir]!.contains((p as NSString).lastPathComponent) ? r : .missing
    }

    // MARK: - Public entry points

    /// Processes one FSEvents batch.
    public mutating func process(_ batch: [RawFSEvent], now: Date) -> NormalizationResult {
        var result = NormalizationResult()
        var flagsByPath: [String: FSEventFlags] = [:]
        var idsByPath: [String: [UInt64]] = [:]
        var fileIDByPath: [String: UInt64] = [:]
        var rescanRoots: Set<String> = []
        var lossGaps: [String: MonitoringGap] = [:]

        for e in batch {
            if e.flags.contains(.historyDone) { result.historyDone = true; continue }
            if e.flags.contains(.rootChanged) { result.rootChanged = true; continue }
            if !e.flags.intersection(FSEventFlags.lossMask).isEmpty || !e.flags.intersection([.mount, .unmount]).isEmpty {
                let whole = !e.flags.intersection([.userDropped, .kernelDropped, .idsWrapped]).isEmpty || !inScope(e.path)
                let target = whole ? root : e.path
                rescanRoots.insert(target)
                let reason: GapReason = e.flags.contains(.idsWrapped) ? .checkpointInvalid : .eventsDropped
                let where_ = e.flags.contains(.kernelDropped) ? "in the kernel" : e.flags.contains(.userDropped) ? "in FileGuard's event delivery" : "by event coalescing"
                let detail = e.flags.intersection([.mount, .unmount]).isEmpty
                    ? "macOS reported lost events \(where_) (\(e.flags)). The folder was rescanned; changes found are shown as inferred."
                    : "A volume was mounted or unmounted inside the folder (\(e.flags)). The location was rescanned."
                lossGaps[target] = MonitoringGap(folderID: folderID, reason: reason, detectedAt: now, detail: detail)
                continue
            }
            guard inScope(e.path), !isExcluded(e.path) else { continue }
            flagsByPath[e.path, default: []].formUnion(e.flags)
            idsByPath[e.path, default: []].append(e.id)
            if let f = e.fileID { fileIDByPath[e.path] = f }
        }

        var r = reconcile(flagsByPath: flagsByPath, idsByPath: idsByPath, fileIDByPath: fileIDByPath,
                          rescanRoots: rescanRoots, now: now)
        for (target, var gap) in lossGaps {
            gap.reconciledChanges = r.events.filter { $0.path == rel(target) || rel(target) == "." || $0.path.hasPrefix(rel(target) + "/") }.count
            r.gaps.insert(gap, at: 0)
        }
        r.historyDone = result.historyDone
        r.rootChanged = result.rootChanged
        return r
    }

    /// Rescans `path` (default: the whole folder) and reconciles it with the snapshot. Used after queue
    /// overflow, after a pause, and to verify history replay. Every resulting event is marked as reconstructed.
    public mutating func rescan(_ path: String? = nil, now: Date) -> NormalizationResult {
        reconcile(flagsByPath: [:], idsByPath: [:], fileIDByPath: [:], rescanRoots: [path ?? root], now: now)
    }

    /// Replaces the snapshot without producing events (used to re-baseline). Returns how many items differed.
    public mutating func rebaseline(now: Date) -> (differences: Int, inaccessible: [String]) {
        let r = rescan(now: now)
        let flushed = finalizePending(now: now, force: true)
        return (r.events.count + flushed.count, r.inaccessible)
    }

    // MARK: - Core reconciliation

    private mutating func reconcile(flagsByPath: [String: FSEventFlags], idsByPath: [String: [UInt64]],
                                    fileIDByPath: [String: UInt64], rescanRoots: Set<String>,
                                    now: Date) -> NormalizationResult {
        var result = NormalizationResult()
        let touched = Set(flagsByPath.keys).union(rescanRoots)
        guard !touched.isEmpty else {
            result.events = finalizePending(now: now)
            return result
        }
        func underRescan(_ p: String) -> Bool { rescanRoots.contains { p == $0 || p.hasPrefix($0 + "/") } }

        // OLD vs NEW state of everything touched.
        var old: [String: FileEntry] = [:]
        var new: [String: FileEntry] = [:]
        var listing: [String: Set<String>] = [:]
        var inaccessible: [String] = []
        let scanner = SnapshotScanner(probe: probe, exclusions: exclusions)
        for t in touched {
            switch statExact(t, cache: &listing) {
            case .missing:
                for e in snapshot.subtree(t) { old[e.path] = e }
            case .inaccessible:
                inaccessible.append(t)   // state unknown: leave the snapshot untouched for this path
            case .entry(let e):
                let identityChanged = snapshot[t]?.identity != e.identity
                if e.kind == .directory && (rescanRoots.contains(t) || identityChanged) {
                    for o in snapshot.subtree(t) { old[o.path] = o }
                    let scanned = scanner.scan(t, root: root)
                    for n in scanned.entries { new[n.path] = n }
                    inaccessible.append(contentsOf: scanned.inaccessible)
                } else {
                    if let o = snapshot[t] { old[t] = o }
                    new[t] = e
                }
            }
        }
        // An unreadable directory's previously known children are not "gone": keep them out of the diff.
        for bad in inaccessible {
            for e in snapshot.subtree(bad) where e.path != bad { old.removeValue(forKey: e.path) }
        }
        result.inaccessible = inaccessible

        var oldByIdentity: [FileIdentity: [String]] = [:]
        for (p, e) in old { oldByIdentity[e.identity, default: []].append(p) }

        var events: [FileEvent] = []
        var consumedOld = Set<String>()
        var handledNew = Set<String>()
        var appearedDirs: [String: Int] = [:]      // dir path → index in `events`, to aggregate contents
        var usedTransients = Set<String>()
        let transientPaths = flagsByPath.keys.filter { old[$0] == nil && new[$0] == nil && !inaccessible.contains($0) }

        func transientSource(for id: FileIdentity) -> String? {
            transientPaths.filter { fileIDByPath[$0] == id.inode && !usedTransients.contains($0) }
                .min { (idsByPath[$0]?.min() ?? 0) < (idsByPath[$1]?.min() ?? 0) }
        }

        func make(_ kind: FileEventKind, _ conf: Confidence, _ p: String, prev: String? = nil, entry: FileEntry?,
                  evidence: [UInt64], notes: [String]) -> FileEvent {
            var n = notes
            var c = conf
            if underRescan(p) {
                n.append("Reconstructed by a rescan after a monitoring gap; the exact operation and time are not known.")
                if c == .observed { c = .inferredHigh }
            }
            return FileEvent(folderID: folderID, kind: kind, confidence: c, path: rel(p), previousPath: prev.map(rel),
                             itemKind: entry?.kind, identity: entry?.identity, observedAt: now,
                             sourceEventIDs: Array(Set(evidence)).sorted(), notes: n, origin: .live,
                             rawFlags: flagsByPath[p].map(\.rawValue), size: entry?.size, modifiedAt: entry?.modifiedAt)
        }

        // Pass 1 — every item that exists now (parents before children).
        let newPaths = new.keys.sorted { Self.depth($0) != Self.depth($1) ? Self.depth($0) < Self.depth($1) : $0 < $1 }
        for p in newPaths {
            if handledNew.contains(p) { continue }
            let n = new[p]!
            let f = flagsByPath[p] ?? []
            let ids = idsByPath[p] ?? []

            // (a) Same identity at the same path: content or metadata change.
            if let o = old[p], o.identity == n.identity {
                consumedOld.insert(p)
                if n.kind == .file && o.isDataless != n.isDataless && o.size == n.size && o.modifiedNs == n.modifiedNs {
                    // Cloud placeholder state flipped on an otherwise unchanged file (ADR-0015). Read from lstat
                    // flags only — the file is never opened, so nothing is downloaded.
                    events.append(n.isDataless
                        ? make(.contentEvicted, .observed, p, entry: n, evidence: ids,
                               notes: ["The file is still here, but its contents are no longer stored on this Mac (cloud placeholder). This is not a deletion."])
                        : make(.contentDownloaded, .observed, p, entry: n, evidence: ids,
                               notes: ["The contents of this cloud file are now stored on this Mac."]))
                } else if n.kind != .directory && (o.size != n.size || o.modifiedNs != n.modifiedNs) {
                    events.append(make(.modified, f.contains(.modified) ? .observed : .inferredHigh, p, entry: n,
                                       evidence: ids, notes: ["Size \(o.size) → \(n.size) bytes."]))
                } else if o.mode != n.mode || (n.kind != .directory && o.changedNs != n.changedNs) {
                    events.append(make(.metadataChanged, f.intersection(.metadataMask).isEmpty ? .inferredHigh : .observed,
                                       p, entry: n, evidence: ids, notes: ["Attributes, permissions or extended attributes changed."]))
                }
                continue
            }

            // Contents of a folder that just appeared, found by scanning it before their own events
            // arrived (or because none will come, e.g. a folder moved in). Each still gets its own event
            // so it has a history record; their later duplicate events are then no-ops (idempotence).
            if f.isEmpty, old[p] == nil, let anc = ancestor(of: p, in: Set(appearedDirs.keys)) {
                let parentEvent = events[appearedDirs[anc]!]
                let movedIn = parentEvent.kind == .movedIntoScope
                events.append(make(movedIn ? .movedIntoScope : .created, movedIn ? .inferredLow : .inferredHigh, p, entry: n,
                                   evidence: [],
                                   notes: [movedIn ? "Arrived inside the folder \(rel(anc)), which was moved in."
                                                   : "Found inside the new folder \(rel(anc)) before its own event arrived."]))
                if n.kind == .directory { appearedDirs[p] = events.count - 1 }
                continue
            }

            let previousAtP = old[p]   // a *different* item used to live here
            var linkedElsewhere = (oldByIdentity[n.identity] ?? []).filter { $0 != p && new[$0]?.identity == n.identity }
            let candidates = (oldByIdentity[n.identity] ?? [])
                .filter { $0 != p && !consumedOld.contains($0) && new[$0]?.identity != n.identity }

            // (b) Identity existed elsewhere and left that path ⇒ rename / move / atomic replace.
            var source: String?
            var sourceOld = old
            if let q = candidates.sorted().first {
                source = q
            } else if var list = pending[n.identity], !list.isEmpty {
                let pd = list.removeFirst()
                pending[n.identity] = list.isEmpty ? nil : list
                source = pd.entry.path
                sourceOld[pd.entry.path] = pd.entry
                for d in pd.descendants { sourceOld[d.path] = d }
            }
            if let q = source {
                consumedOld.insert(q)
                var notes = ["Same file identity (device:inode \(n.identity)) as before."]
                if f.contains(.renamed) && (flagsByPath[q] ?? []).contains(.renamed) {
                    notes.append("macOS reported a rename on both the old and the new path.")
                } else if old[q] == nil {
                    notes.append("Matched an item that disappeared in an earlier batch.")
                }
                if candidates.count > 1 { notes.append("Several previous paths share this identity (hard links): the source is ambiguous.") }
                if n.kind == .directory {
                    var count = 0
                    for (np, ne) in new where np.hasPrefix(p + "/") {
                        let op = q + "/" + np.dropFirst(p.count + 1)
                        if sourceOld[op]?.identity == ne.identity { handledNew.insert(np); consumedOld.insert(op); count += 1 }
                    }
                    if count > 0 { notes.append("\(count) item(s) inside moved with the folder (implied; macOS sends no per-item events).") }
                }
                let conf: Confidence = candidates.count > 1 ? .inferredLow : .inferredHigh
                let evidence = ids + (idsByPath[q] ?? [])
                if let prev = previousAtP {
                    consumedOld.insert(p)
                    notes.append("It replaced the item previously at this path (identity \(prev.identity)) — typical of an app's safe/atomic save.")
                    events.append(make(.replaced, conf, p, prev: q, entry: n, evidence: evidence, notes: notes))
                } else {
                    let kind: FileEventKind = Self.parent(q) == Self.parent(p) ? .renamed : .moved
                    events.append(make(kind, conf, p, prev: q, entry: n, evidence: evidence, notes: notes))
                }
                continue
            }

            // (c) Another path still has this identity ⇒ new hard link.
            if linkedElsewhere.isEmpty && n.linkCount > 1 && n.kind == .file && previousAtP == nil {
                linkedElsewhere = snapshot.paths(withIdentity: n.identity)
                    .filter { $0 != p && new[$0] == nil }
                    .filter { if case .entry(let x) = probe.stat($0) { return x.identity == n.identity }; return false }
                    .sorted()
            }
            if let other = linkedElsewhere.first {
                events.append(make(.hardLinkCreated, f.contains(.isHardlink) ? .observed : .inferredHigh, p, prev: other,
                                   entry: n, evidence: ids, notes: ["\(n.linkCount) names now refer to the same file; previousPath is an existing name."]))
                continue
            }

            // (d) Same path, new identity, no known source ⇒ replaced (atomic save, or delete + recreate).
            if let prev = previousAtP {
                consumedOld.insert(p)
                let tmp = transientSource(for: n.identity)
                if let tmp { usedTransients.insert(tmp) }
                events.append(make(.replaced, .inferredHigh, p, prev: tmp, entry: n,
                                   evidence: ids + (tmp.flatMap { idsByPath[$0] } ?? []),
                                   notes: ["File identity changed \(prev.identity) → \(n.identity).",
                                           tmp != nil ? "The new version first appeared as \(rel(tmp!)) and was renamed over this path (atomic save)."
                                                      : "Replaced by a new item (atomic save, or deleted and recreated)."]))
                continue
            }

            // (e) Brand-new identity at a new path.
            var notes: [String] = []
            let kind: FileEventKind
            let conf: Confidence
            var prev: String?
            if let tmp = transientSource(for: n.identity) {
                usedTransients.insert(tmp)
                kind = .created; conf = .inferredHigh; prev = tmp
                notes.append("Created as \(rel(tmp)) and renamed before FileGuard could inspect it (matched by inode).")
            } else if f.contains(.created) {
                kind = .created; conf = .observed
            } else if f.contains(.renamed) {
                kind = .movedIntoScope; conf = .inferredLow
                notes.append("Appeared via a rename from outside the monitored folder (or from a location FileGuard did not observe). The source is unknown.")
            } else {
                kind = .created; conf = .inferredLow
                notes.append("Appeared without a create event; the actual operation is unknown.")
            }
            if f.contains(.cloned) { notes.append("macOS marked it as an APFS clone (a copy-on-write copy of another file). The original is not identified.") }
            if n.linkCount > 1 && n.kind == .file { notes.append("Has \(n.linkCount) hard links; the other names are unknown.") }
            if n.isDataless { notes.append("Cloud placeholder (contents not downloaded).") }
            events.append(make(kind, conf, p, prev: prev, entry: n, evidence: ids + (prev.flatMap { idsByPath[$0] } ?? []), notes: notes))
            if n.kind == .directory { appearedDirs[p] = events.count - 1 }
        }

        // Pass 2 — old items no longer present anywhere we looked ⇒ pending removal.
        let gone = old.keys.filter { !consumedOld.contains($0) && new[$0] == nil }
            .sorted { Self.depth($0) != Self.depth($1) ? Self.depth($0) < Self.depth($1) : $0 < $1 }
        var tops = Set<String>()
        var descendants: [String: [FileEntry]] = [:]
        for q in gone {
            if let top = ancestor(of: q, in: tops) { descendants[top, default: []].append(old[q]!) } else { tops.insert(q) }
        }
        for q in tops {
            let pd = PendingRemoval(entry: old[q]!, descendants: descendants[q] ?? [], since: now,
                                    flags: (flagsByPath[q] ?? []).rawValue, evidence: idsByPath[q] ?? [],
                                    fromRescan: underRescan(q))
            pending[pd.entry.identity, default: []].append(pd)
        }

        // Transient paths: existed only between two looks.
        let goneSet = Set(gone)
        for t in transientPaths where !usedTransients.contains(t) {
            if let ino = fileIDByPath[t], let i = events.firstIndex(where: { $0.identity?.inode == ino }) {
                events[i].appendNote("Passed through the intermediate name \(rel(t)).")
                continue
            }
            if ancestor(of: t, in: goneSet) != nil || ancestor(of: t, in: tops) != nil { continue }
            events.append(make(.transient, .observed, t, entry: nil, evidence: idsByPath[t] ?? [],
                               notes: ["Existed only briefly (macOS flags: \(flagsByPath[t] ?? []))."]))
        }

        // Apply NEW state.
        for p in old.keys { snapshot.remove(p) }
        for (_, e) in new { snapshot.insert(e) }

        // Order by evidence; events without their own evidence (folder contents) keep their position after the parent.
        var lastKey: UInt64 = 0
        let keyed = events.enumerated().map { (i, e) -> (UInt64, Int, FileEvent) in
            if let k = e.sourceEventIDs.first { lastKey = k }
            return (lastKey, i, e)
        }
        result.events = keyed.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map(\.2)
        result.events += finalizePending(now: now)
        if !inaccessible.isEmpty {
            result.gaps.append(MonitoringGap(folderID: folderID, reason: .inaccessibleItems, detectedAt: now,
                                             detail: "\(inaccessible.count) item(s) could not be read; their changes cannot be observed."))
        }
        return result
    }

    // MARK: - Pending removals

    /// Reports removals whose grace period expired (or all of them if `force`).
    public mutating func finalizePending(now: Date, force: Bool = false) -> [FileEvent] {
        var out: [FileEvent] = []
        for (id, list) in pending {
            var keep: [PendingRemoval] = []
            for pd in list {
                guard force || now.timeIntervalSince(pd.since) >= grace else { keep.append(pd); continue }
                if case .entry(let e) = probe.stat(pd.entry.path), e.identity == pd.entry.identity {
                    snapshot.insert(e)   // it came back
                    continue
                }
                let flags = FSEventFlags(rawValue: pd.flags)
                var notes: [String]
                if flags.contains(.removed) {
                    notes = ["macOS reported it was unlinked (deleted from this folder, e.g. by rm or an app). This is not proof the data is unrecoverable: a backup, a copy or another hard link may exist."]
                } else if flags.contains(.renamed) {
                    notes = ["It was renamed to a location outside the monitored folder — commonly the Trash or another folder. FileGuard cannot see where it went."]
                } else {
                    notes = ["It disappeared; the operation could not be determined."]
                }
                if !pd.descendants.isEmpty { notes.append("\(pd.descendants.count) item(s) inside it are also gone.") }
                if pd.fromRescan { notes.append("Detected by a rescan after a monitoring gap; the time of removal is not known.") }
                out.append(FileEvent(folderID: folderID, kind: .removed, confidence: .observed, path: rel(pd.entry.path),
                                     itemKind: pd.entry.kind, identity: pd.entry.identity, observedAt: now,
                                     sourceEventIDs: pd.evidence, notes: notes, origin: .live,
                                     rawFlags: pd.flags == 0 ? nil : pd.flags, size: pd.entry.size,
                                     modifiedAt: pd.entry.modifiedAt))
            }
            pending[id] = keep.isEmpty ? nil : keep
        }
        return out.sorted { $0.path < $1.path }
    }
}

extension FileEvent {
    /// Returns a copy with an extra note (FileEvent is immutable by design).
    func appending(note: String) -> FileEvent {
        FileEvent(id: id, folderID: folderID, kind: kind, confidence: confidence, path: path, previousPath: previousPath,
                  itemKind: itemKind, identity: identity, observedAt: observedAt, sourceEventIDs: sourceEventIDs,
                  notes: notes + [note], origin: origin, rawFlags: rawFlags, size: size, modifiedAt: modifiedAt)
    }

    mutating func appendNote(_ note: String) { self = appending(note: note) }
}
