import Foundation

/// Seeds an (in-memory) database with a believable, clearly labelled demo history so every screen can be
/// previewed through the REAL query code. Every event has `origin == .demo` and a "Demo data" note;
/// the demo database is never written to disk.
public enum DemoData {
    public static func seed(_ db: FileGuardDatabase, now: Date = Date()) async throws {
        let folder = MockMonitoringService.demoFolder
        try await db.upsertFolder(folder)
        var events: [FileEvent] = []
        var inode: UInt64 = 1000
        func add(_ kind: FileEventKind, _ path: String, prev: String? = nil, conf: Confidence = .observed,
                 hoursAgo: Double, ino: UInt64? = nil, item: ItemKind = .file, size: Int64? = 24_576, note: String? = nil) {
            let id = ino ?? { inode += 1; return inode }()
            events.append(FileEvent(folderID: folder.id, kind: kind, confidence: conf, path: path, previousPath: prev,
                                    itemKind: item, identity: FileIdentity(device: 1, inode: id),
                                    observedAt: now.addingTimeInterval(-hoursAgo * 3600),
                                    notes: ["Demo data — not real activity"] + (note.map { [$0] } ?? []),
                                    origin: .demo, size: size, modifiedAt: now.addingTimeInterval(-hoursAgo * 3600)))
        }
        // The spec's example story.
        add(.created, "Desktop/Assignment.pdf", hoursAgo: 20, ino: 501)
        add(.renamed, "Desktop/DBMS_Assignment.pdf", prev: "Desktop/Assignment.pdf", conf: .inferredHigh, hoursAgo: 19, ino: 501)
        add(.moved, "Documents/College/DBMS_Assignment.pdf", prev: "Desktop/DBMS_Assignment.pdf", conf: .inferredHigh, hoursAgo: 18.5, ino: 501)
        add(.modified, "Documents/College/DBMS_Assignment.pdf", hoursAgo: 3, ino: 501)
        // An atomic save, a project session, some photos, a removal and a move-in.
        add(.created, "Documents/report.docx", hoursAgo: 16, ino: 502)
        add(.replaced, "Documents/report.docx", prev: "Documents/.~report.docx.tmp", conf: .inferredHigh, hoursAgo: 15, ino: 503)
        add(.created, "Projects/demo-app", hoursAgo: 12, item: .directory, size: nil)
        for (i, f) in ["Package.swift", "Sources/App.swift", "Sources/Model.swift", "README.md"].enumerated() {
            add(.created, "Projects/demo-app/\(f)", hoursAgo: 12 - Double(i) * 0.1)
        }
        for h in stride(from: 11.0, through: 1.0, by: -1.5) {
            add(.modified, "Projects/demo-app/Sources/App.swift", hoursAgo: h)
        }
        for i in 0..<12 { add(.created, "Photos/IMG_20\(String(format: "%02d", i)).heic", hoursAgo: 9 - Double(i) * 0.05, size: 2_400_000) }
        add(.removed, "Downloads/old-installer.dmg", hoursAgo: 7, size: 180_000_000,
            note: "macOS reported it was unlinked. This is not proof the data is unrecoverable.")
        add(.movedIntoScope, "Documents/Scans/receipt.pdf", conf: .inferredLow, hoursAgo: 5)
        add(.metadataChanged, "Documents/notes.md", hoursAgo: 2)
        add(.created, "Documents/notes.md", hoursAgo: 6)
        // The demo incident's evidence: 60 removals within 22 seconds (58 moved out, 2 unlinked).
        let burstStart = now.addingTimeInterval(-4 * 3600)
        var removals: [FileEvent] = []
        for i in 0..<60 {
            inode += 1
            removals.append(FileEvent(folderID: folder.id, kind: .removed, confidence: .observed,
                                      path: "Photos/Old/IMG_\(String(format: "%04d", i)).heic", itemKind: .file,
                                      identity: FileIdentity(device: 1, inode: inode),
                                      observedAt: burstStart.addingTimeInterval(Double(i) * 22.0 / 59.0),
                                      notes: ["Demo data — not real activity"], origin: .demo,
                                      rawFlags: (i < 58 ? FSEventFlags.renamed : FSEventFlags.removed).rawValue, size: 2_400_000))
        }
        try await db.append((events + removals).sorted { $0.observedAt < $1.observedAt })
        // A labelled demo incident so the Incidents screen can be previewed.
        try await db.upsertIncident(Incident(
            folderID: folder.id, rule: .bulkRemoval, severity: .medium, openedAt: now.addingTimeInterval(-4 * 3600),
            title: "Demo data — 60 files removed from Demo Folder",
            explanation: "Demo data — not real activity. 60 files left “Demo Folder” within 22 seconds. Of these, 58 moved out of the folder (often to the Trash), 2 unlinked (for example deleted by a command or an app). Removed here means they are no longer in the folder — not that the data is permanently gone. Threshold: 50 files within 30 seconds.",
            affectedCount: 60, samplePaths: removals.map(\.path),
            kindCounts: ["removed": 60], firstEventAt: burstStart, lastEventAt: burstStart.addingTimeInterval(22),
            recommendations: IncidentDetector.recommendations(for: .bulkRemoval), thresholdDescription: "50 files within 30 seconds",
            isDemo: true), evidence: removals.map(\.id))
        try await db.upsertGap(MonitoringGap(folderID: folder.id, reason: .eventsDropped, detectedAt: now.addingTimeInterval(-9 * 3600),
                                             detail: "Demo data — macOS reported lost events during a burst; the folder was rescanned.",
                                             reconciledChanges: 3))
    }
}
