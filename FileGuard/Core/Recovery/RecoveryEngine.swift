import Darwin
import Foundation

/// Safe recovery assistance (ADR-0014). Every restore is approved by the user, writes only to a destination
/// the user chose, never overwrites (atomic exclusive rename), and is verified by SHA-256 against its source.
public struct RecoveryEngine: Sendable {
    public let database: FileGuardDatabase
    public let versions: VersionStore?
    public let investigator: InvestigationEngine
    public let probe: any FileSystemProbe

    public init(database: FileGuardDatabase, versions: VersionStore?, investigator: InvestigationEngine,
                probe: any FileSystemProbe = LocalFileSystemProbe()) {
        self.database = database
        self.versions = versions
        self.investigator = investigator
        self.probe = probe
    }

    // MARK: - Availability

    public func assess(recordID: Int64) async -> RecoveryAssessment? {
        guard let inv = try? await investigator.investigate(recordID: recordID) else { return nil }
        let r = inv.record
        let stored = await versions?.versions(ofRecord: recordID) ?? []
        var options: [RecoveryOption] = []
        var availabilities: [RecoveryAvailability] = []

        // 1. It (or its continuation) exists at a location verified just now.
        if let p = inv.verdict.revealablePath, let root = investigator.folderRoot(r.folderID) {
            options.append(RecoveryOption(id: "existing", kind: .revealExisting(absolutePath: root + "/" + p),
                                          title: "Open it in Finder", detail: "It's at “\(p)” — checked on disk just now.", confidence: .observed))
            availabilities.append(.existingElsewhere)
        }
        for rel in inv.related where rel.relation == .continuedInAnotherFolder && rel.record.status == .present {
            if let root = investigator.folderRoot(rel.record.folderID), case .entry(let e) = probe.stat(root + "/" + rel.record.currentPath),
               e.identity == rel.record.identity {
                options.append(RecoveryOption(id: "existing-\(rel.record.id)", kind: .revealExisting(absolutePath: root + "/" + rel.record.currentPath),
                                              title: "Open it in Finder", detail: "It moved to \(investigator.folderName(rel.record.folderID)) › \(rel.record.currentPath) (verified just now).",
                                              confidence: .inferredHigh))
                if !availabilities.contains(.existingElsewhere) { availabilities.append(.existingElsewhere) }
            }
        }
        // 2. FileGuard-managed versions.
        for v in stored.prefix(30) {
            options.append(RecoveryOption(id: "v\(v.id)", kind: .version(v), title: "Saved copy from \(v.capturedAt.formatted(date: .abbreviated, time: .shortened))",
                                          detail: "\(ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)) · captured after a change to “\(v.path)” · checksum \(v.sha256.prefix(12))…",
                                          confidence: .observed))
        }
        if !stored.isEmpty { availabilities.append(.fileguardVersion) }
        // 3. Trash (guided only — FileGuard has no access to the Trash).
        if case .leftMonitoredFolder(_, let at) = inv.verdict {
            options.append(RecoveryOption(id: "trash", kind: .checkTrash, title: "Look in the Trash",
                                          detail: "On \(at.formatted(date: .abbreviated, time: .shortened)) it was moved out of the folder — that's how Finder's Move to Trash looks, but it may also have gone to another folder. FileGuard can't look inside the Trash. If it's there, select it and choose File › Put Back.",
                                          confidence: .inferredLow))
            availabilities.append(.possiblyInTrash)
        }
        // 4. Backups: guided Time Machine (no unsupported interfaces) + "search a backup folder" (UI action).
        let needsRecovery = inv.verdict.revealablePath == nil
        if needsRecovery {
            options.append(RecoveryOption(id: "timemachine", kind: .timeMachineGuide, title: "Look in Time Machine or another backup",
                                          detail: "Open the folder it was in, then enter Time Machine (or open your backup drive) and browse back to before \(r.removedAt?.formatted(date: .abbreviated, time: .shortened) ?? "the change"). You can also let FileGuard search a backup folder you choose.",
                                          confidence: .unknown))
        }

        let primary: RecoveryAvailability
        var explanation: String
        if let first = availabilities.first {
            primary = first
            switch first {
            case .existingElsewhere: explanation = "Nothing needs recovering: the file exists and FileGuard checked it just now."
            case .fileguardVersion: explanation = "FileGuard saved \(stored.count) cop\(stored.count == 1 ? "y" : "ies") of this file. Each one is the content it had after a change FileGuard observed — not necessarily the content right before it was removed or overwritten."
            case .possiblyInTrash: explanation = "It may be in the Trash. FileGuard can't confirm this, because it has no access to the Trash."
            default: explanation = ""
            }
        } else {
            switch inv.verdict {
            case .unlinked:
                primary = .noKnownCopy
                explanation = "FileGuard has no saved copy, and the file was unlinked rather than moved to the Trash. Only a backup (Time Machine or another copy) can bring it back — FileGuard can't recover data it never copied."
            case .mergedIntoAnother:
                primary = .noKnownCopy
                explanation = "This was a temporary file an app used while saving; its content became another file, so there's nothing separate to recover."
            default:
                primary = .unknown
                explanation = "FileGuard doesn't know whether a copy exists. Check your backups, or choose a backup folder for FileGuard to search."
            }
        }
        return RecoveryAssessment(record: r, primary: primary, availabilities: availabilities.isEmpty ? [primary] : availabilities,
                                  options: options, explanation: explanation, versions: stored)
    }

    // MARK: - Searching a user-selected backup

    /// Looks for the file in a backup folder the user chose (metadata only, no symlink traversal, bounded).
    /// Ranking: same path as the file had > same name and size > same name. Nothing is opened or copied.
    public func searchBackup(for record: FileRecord, in backupRoot: URL, maxScanned: Int = 200_000, limit: Int = 50) async -> [RecoveryOption] {
        let paths = ((try? await database.paths(ofRecord: record.id)) ?? []) + [record.currentPath]
        let names = Set(paths.map { ($0 as NSString).lastPathComponent.searchNormalized })
        let root = canonicalPath(backupRoot)
        var found: [(Int, RecoveryOption)] = []
        var stack = [root]
        var scanned = 0
        while let dir = stack.popLast(), scanned < maxScanned {
            guard let children = try? probe.contentsOfDirectory(dir) else { continue }
            for name in children {
                scanned += 1
                let p = dir + "/" + name
                guard case .entry(let e) = probe.stat(p) else { continue }
                if e.kind == .directory { stack.append(p); continue }
                guard e.kind == .file, names.contains(name.searchNormalized) else { continue }
                let rel = SnapshotScanner.relative(p, to: root)
                let samePath = paths.contains { rel == $0 || rel.hasSuffix("/" + $0) }
                let sameSize = record.size != nil && record.size == e.size
                let rank = samePath ? 0 : sameSize ? 1 : 2
                let match = samePath ? "same location as the file had" : sameSize ? "same name and size" : "same name (size differs or unknown)"
                found.append((rank, RecoveryOption(id: "backup-\(p)", kind: .backupFile(url: URL(fileURLWithPath: p), size: e.size, modifiedAt: e.modifiedAt, match: match),
                                                   title: rel, detail: "\(ByteCountFormatter.string(fromByteCount: e.size, countStyle: .file)) · modified \(e.modifiedAt.formatted(date: .abbreviated, time: .shortened)) · \(match)",
                                                   confidence: rank == 0 ? .inferredHigh : rank == 1 ? .inferredHigh : .inferredLow)))
            }
        }
        return found.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.title < $1.1.title }.prefix(limit).map(\.1)
    }

    // MARK: - Plan (preview) and restore

    public enum PlanError: Error, Equatable, LocalizedError {
        case sourceMissing, destinationInvalid(String), unreadableSource
        public var errorDescription: String? {
            switch self {
            case .sourceMissing: "The copy to restore from is no longer available."
            case .destinationInvalid(let why): "That destination can't be used: \(why)."
            case .unreadableSource: "FileGuard couldn't read the copy to restore from."
            }
        }
    }

    /// Builds a preview: source, checksum, destination and the final (never-conflicting) name.
    public func plan(_ source: RestorePlan.Source, destination: URL, name: String, recordID: Int64?) async throws -> RestorePlan {
        let (url, sha, size): (URL, String, Int64)
        switch source {
        case .version(let v, let objectURL):
            guard FileManager.default.fileExists(atPath: objectURL.path) else { throw PlanError.sourceMissing }
            (url, sha, size) = (objectURL, v.sha256, v.size)
        case .backup(let u):
            guard case .entry(let e) = probe.stat(u.path), e.kind == .file else { throw PlanError.sourceMissing }
            guard let h = try? FileHashing.sha256(of: u.path) else { throw PlanError.unreadableSource }
            (url, sha, size) = (u, h, e.size)
        }
        let dest = URL(fileURLWithPath: canonicalPath(destination), isDirectory: true)
        guard case .entry(let d) = probe.stat(dest.path), d.kind == .directory else { throw PlanError.destinationInvalid("it isn't a folder") }
        let wanted = Self.sanitize(name)
        return RestorePlan(source: source, sourceURL: url, expectedSHA256: sha, size: size, destinationDirectory: dest,
                           requestedName: wanted, finalName: Self.uniqueName(wanted, in: dest.path, probe: probe), recordID: recordID)
    }

    /// Performs an approved plan. Never overwrites: the file is written to a temporary name inside the
    /// destination, verified, then moved into place with an exclusive rename (fails instead of replacing,
    /// even if a file appears at that name in the meantime), and verified again. Every attempt is recorded.
    public func restore(_ plan: RestorePlan, now: @Sendable () -> Date = Date.init,
                        beforeCommit: (@Sendable (URL) -> Void)? = nil) async -> RestoreResult {
        let started = now()
        let dest = plan.destinationDirectory.path
        let sourceLabel: String = switch plan.source {
        case .version(let v, _): "FileGuard copy from \(v.capturedAt.formatted(date: .abbreviated, time: .shortened))"
        case .backup(let u): "backup: \(u.lastPathComponent)"
        }
        func finish(_ r: RestoreResult, detail: String?) async -> RestoreResult {
            var destination: String?
            var sha: String?
            if case .restored(let u, let h) = r { destination = u.path; sha = h }
            try? await database.recordRecovery(recordID: plan.recordID, source: sourceLabel, destination: destination ?? dest,
                                               succeeded: destination != nil, detail: detail, sha256: sha, verified: destination != nil,
                                               startedAt: started, finishedAt: now())
            return r
        }

        guard case .entry(let d) = probe.stat(dest), d.kind == .directory else {
            return await finish(.failed(reason: "The destination folder no longer exists."), detail: "destination missing")
        }
        guard access(dest, W_OK) == 0 else {
            return await finish(.failed(reason: "FileGuard isn't allowed to write to that folder. Choose another destination. Nothing was changed."), detail: "no write permission")
        }
        let tmp = dest + "/.fileguard-restore-\(UUID().uuidString)"
        let sha: String
        do { (sha, _) = try FileHashing.copyHashing(from: plan.sourceURL.path, to: tmp) } catch {
            unlink(tmp)
            return await finish(.failed(reason: "Copying failed (the source couldn't be read or the destination couldn't be written). Nothing was changed."), detail: "\(error)")
        }
        guard sha == plan.expectedSHA256 else {
            unlink(tmp)
            return await finish(.failed(reason: "The copy doesn't match its checksum — the source may be damaged. Nothing was written."), detail: "checksum mismatch \(sha.prefix(12)) ≠ \(plan.expectedSHA256.prefix(12))")
        }
        chmod(tmp, 0o644)
        beforeCommit?(URL(fileURLWithPath: dest + "/" + plan.finalName))

        var target = ""
        var committed = false
        var name = plan.finalName
        for _ in 0..<50 {
            target = dest + "/" + name
            if renamex_np(tmp, target, UInt32(RENAME_EXCL)) == 0 { committed = true; break }
            guard errno == EEXIST else { break }
            name = Self.uniqueName(plan.requestedName, in: dest, probe: probe, startAt: Self.restoredCounter(name) + 1)
        }
        guard committed else {
            unlink(tmp)
            return await finish(.failed(reason: "The restored file couldn't be put in place. Nothing was overwritten."), detail: "rename failed errno \(errno)")
        }
        guard (try? FileHashing.sha256(of: target)) == plan.expectedSHA256 else {
            return await finish(.failed(reason: "The restored file at “\(name)” didn't verify against its source. Please check it before relying on it."), detail: "post-restore verification failed")
        }
        return await finish(.restored(url: URL(fileURLWithPath: target), sha256: sha), detail: name == plan.requestedName ? nil : "saved as “\(name)” to avoid replacing an existing file")
    }

    // MARK: - Names

    /// A safe single path component: no separators, no "." / "..", no control characters, ≤ 240 bytes.
    public static func sanitize(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        s = String(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        s = s.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s == "." || s == ".." { s = "Restored file" }
        while s.utf8.count > 240 { s.removeLast() }
        return s
    }

    /// "Report.docx" → "Report (restored).docx" → "Report (restored 2).docx" … until free.
    public static func uniqueName(_ name: String, in dir: String, probe: any FileSystemProbe, startAt: Int = 0) -> String {
        func taken(_ n: String) -> Bool { if case .missing = probe.stat(dir + "/" + n) { return false }; return true }
        if startAt == 0 && !taken(name) { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var i = max(1, startAt)
        while true {
            let candidate = "\(base) (restored\(i == 1 ? "" : " \(i)"))" + (ext.isEmpty ? "" : ".\(ext)")
            if !taken(candidate) { return candidate }
            i += 1
        }
    }

    static func restoredCounter(_ name: String) -> Int {
        guard let r = name.range(of: #"\(restored( (\d+))?\)"#, options: .regularExpression) else { return 0 }
        let digits = name[r].filter(\.isNumber)
        return Int(digits) ?? 1
    }
}
