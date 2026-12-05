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
        try await db.append(events.sorted { $0.observedAt < $1.observedAt })
        try await db.upsertGap(MonitoringGap(folderID: folder.id, reason: .eventsDropped, detectedAt: now.addingTimeInterval(-9 * 3600),
                                             detail: "Demo data — macOS reported lost events during a burst; the folder was rescanned.",
                                             reconciledChanges: 3))
    }
}
