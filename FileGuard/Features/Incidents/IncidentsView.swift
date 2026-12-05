import FileGuardCore
import SwiftUI

extension IncidentSeverity {
    var tint: Color {
        switch self {
        case .low: .blue
        case .medium: .orange
        case .high: .red
        }
    }
    var symbol: String {
        switch self {
        case .low: "info.circle.fill"
        case .medium: "exclamationmark.triangle.fill"
        case .high: "exclamationmark.octagon.fill"
        }
    }
}

extension IncidentRule {
    var symbol: String {
        switch self {
        case .bulkRemoval: "trash"
        case .bulkModification: "pencil.and.list.clipboard"
        case .massRename: "character.cursor.ibeam"
        case .importantFolderChange: "star"
        case .unusualActivity: "waveform.path.ecg"
        case .accessLost: "lock.slash"
        case .folderUnavailable: "folder.badge.questionmark"
        }
    }
}

struct SeverityBadge: View {
    let severity: IncidentSeverity
    var body: some View {
        Label(severity.displayName, systemImage: severity.symbol)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(severity.tint.opacity(0.15), in: .capsule)
            .foregroundStyle(severity.tint)
            .accessibilityLabel("Severity \(severity.displayName)")
    }
}

struct IncidentsView: View {
    @Environment(AppModel.self) private var app
    @State private var filter: IncidentStatus? = .open

    private var shown: [Incident] {
        app.incidents.filter { filter == nil || $0.status == filter }
    }

    var body: some View {
        @Bindable var app = app
        HSplitView {
            VStack(spacing: 0) {
                Picker("Show", selection: $filter) {
                    Text("Open (\(app.incidents.filter { $0.status == .open }.count))").tag(IncidentStatus?.some(.open))
                    Text("Reviewed").tag(IncidentStatus?.some(.reviewed))
                    Text("Dismissed").tag(IncidentStatus?.some(.dismissed))
                    Text("All").tag(IncidentStatus?.none)
                }
                .pickerStyle(.segmented).labelsHidden().padding(10)
                if shown.isEmpty {
                    ContentUnavailableView {
                        Label(filter == .open ? "No open incidents" : "Nothing here", systemImage: "checkmark.shield")
                    } description: {
                        Text(filter == .open
                             ? "FileGuard checks for many files removed, changed or renamed at once, changes in important locations, unusually high activity, and lost folder access. You'll be alerted if something crosses a threshold."
                             : "Incidents you review or dismiss appear here.")
                    }
                } else {
                    List(shown, selection: $app.selectedIncidentID) { i in
                        IncidentRow(incident: i).tag(i.id)
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            }
            .frame(minWidth: 280, idealWidth: 340)

            Group {
                if let id = app.selectedIncidentID, let i = app.incidents.first(where: { $0.id == id }) {
                    IncidentDetail(incident: i).id(i.id)
                } else {
                    ContentUnavailableView("Select an incident", systemImage: "exclamationmark.shield",
                                           description: Text("See what happened, the evidence, and safe next steps."))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if app.selectedIncidentID == nil { app.selectedIncidentID = shown.first?.id }
        }
    }
}

private struct IncidentRow: View {
    @Environment(AppModel.self) private var app
    let incident: Incident

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: incident.rule.symbol).foregroundStyle(incident.severity.tint).frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(incident.title).fontWeight(.medium).lineLimit(1)
                HStack(spacing: 6) {
                    SeverityBadge(severity: incident.severity)
                    if incident.isDemo { DemoBadge() }
                    if incident.status != .open {
                        Text(incident.status == .reviewed ? "Reviewed" : "Dismissed").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Text("\(app.folderName(incident.folderID)) · \(Fmt.ago(incident.openedAt))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct IncidentDetail: View {
    @Environment(AppModel.self) private var app
    let incident: Incident
    @State private var note = ""
    @State private var showDismiss = false
    @State private var ignoreLocation = false
    @State private var evidence: [FileEvent] = []

    private var location: String? { commonLocation(of: incident.samplePaths) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Card("What happened", systemImage: "text.magnifyingglass") {
                    EmptyView()
                } content: {
                    Text(incident.explanation).textSelection(.enabled)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("Folder", app.folderName(incident.folderID))
                        row("Rule", "\(incident.rule.displayName) — \(incident.thresholdDescription)")
                        if let a = incident.firstEventAt, let b = incident.lastEventAt {
                            row("Observed", "\(a.formatted(date: .abbreviated, time: .standard)) → \(b.formatted(date: .omitted, time: .standard))")
                        }
                        if !incident.kindCounts.isEmpty {
                            row("Changes", incident.kindCounts.sorted { $0.value > $1.value }
                                .map { "\($0.value) \(FileEventKind(rawValue: $0.key)?.displayName.lowercased() ?? $0.key)" }.joined(separator: ", "))
                        }
                    }
                    .font(.caption)
                    Text("FileGuard took no action. It never deletes, moves, blocks or stops anything.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if incident.affectedCount > 0 { affected }
                Card("Suggested next steps", systemImage: "list.bullet.clipboard") {
                    EmptyView()
                } content: {
                    ForEach(incident.recommendations, id: \.self) { r in
                        Label(r, systemImage: "arrow.right.circle").font(.callout)
                    }
                }
                actions
            }
            .padding(20)
        }
        .task(id: incident.updatedAt) { evidence = await app.environment.incidents.evidence(for: incident.id, limit: 200) }
        .sheet(isPresented: $showDismiss) { dismissSheet }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: incident.rule.symbol).font(.system(size: 30)).foregroundStyle(incident.severity.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(incident.title).font(.title2.weight(.semibold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    SeverityBadge(severity: incident.severity)
                    if incident.isDemo { DemoBadge() }
                    Text(incident.status == .open ? "Needs review" : incident.status == .reviewed ? "Reviewed" : "Dismissed")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let n = incident.reviewNote, !n.isEmpty { Text("Note: \(n)").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var affected: some View {
        Card("Affected files", systemImage: "doc.on.doc") {
            Text("\(incident.affectedCount)").font(.caption).foregroundStyle(.secondary)
        } content: {
            let rows = evidence.isEmpty ? [] : Array(evidence.prefix(25))
            if rows.isEmpty {
                ForEach(incident.samplePaths.prefix(25), id: \.self) { Text($0).font(.caption.monospaced()) }
            } else {
                ForEach(rows) { e in
                    Button { Task { await app.inspect(e) } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: e.kind.symbol).foregroundStyle(e.kind.tint).font(.caption)
                            Text(e.previousPath.map { "\($0) → \(e.path)" } ?? e.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(e.observedAt.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Investigates this file")
                }
            }
            if incident.affectedCount > 25 {
                Button("Show all \(incident.affectedCount) in Activity") { app.showInActivity(incident) }.buttonStyle(.link)
            }
        }
    }

    private var actions: some View {
        HStack {
            if incident.status == .open {
                TextField("Note", text: $note).textFieldStyle(.roundedBorder).frame(minWidth: 80, maxWidth: 180)
                Button("Reviewed") { Task { await app.markReviewed(incident.id, note: note.isEmpty ? nil : note) } }
                    .buttonStyle(.borderedProminent)
                    .help("Mark as reviewed: you've looked at it; it stays in the history")
                    .fixedSize()
                Button("Dismiss…") { showDismiss = true }
                    .help("Not a problem")
            } else {
                Button("Reopen") { Task { await app.reopen(incident.id) } }
            }
            Spacer()
            Button("Show in Activity") { app.showInActivity(incident) }
        }
    }

    private var dismissSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dismiss this incident?").font(.headline)
            Text("Dismissing marks it as not a problem. It stays in the history under Dismissed.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("Optional note (for example “photo cleanup”)", text: $note).textFieldStyle(.roundedBorder)
            if let loc = location {
                Toggle("Don't alert about changes inside “\(loc)” in future", isOn: $ignoreLocation)
                Text("FileGuard will keep recording changes there; it just won't open incidents for them. You can undo this in Settings › Alerts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showDismiss = false }.keyboardShortcut(.cancelAction)
                Button("Dismiss") {
                    Task {
                        await app.dismiss(incident.id, note: note.isEmpty ? nil : note, ignoreLocation: ignoreLocation ? location : nil)
                        showDismiss = false
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled)
        }
    }
}
