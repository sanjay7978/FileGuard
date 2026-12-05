import FileGuardCore
import SwiftUI

@MainActor
@Observable
final class FileDetailModel {
    let recordID: Int64
    private(set) var record: FileRecord?
    private(set) var paths: [String] = []
    private(set) var timeline: [FileEvent] = []
    private(set) var gaps: [MonitoringGap] = []
    private(set) var existsNow: Bool?
    private(set) var loaded = false

    init(recordID: Int64) { self.recordID = recordID }

    /// - Parameter folderPath: path of a monitored folder by id (nil when not monitored / demo: can't verify).
    func load(_ db: FileGuardDatabase, folderPath: (MonitoredFolder.ID) -> String?) async {
        guard let r = try? await db.record(id: recordID) else { loaded = true; return }
        record = r
        paths = (try? await db.paths(ofRecord: recordID)) ?? []
        timeline = (try? await db.history(ofRecord: recordID)) ?? []
        gaps = (try? await db.gaps(folderID: r.folderID, overlapping: r.firstSeenAt, r.removedAt ?? Date())) ?? []
        existsNow = folderPath(r.folderID).map { Finder.exists(folderPath: $0, relativePath: r.currentPath) }
        loaded = true
    }

    /// Former names, oldest first, excluding the current one.
    var previousNames: [String] {
        var seen = Set<String>()
        return paths.map { Fmt.name($0) }.filter { $0 != record?.currentName && seen.insert($0).inserted }
    }

    /// Weakest confidence among the observed changes (how much of the story is inferred).
    var weakestConfidence: Confidence? { timeline.map(\.confidence).max() }
}

struct FileDetailView: View {
    @Environment(AppModel.self) private var app
    @State private var model: FileDetailModel

    init(recordID: Int64) { _model = State(initialValue: FileDetailModel(recordID: recordID)) }

    private var folder: MonitoredFolder? { model.record.flatMap { app.folderStatus($0.folderID)?.folder } }
    private var isDemo: Bool { model.record?.folderID == MockMonitoringService.demoFolder.id }

    var body: some View {
        ScrollView {
            if let r = model.record {
                VStack(alignment: .leading, spacing: 18) {
                    header(r)
                    location(r)
                    if !model.previousNames.isEmpty { previousNames }
                    timeline
                    confidence
                    recoverability(r)
                    metadata(r)
                }
                .padding(16)
            } else if model.loaded {
                ContentUnavailableView("File not found", systemImage: "questionmark.folder",
                                       description: Text("This record may have been removed by history retention or Clear History."))
            } else {
                ProgressView().padding(40)
            }
        }
        .task(id: app.dataVersion) {
            await model.load(app.database) { id in
                id == MockMonitoringService.demoFolder.id ? nil : app.folderStatus(id)?.folder.path
            }
        }
    }

    private func header(_ r: FileRecord) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.itemKind == .directory ? "folder.fill" : "doc.fill")
                .font(.system(size: 32)).foregroundStyle(r.status == .present ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.currentName).font(.title2.weight(.semibold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    StatusChip(status: r.status)
                    if isDemo { DemoBadge() }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func location(_ r: FileRecord) -> some View {
        DetailSection(title: r.status == .present ? "Current location" : "Last known location", systemImage: "mappin.and.ellipse") {
            Text("\(app.folderName(r.folderID)) › \(r.currentPath)")
                .font(.callout.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if isDemo {
                Label("Demo file — not on this Mac", systemImage: "theatermasks").font(.caption).foregroundStyle(.purple)
            } else if let exists = model.existsNow {
                if exists {
                    Label("Verified just now: the file is at this location", systemImage: "checkmark.seal.fill")
                        .font(.caption).foregroundStyle(.green)
                    Button("Show in Finder", systemImage: "folder") {
                        if let f = folder, !Finder.revealIfPresent(folderPath: f.path, relativePath: r.currentPath) {
                            app.lastError = .folderNotAllowed(displayName: r.currentName, reason: "it moved after it was verified")
                        }
                    }
                    .controlSize(.small)
                } else {
                    Label("Not at this location now", systemImage: "xmark.seal").font(.caption).foregroundStyle(.orange)
                }
            } else {
                Label("Can't verify: the folder isn't being monitored now", systemImage: "questionmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var previousNames: some View {
        DetailSection(title: "Previous names", systemImage: "clock.arrow.circlepath") {
            ForEach(model.previousNames, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
        }
    }

    private var timeline: some View {
        DetailSection(title: "Observed changes", systemImage: "list.bullet") {
            if model.timeline.isEmpty {
                Text("No changes recorded (older history may have been removed by retention).").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(model.timeline.enumerated()), id: \.element.id) { i, e in
                TimelineRow(event: e, isLast: i == model.timeline.count - 1)
            }
            Text("Times are when FileGuard observed each change, not necessarily when it happened.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var confidence: some View {
        DetailSection(title: "How complete is this history?", systemImage: "checkmark.shield") {
            if let w = model.weakestConfidence {
                HStack(spacing: 6) {
                    Text("Weakest step:").font(.callout)
                    ConfidenceBadge(confidence: w)
                }
            }
            if model.gaps.isEmpty {
                Label("No monitoring gaps while FileGuard knew this file", systemImage: "checkmark.circle")
                    .font(.callout).foregroundStyle(.green)
            } else {
                Label("\(model.gaps.count) monitoring gap\(model.gaps.count == 1 ? "" : "s") during this file's history — changes in those periods may be missing or merged.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                ForEach(model.gaps.prefix(3)) { g in
                    Text("• \(g.reason.displayName), \(g.detectedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("FileGuard cannot tell which app made a change.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func recoverability(_ r: FileRecord) -> some View {
        DetailSection(title: "Recovery", systemImage: "arrow.uturn.backward.circle") {
            switch r.status {
            case .present:
                Text(model.existsNow == true ? "The file exists at its current location." : "The file was last recorded as present.")
                    .font(.callout)
            case .removed:
                Text("FileGuard doesn't know whether a copy exists. If it was moved to the Trash, check the Trash in Finder. Time Machine or another backup may also have it.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            case .merged:
                Text("This was a temporary file that became the new version of another file (an app's save). There is nothing separate to recover.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                ComingLaterBadge(phase: 7)
                Text("Guided recovery and optional versioning are not available yet.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func metadata(_ r: FileRecord) -> some View {
        DetailSection(title: "Details", systemImage: "info.circle") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Kind", r.itemKind.map { $0.rawValue.capitalized } ?? "Unknown")
                row("Size", Fmt.bytes(r.size))
                row("Modified", r.modifiedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Unknown")
                row("First seen", r.firstSeenAt.formatted(date: .abbreviated, time: .shortened))
                row(r.status == .present ? "Last change" : "Removed", (r.removedAt ?? r.lastSeenAt).formatted(date: .abbreviated, time: .shortened))
                row("File identity", r.identity.map { "device \($0.device), inode \($0.inode)" } ?? "Unknown")
            }
            .font(.caption)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
}

private struct DetailSection<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct TimelineRow: View {
    let event: FileEvent
    let isLast: Bool
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Image(systemName: event.kind.symbol).foregroundStyle(event.kind.tint).font(.body)
                if !isLast { Rectangle().fill(.separator).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 18)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(event.kind.displayName).font(.callout.weight(.medium))
                    ConfidenceBadge(confidence: event.confidence, compact: true)
                }
                if let p = event.previousPath {
                    Text("\(p) → \(event.path)").font(.caption.monospaced()).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(event.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text(event.observedAt.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(.tertiary)
                if !event.notes.isEmpty || !event.sourceEventIDs.isEmpty {
                    DisclosureGroup("Evidence", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(event.notes, id: \.self) { Text("• \($0)").font(.caption).fixedSize(horizontal: false, vertical: true) }
                            if !event.sourceEventIDs.isEmpty {
                                Text("macOS event IDs: \(event.sourceEventIDs.map(String.init).joined(separator: ", "))")
                                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 2)
                    }
                    .font(.caption)
                }
            }
            .padding(.bottom, isLast ? 0 : 10)
        }
        .accessibilityElement(children: .combine)
    }
}
