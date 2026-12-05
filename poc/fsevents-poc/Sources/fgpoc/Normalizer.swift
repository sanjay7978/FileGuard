import Foundation

/// Turns raw FSEvents batches into normalized, confidence-labelled events.
///
/// Strategy ("state-based reconciliation"):
///  1. FSEvents only says *which paths were touched* (plus hint flags). Flags are coalesced and
///     unordered within a batch, so we never trust them alone.
///  2. For every touched path we compare the OLD state (our snapshot) with the NEW state (lstat now).
///  3. Items are matched by identity (device + inode), not by name. Same inode at a new path => rename/move.
///  4. A path that vanished is held as "pending" for a short grace period, because the other half of a
///     move may arrive in the next batch. Only then is it reported as removed — with its fate left open.
///
/// Confined to one serial queue; not thread-safe.
final class Normalizer {
    struct Pending {
        let entry: FileEntry
        let descendants: [FileEntry]
        let since: Date
        let flags: UInt32
        let evidence: [UInt64]
        let fromRescan: Bool
    }

    let root: String
    private(set) var snapshot: Snapshot
    private(set) var pending: [Pending] = []
    private let grace: TimeInterval
    private let emit: (NormalizedEvent) -> Void

    init(root: String, snapshot: Snapshot, grace: TimeInterval, emit: @escaping (NormalizedEvent) -> Void) {
        self.root = root
        self.snapshot = snapshot
        self.grace = grace
        self.emit = emit
    }

    var pendingCount: Int { pending.count }

    // MARK: Path helpers

    func rel(_ p: String) -> String {
        if p == root { return "." }
        return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
    }
    private func inScope(_ p: String) -> Bool { p == root || p.hasPrefix(root + "/") }
    private func parent(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
    private func depth(_ p: String) -> Int { p.reduce(0) { $1 == "/" ? $0 + 1 : $0 } }

    /// lstat() is case-insensitive on default APFS, so "readme.txt" still "exists" after renaming it to
    /// "README.txt". Confirm the exact name exists in the parent listing. (Swift String equality is
    /// Unicode-canonical, so NFC/NFD spellings of the same name compare equal — matching APFS.)
    private func statExact(_ p: String, cache: inout [String: Set<String>]) -> StatResult {
        let r = lstatEntry(p)
        guard case .entry = r, p != root else { return r }
        let dir = parent(p)
        if cache[dir] == nil {
            cache[dir] = Set((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
        }
        return cache[dir]!.contains((p as NSString).lastPathComponent) ? r : .missing
    }

    // MARK: Batch processing

    func process(_ batch: [RawEvent], now: Date = Date()) {
        var flagsByPath: [String: UInt32] = [:]
        var idsByPath: [String: [UInt64]] = [:]
        var fileIDByPath: [String: UInt64] = [:]
        var rescanRoots: Set<String> = []

        for e in batch {
            if e.flags & Flag.historyDone != 0 {
                emit(NormalizedEvent(kind: .historyDone, confidence: .observed, path: ".", previousPath: nil,
                                     itemKind: nil, key: nil, evidenceIDs: [e.id],
                                     notes: ["FSEvents finished replaying stored history since the checkpoint"]))
                continue
            }
            if e.flags & (Flag.mount | Flag.unmount) != 0 {
                emit(NormalizedEvent(kind: .volumeEvent, confidence: .observed, path: rel(e.path), previousPath: nil,
                                     itemKind: nil, key: nil, evidenceIDs: [e.id], notes: [Flag.describe(e.flags)]))
                continue
            }
            if e.flags & Flag.gapMask != 0 {
                let wholeRoot = e.flags & (Flag.userDropped | Flag.kernelDropped | Flag.idsWrapped | Flag.rootChanged) != 0
                    || !inScope(e.path)
                let target = wholeRoot ? root : e.path
                rescanRoots.insert(target)
                emit(NormalizedEvent(kind: .monitoringGap, confidence: .observed, path: rel(target), previousPath: nil,
                                     itemKind: nil, key: nil, evidenceIDs: [e.id],
                                     notes: ["flags: \(Flag.describe(e.flags))",
                                             "individual changes were not delivered; rescanning \(rel(target)) and reconciling — results below are inferred"]))
                continue
            }
            guard inScope(e.path) else { continue }
            flagsByPath[e.path, default: 0] |= e.flags
            idsByPath[e.path, default: []].append(e.id)
            if let f = e.fileID { fileIDByPath[e.path] = f }
        }

        let touched = Set(flagsByPath.keys).union(rescanRoots)
        guard !touched.isEmpty else { finalizePending(now: now); return }
        func underRescan(_ p: String) -> Bool { rescanRoots.contains { p == $0 || p.hasPrefix($0 + "/") } }

        // OLD vs NEW state of everything touched.
        var old: [String: FileEntry] = [:]
        var new: [String: FileEntry] = [:]
        var listing: [String: Set<String>] = [:]
        var inaccessible: [String] = []
        for t in touched {
            switch statExact(t, cache: &listing) {
            case .missing:
                for e in snapshot.subtree(t) { old[e.path] = e }
            case .inaccessible(let err):
                inaccessible.append(t)
                emit(NormalizedEvent(kind: .monitoringGap, confidence: .observed, path: rel(t), previousPath: nil,
                                     itemKind: nil, key: nil, evidenceIDs: idsByPath[t] ?? [],
                                     notes: ["cannot inspect item (errno \(err)): state unknown"]))
            case .entry(let e):
                let identityChanged = snapshot.entries[t]?.key != e.key
                if e.kind == .dir && (rescanRoots.contains(t) || identityChanged) {
                    for o in snapshot.subtree(t) { old[o.path] = o }
                    for n in Snapshot.collect(t, inaccessible: &inaccessible) { new[n.path] = n }
                } else {
                    if let o = snapshot.entries[t] { old[t] = o }
                    new[t] = e
                }
            }
        }

        var oldByKey: [FileKey: [String]] = [:]
        for (p, e) in old { oldByKey[e.key, default: []].append(p) }

        var results: [NormalizedEvent] = []
        var consumedOld = Set<String>()
        var handledNew = Set<String>()
        var appearedDirs: [String: Int] = [:]      // dir path -> index in results, to aggregate children
        var usedTransients = Set<String>()

        let transientPaths = flagsByPath.keys.filter { old[$0] == nil && new[$0] == nil && !inaccessible.contains($0) }
        func transientSource(for key: FileKey) -> String? {
            transientPaths.filter { fileIDByPath[$0] == key.ino && !usedTransients.contains($0) }
                .min { (idsByPath[$0]?.min() ?? 0) < (idsByPath[$1]?.min() ?? 0) }
        }

        func make(_ kind: EventKind, _ conf: Confidence, _ p: String, prev: String? = nil,
                  entry: FileEntry?, evidence: [UInt64], notes: [String]) -> NormalizedEvent {
            var n = notes
            if underRescan(p) && kind != .monitoringGap { n.append("reconstructed by rescan after a monitoring gap") }
            return NormalizedEvent(kind: kind, confidence: conf, path: rel(p), previousPath: prev.map(rel),
                                   itemKind: entry?.kind, key: entry?.key, evidenceIDs: evidence.sorted(), notes: n)
        }

        // Pass 1: every item that exists now.
        for p in new.keys.sorted(by: { depth($0) != depth($1) ? depth($0) < depth($1) : $0 < $1 }) {
            if handledNew.contains(p) { continue }
            let n = new[p]!
            let f = flagsByPath[p] ?? 0
            let ids = idsByPath[p] ?? []

            // (a) Same identity at same path: content or metadata change.
            if let o = old[p], o.key == n.key {
                consumedOld.insert(p)
                if n.kind != .dir && (o.size != n.size || o.mtimeNs != n.mtimeNs) {
                    results.append(make(.modified, f & Flag.modified != 0 ? .observed : .inferredHigh, p, entry: n,
                                        evidence: ids, notes: ["size \(o.size) → \(n.size) bytes"]))
                } else if o.mode != n.mode || (n.kind != .dir && o.ctimeNs != n.ctimeNs) {
                    results.append(make(.metadataChanged, f & Flag.metaMask != 0 ? .observed : .inferredHigh, p,
                                        entry: n, evidence: ids, notes: ["flags: \(Flag.describe(f))"]))
                }
                continue
            }

            // Skip children of a directory that just appeared (moved in / created with contents).
            if f == 0, let anc = appearedDirs.keys.first(where: { p.hasPrefix($0 + "/") }) {
                let idx = appearedDirs[anc]!
                results[idx].notes.append("contains \(rel(p))")
                handledNew.insert(p)
                continue
            }

            let previousAtP = old[p]   // a *different* item used to live here
            var linkedElsewhere = (oldByKey[n.key] ?? []).filter { $0 != p && new[$0]?.key == n.key }
            if linkedElsewhere.isEmpty && n.nlink > 1 && n.kind == .file && old[p] == nil {
                // The other link was not touched in this batch: look it up in the full snapshot.
                // (O(n) here; the app will have an index on (dev, inode).)
                linkedElsewhere = snapshot.entries.values
                    .filter { $0.key == n.key && $0.path != p && new[$0.path] == nil }
                    .filter { if case .entry(let x) = lstatEntry($0.path) { return x.key == n.key }; return false }
                    .map(\.path).sorted()
            }
            let candidates = (oldByKey[n.key] ?? []).filter { $0 != p && !consumedOld.contains($0) && new[$0]?.key != n.key }

            // (b) Identity existed elsewhere and left that path => rename / move / atomic replace.
            var source: String?
            var sourceOld: [String: FileEntry] = old
            if let q = candidates.sorted().first {
                source = q
            } else if let i = pending.firstIndex(where: { $0.entry.key == n.key }) {
                let pd = pending.remove(at: i)
                source = pd.entry.path
                sourceOld[pd.entry.path] = pd.entry
                for d in pd.descendants { sourceOld[d.path] = d }
            }
            if let q = source {
                consumedOld.insert(q)
                var notes = ["same device+inode \(n.key)"]
                if f & Flag.renamed != 0 && (flagsByPath[q] ?? 0) & Flag.renamed != 0 {
                    notes.append("ItemRenamed flag on both old and new path")
                } else if old[q] == nil {
                    notes.append("matched a removal from an earlier batch")
                }
                if candidates.count > 1 { notes.append("several old paths share this inode (hard links): source ambiguous") }
                if n.kind == .dir {
                    var count = 0
                    for (np, ne) in new where np.hasPrefix(p + "/") {
                        let op = q + "/" + np.dropFirst(p.count + 1)
                        if sourceOld[op]?.key == ne.key { handledNew.insert(np); consumedOld.insert(op); count += 1 }
                    }
                    if count > 0 { notes.append("\(count) descendant item(s) moved with the directory (implied; no per-item events)") }
                }
                let conf: Confidence = candidates.count > 1 ? .inferredLow : .inferredHigh
                if let prev = previousAtP {
                    consumedOld.insert(p)
                    notes.append("overwrote the previous item at this path (identity \(prev.key)) — typical atomic save")
                    results.append(make(.replaced, conf, p, prev: q, entry: n, evidence: ids + (idsByPath[q] ?? []), notes: notes))
                } else {
                    let kind: EventKind = parent(q) == parent(p) ? .renamed : .moved
                    results.append(make(kind, conf, p, prev: q, entry: n, evidence: ids + (idsByPath[q] ?? []), notes: notes))
                }
                continue
            }

            // (c) Another path still has this inode => new hard link.
            if let other = linkedElsewhere.first {
                results.append(make(.hardLinkCreated, f & Flag.isHardlink != 0 ? .observed : .inferredHigh, p, prev: other,
                                    entry: n, evidence: ids, notes: ["\(n.nlink) links to inode \(n.key); previousPath = existing link"]))
                continue
            }

            // (d) Same path, new identity, no known source => replaced (atomic save, or delete + recreate).
            if let prev = previousAtP {
                consumedOld.insert(p)
                let tmp = transientSource(for: n.key)
                if let tmp { usedTransients.insert(tmp) }
                results.append(make(.replaced, .inferredHigh, p, prev: tmp, entry: n,
                                    evidence: ids + (tmp.flatMap { idsByPath[$0] } ?? []),
                                    notes: ["identity changed \(prev.key) → \(n.key)",
                                            tmp != nil ? "new item first appeared at \(rel(tmp!)) and was renamed over this path (atomic save)"
                                                       : "replaced by a new item (atomic save or delete + recreate)"]))
                continue
            }

            // (e) Brand-new identity at a new path.
            var notes: [String] = []
            let kind: EventKind
            let conf: Confidence
            var prev: String?
            if let tmp = transientSource(for: n.key) {
                usedTransients.insert(tmp)
                kind = .created; conf = .inferredHigh; prev = tmp
                notes.append("created as \(rel(tmp)) then renamed before inspection (fileID match)")
            } else if f & Flag.created != 0 {
                kind = .created; conf = .observed
            } else if f & Flag.renamed != 0 {
                kind = .movedIntoScope; conf = .inferredLow
                notes.append("appeared via rename with an unknown inode: source is outside the monitored folder or unobserved")
            } else {
                kind = .created; conf = .inferredLow
                notes.append("appeared without a create flag; actual operation unknown")
            }
            if f & Flag.cloned != 0 { notes.append("ItemCloned flag: APFS copy-on-write clone of another file") }
            if n.nlink > 1 && n.kind == .file { notes.append("has \(n.nlink) hard links; other paths unknown") }
            results.append(make(kind, conf, p, prev: prev, entry: n, evidence: ids + (prev.flatMap { idsByPath[$0] } ?? []), notes: notes))
            if n.kind == .dir { appearedDirs[p] = results.count - 1 }
        }

        // Pass 2: old items that are no longer anywhere we looked => pending removal.
        let gone = old.keys.filter { !consumedOld.contains($0) && new[$0] == nil }
            .sorted { depth($0) != depth($1) ? depth($0) < depth($1) : $0 < $1 }
        var tops: [String] = []
        var descendants: [String: [FileEntry]] = [:]
        for q in gone {
            if let top = tops.first(where: { q.hasPrefix($0 + "/") }) {
                descendants[top, default: []].append(old[q]!)
            } else {
                tops.append(q)
            }
        }
        for q in tops {
            pending.append(Pending(entry: old[q]!, descendants: descendants[q] ?? [], since: now,
                                   flags: flagsByPath[q] ?? 0, evidence: idsByPath[q] ?? [], fromRescan: underRescan(q)))
        }

        // Transient paths: existed only between two of our looks.
        for t in transientPaths where !usedTransients.contains(t) {
            if let ino = fileIDByPath[t], let i = results.firstIndex(where: { $0.key?.ino == ino }) {
                results[i].notes.append("passed through intermediate path \(rel(t))")
                continue
            }
            if gone.contains(where: { t.hasPrefix($0 + "/") }) { continue }   // child of a removed dir
            results.append(make(.transient, .observed, t, entry: nil, evidence: idsByPath[t] ?? [],
                                notes: ["existed only briefly; flags: \(Flag.describe(flagsByPath[t] ?? 0))"]))
        }

        for r in results.sorted(by: { ($0.evidenceIDs.first ?? .max) < ($1.evidenceIDs.first ?? .max) }) { emit(r) }

        // Apply NEW state to the snapshot.
        for p in old.keys { snapshot.entries.removeValue(forKey: p) }
        for (p, e) in new { snapshot.entries[p] = e }
        finalizePending(now: now)
    }

    /// Reports removals whose grace period expired (or all, if `force`).
    func finalizePending(now: Date = Date(), force: Bool = false) {
        var keep: [Pending] = []
        for pd in pending {
            guard force || now.timeIntervalSince(pd.since) >= grace else { keep.append(pd); continue }
            if case .entry(let e) = lstatEntry(pd.entry.path), e.key == pd.entry.key { continue } // it came back
            var notes: [String]
            if pd.flags & Flag.removed != 0 {
                notes = ["ItemRemoved flag: directory entry was unlinked (e.g. rm or an app deleting it). Not proof the data is unrecoverable — backups, other hard links or copies may exist"]
            } else if pd.flags & Flag.renamed != 0 {
                notes = ["ItemRenamed flag with no destination inside the monitored folder: likely moved to Trash or another folder. Destination not observable"]
            } else {
                notes = ["disappeared; the operation could not be determined"]
            }
            if !pd.descendants.isEmpty { notes.append("\(pd.descendants.count) descendant item(s) also gone") }
            if pd.fromRescan { notes.append("detected by rescan after a monitoring gap") }
            emit(NormalizedEvent(kind: .removed, confidence: .observed, path: rel(pd.entry.path), previousPath: nil,
                                 itemKind: pd.entry.kind, key: pd.entry.key, evidenceIDs: pd.evidence, notes: notes))
        }
        pending = keep
    }
}
