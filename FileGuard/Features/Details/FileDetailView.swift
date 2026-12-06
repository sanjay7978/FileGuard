import FileGuardCore
import SwiftUI

/// Loads an evidence-based investigation of one file (runs in the database actor; verification reads metadata only).
@MainActor
@Observable
final class InvestigationModel {
    let recordID: Int64
    private(set) var investigation: Investigation?
    private(set) var loaded = false

    init(recordID: Int64) { self.recordID = recordID }

    func load(_ engine: InvestigationEngine) async {
        investigation = try? await engine.investigate(recordID: recordID)
        loaded = true
    }
}

/// The file-details inspector: what happened to this file, with evidence and uncertainty.
struct FileDetailView: View {
    @Environment(AppModel.self) private var app
    @State private var model: InvestigationModel

    init(recordID: Int64) { _model = State(initialValue: InvestigationModel(recordID: recordID)) }

    var body: some View {
        ScrollView {
            if let inv = model.investigation {
                VStack(alignment: .leading, spacing: 18) {
                    Header(inv: inv)
                    VerdictCard(inv: inv)
                    Text(inv.summary).font(.callout).textSelection(.enabled)
                        .accessibilityLabel("Summary: \(inv.summary)")
                    if !inv.findings.isEmpty { FindingsSection(findings: inv.findings) }
                    if inv.locations.count > 1 { PathHistory(inv: inv) }
                    Timeline(steps: inv.steps)
                    if !inv.related.isEmpty { RelatedSection(related: inv.related) }
                    MetadataSection(record: inv.record)
                    CloudSection(record: inv.record,
                                 hadEviction: inv.steps.contains { if case .event(.contentEvicted) = $0.kind { return true }; return false })
                }
                .padding(16)
            } else if model.loaded {
                ContentUnavailableView("File not found", systemImage: "questionmark.folder",
                                       description: Text("This record may have been removed by history retention or Clear History."))
            } else {
                ProgressView("Investigating…").padding(40)
            }
        }
        .task(id: app.dataVersion) {
            try? await Task.sleep(for: .milliseconds(model.loaded ? 300 : 0))
            guard !Task.isCancelled else { return }
            await model.load(app.makeInvestigator())
        }
    }
}

// MARK: - Sections

private struct Header: View {
    @Environment(AppModel.self) private var app
    let inv: Investigation

    var body: some View {
        let r = inv.record
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: r.itemKind == .directory ? "folder.fill" : "doc.fill")
                .font(.system(size: 32)).foregroundStyle(r.status == .present ? Color.accentColor : .secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(r.currentName).font(.title2.weight(.semibold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    StatusChip(status: r.status)
                    if case .demo = inv.verdict { DemoBadge() }
                    ConfidenceBadge(confidence: inv.overallConfidence, compact: true)
                        .help("The weakest step in this history")
                }
                if inv.previousNames.count > 0 {
                    Text("Also known as \(inv.previousNames.map { "“\($0)”" }.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.purple)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct VerdictCard: View {
    @Environment(AppModel.self) private var app
    let inv: Investigation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(inv.verdict.headline, systemImage: symbol).font(.headline).foregroundStyle(tint)
            Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if let path = inv.verdict.revealablePath {
                Button("Show in Finder", systemImage: "folder") { reveal(path) }
                    .controlSize(.small)
                    .help("FileGuard checks again that it's there before opening Finder")
            }
            if inv.verdict.revealablePath == nil {
                Button("Recovery options…", systemImage: "arrow.uturn.backward.circle") { app.openRecovery(recordID: inv.record.id) }
                    .controlSize(.small)
                    .help("See where a copy might be and restore it safely")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }

    private func reveal(_ path: String) {
        guard let folder = app.folderStatus(inv.record.folderID)?.folder,
              Finder.revealIfPresent(folderPath: folder.path, relativePath: path) else {
            app.lastError = .folderNotAllowed(displayName: inv.record.currentName, reason: "it moved after it was verified. Its history will update shortly")
            return
        }
    }

    private var detail: String {
        let folder = app.folderName(inv.record.folderID)
        switch inv.verdict {
        case .verifiedPresent(let p): return "\(folder) › \(p)"
        case .foundElsewhere(let p): return "\(folder) › \(p) — found by its identity; the move isn't recorded yet."
        case .unverified(let p, let why): return "Last recorded at \(folder) › \(p). Can't check because \(why)."
        case .notAtLastKnownPath(let p): return "Last recorded at \(folder) › \(p), but nothing is there now."
        case .differentItemAtPath(let p): return "\(folder) › \(p) now holds a different file."
        case .leftMonitoredFolder(let p, let at): return "Left from \(folder) › \(p) on \(at.formatted(date: .abbreviated, time: .shortened)). Check the Trash or other folders — FileGuard can't see where it went."
        case .unlinked(let p, let at): return "Removed from \(folder) › \(p) on \(at.formatted(date: .abbreviated, time: .shortened)). Not proof the data is gone: a backup, a copy or the Trash may have it."
        case .removedUnknown(let p, let at): return "No longer at \(folder) › \(p) (noticed \(at.formatted(date: .abbreviated, time: .shortened))). How it disappeared is unknown."
        case .mergedIntoAnother: return "A temporary file an app used while saving; its content became another file's new version."
        case .demo(let p): return "\(folder) › \(p) — simulated, nothing to check on this Mac."
        }
    }

    private var symbol: String {
        switch inv.verdict {
        case .verifiedPresent, .foundElsewhere: "checkmark.seal.fill"
        case .unverified, .demo: "questionmark.circle"
        case .notAtLastKnownPath, .differentItemAtPath, .removedUnknown: "exclamationmark.triangle.fill"
        case .leftMonitoredFolder: "arrow.up.right.square"
        case .unlinked: "minus.circle"
        case .mergedIntoAnother: "arrow.triangle.merge"
        }
    }

    private var tint: Color {
        switch inv.verdict {
        case .verifiedPresent, .foundElsewhere: .green
        case .demo: .purple
        case .unverified, .mergedIntoAnother: .secondary
        default: .orange
        }
    }
}

private struct FindingsSection: View {
    let findings: [Finding]

    var body: some View {
        DetailSection(title: "Things to know", systemImage: "lightbulb") {
            ForEach(findings) { f in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: f.severity == .info ? "info.circle" : "exclamationmark.triangle")
                        .foregroundStyle(f.severity == .info ? Color.blue : .orange).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.title).font(.callout.weight(.medium))
                        Text(f.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(f.severity == .info ? "Note" : "Uncertain"): \(f.title). \(f.detail)")
            }
        }
    }
}

private struct PathHistory: View {
    let inv: Investigation

    var body: some View {
        DetailSection(title: "Where it has been", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
            ForEach(Array(inv.locations.enumerated()), id: \.element.id) { i, seg in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1).").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(seg.path).font(.caption.monospaced()).textSelection(.enabled)
                        Text("from \(seg.since.formatted(date: .abbreviated, time: .shortened))\(seg.until.map { " to \($0.formatted(date: .abbreviated, time: .shortened))" } ?? " — last known")")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                }
            }
        }
    }
}

private struct Timeline: View {
    let steps: [InvestigationStep]

    var body: some View {
        DetailSection(title: "What happened", systemImage: "list.bullet") {
            if steps.isEmpty {
                Text("No changes are recorded for this file (they may have been removed by history retention).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, s in
                StepRow(step: s, isLast: i == steps.count - 1)
            }
            Text("Times are when FileGuard observed each change, not necessarily when it happened.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
    }
}

private struct StepRow: View {
    let step: InvestigationStep
    let isLast: Bool
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Image(systemName: symbol).foregroundStyle(tint)
                if !isLast { Rectangle().fill(.separator).frame(width: 1).frame(maxHeight: .infinity) }
            }
            .frame(width: 18)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(step.summary).font(.callout.weight(.medium))
                    ConfidenceBadge(confidence: step.confidence, compact: true)
                }
                if let from = step.fromPath, from != step.toPath {
                    Text("\(from) → \(step.toPath)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    Text(step.toPath).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Text(step.at.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(.tertiary)
                DisclosureGroup("Evidence", isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(step.evidence.basis, id: \.self) { Text("• \($0)").font(.caption) }
                        Text("FileGuard event \(step.evidence.eventIDs.map { String($0.uuidString.prefix(8)) }.joined(separator: ", "))")
                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        if !step.evidence.fsEventIDs.isEmpty {
                            Text("macOS event IDs: \(step.evidence.fsEventIDs.map(String.init).joined(separator: ", "))")
                                .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.top, 2)
                }
                .font(.caption)
            }
            .padding(.bottom, isLast ? 0 : 10)
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch step.kind {
        case .event(let k): k.symbol
        case .movedWithFolder: "folder.badge.gearshape"
        }
    }

    private var tint: Color {
        switch step.kind {
        case .event(let k): k.tint
        case .movedWithFolder: .purple
        }
    }
}

private struct RelatedSection: View {
    @Environment(AppModel.self) private var app
    let related: [RelatedFile]

    var body: some View {
        DetailSection(title: "Possibly related", systemImage: "link") {
            Text("Shown for context. FileGuard never merges these into this file's history.")
                .font(.caption2).foregroundStyle(.tertiary)
            ForEach(related) { rel in
                Button { app.inspect(recordID: rel.record.id) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(label(rel.relation)).font(.caption.weight(.semibold))
                            if rel.confidence != .unknown { ConfidenceBadge(confidence: rel.confidence, compact: true) }
                        }
                        Text("\(rel.record.currentName) — \(app.folderName(rel.record.folderID)) › \(rel.record.currentPath)")
                            .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        Text(rel.reason).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows that file's history")
            }
        }
    }

    private func label(_ r: RelatedFile.Relation) -> String {
        switch r {
        case .continuedInAnotherFolder: "Continued in another folder"
        case .cameFromAnotherFolder: "Came from another folder"
        case .possibleContinuation: "Possible match (not confirmed)"
        case .probablySameFileReturning: "Probably the same file, at another time"
        case .reusedIdentity: "Different file, same identifier"
        case .hardLink: "Another name for this file"
        case .sameName: "Different file, same name"
        case .mergedTemporary: "Temporary save file"
        }
    }
}

private struct MetadataSection: View {
    let record: FileRecord

    var body: some View {
        DetailSection(title: "Details", systemImage: "info.circle") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                row("Kind", record.itemKind.map { $0.rawValue.capitalized } ?? "Unknown")
                row("Size", Fmt.bytes(record.size))
                row("Modified", record.modifiedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Unknown")
                row("First seen", record.firstSeenAt.formatted(date: .abbreviated, time: .shortened))
                row(record.status == .present ? "Last change" : "Removed", (record.removedAt ?? record.lastSeenAt).formatted(date: .abbreviated, time: .shortened))
                row("File identity", record.identity.map { "device \($0.device), inode \($0.inode)" } ?? "Unknown")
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

/// Cloud state of a file in a cloud folder (ADR-0015). Metadata only — the file is never opened or downloaded.
/// Hidden for local folders and for folders not monitored right now (nothing could be confirmed).
private struct CloudSection: View {
    @Environment(AppModel.self) private var app
    let record: FileRecord
    let hadEviction: Bool
    @State private var statements: [DiagnosticStatement] = []

    var body: some View {
        Group {
            if !statements.isEmpty {
                DetailSection(title: "Cloud", systemImage: "icloud") {
                    ForEach(statements) { StatementRow(statement: $0) }
                }
            }
        }
        .task(id: "\(record.id)|\(record.status)|\(record.lastSeenAt)") { statements = await load() }
    }

    private func load() async -> [DiagnosticStatement] {
        guard let f = app.folderStatus(record.folderID), f.folder.origin == .live, f.state == .monitoring else { return [] }
        let root = f.folder.path, rel = record.currentPath, present = record.status == .present, evicted = hadEviction
        return await Task.detached {
            let location = CloudDiagnostics.location(of: root)
            guard location.isCloud else { return [] }
            if !present { return CloudDiagnostics.removalStatements(location: location, hadEvictionBefore: evicted) }
            guard let status = CloudDiagnostics.status(ofFile: root + "/" + rel) else { return [] }
            return CloudDiagnostics.statements(for: status, location: location)
        }.value
    }
}

struct DetailSection<Content: View>: View {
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
