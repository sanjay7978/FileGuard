import FileGuardCore
import SwiftUI

struct FoldersView: View {
    @Environment(AppModel.self) private var app
    @State private var selection: MonitoredFolder.ID?
    @State private var confirmRemove: FolderStatus?

    private var selected: FolderStatus? { app.folders.first { $0.id == selection } }

    var body: some View {
        VStack(spacing: 0) {
            if app.folders.isEmpty {
                ContentUnavailableView {
                    Label("No monitored folders", systemImage: "folder.badge.plus")
                } description: {
                    Text("Choose a folder you care about — for example a project or an assignments folder. FileGuard reads names and metadata only, never contents, and never changes your files.")
                } actions: {
                    Button("Add Folder…") { add() }.buttonStyle(.borderedProminent).disabled(app.isDemo)
                }
            } else {
                table
            }
            Divider()
            HSplitOrStack {
                StorageCard(folder: selected)
                ExclusionsCard()
                AllGapsCard()
            }
            .padding(16)
            .frame(maxHeight: 280)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("Stop Monitoring", systemImage: "minus") { confirmRemove = selected }
                    .disabled(selected == nil || app.isDemo)
                    .help("Stop monitoring the selected folder (history is kept)")
            }
        }
        .confirmationDialog("Stop monitoring “\(confirmRemove?.folder.displayName ?? "")”?",
                            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
                            presenting: confirmRemove) { f in
            Button("Stop Monitoring", role: .destructive) { Task { await app.removeFolder(f.folder.id) } }
        } message: { _ in
            Text("FileGuard stops recording changes in this folder. Its recorded history is kept and stays searchable. Your files are not touched.")
        }
    }

    private var table: some View {
        Table(app.folders, selection: $selection) {
            TableColumn("Folder") { f in
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(f.folder.displayName).fontWeight(.medium)
                            if f.folder.origin == .demo { DemoBadge() }
                        }
                        Text(f.folder.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            .width(min: 220, ideal: 340)
            TableColumn("Status") { f in
                Label(f.state.isUnavailable ? "Unavailable" : f.state.title, systemImage: f.state.symbol)
                    .foregroundStyle(f.state.tint)
                    .help(f.state.title)
            }
            .width(min: 110, ideal: 130)
            TableColumn("Items") { f in Text("\(f.trackedItemCount)").monospacedDigit().foregroundStyle(.secondary) }
                .width(min: 60, ideal: 70)
            TableColumn("Last change") { f in Text(f.lastEventAt.map { Fmt.ago($0) } ?? "—").foregroundStyle(.secondary) }
                .width(min: 90, ideal: 110)
            TableColumn("Added") { f in Text(f.folder.addedAt.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary) }
                .width(min: 90, ideal: 100)
        }
        .contextMenu(forSelectionType: MonitoredFolder.ID.self) { ids in
            if let f = app.folders.first(where: { ids.contains($0.id) }), f.folder.origin == .live {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.folder.path)])
                }
                .disabled(f.state.isUnavailable)
                Button("Show Activity") { app.selection = .activity }
                if f.state.isUnavailable { Button("Choose Again…") { relink(f) } }
                Divider()
                Button("Stop Monitoring…", role: .destructive) { confirmRemove = f }
            }
        }
    }

    private func add() {
        Task { if let url = await FolderPicker.choose() { await app.addFolder(url) } }
    }

    private func relink(_ f: FolderStatus) {
        Task {
            if let url = await FolderPicker.choose(message: "Select “\(f.folder.displayName)” again to restore FileGuard's access.",
                                                   prompt: "Restore Access",
                                                   directory: URL(fileURLWithPath: f.folder.path).deletingLastPathComponent()) {
                await app.relinkFolder(f.folder.id, to: url)
            }
        }
    }
}

/// Side by side when there is room, stacked otherwise.
private struct HSplitOrStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) { content() }.frame(minWidth: 640)
            VStack(spacing: 16) { content() }
        }
    }
}

private struct ExclusionsCard: View {
    var body: some View {
        Card("Ignored items", systemImage: "eye.slash") {
            Text("Built-in").font(.caption).foregroundStyle(.secondary)
        } content: {
            Text("macOS housekeeping files are never recorded:").font(.caption).foregroundStyle(.secondary)
            Text(ExclusionRules.default.namePatterns.map { $0.replacingOccurrences(of: "\r", with: "") }.joined(separator: ", "))
                .font(.caption.monospaced()).lineLimit(3)
            Text("Symbolic links are recorded but never followed outside the folder. Custom exclusions arrive with incident rules (Phase 6).")
                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
    }
}

private struct AllGapsCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Card("Monitoring gaps", systemImage: "exclamationmark.triangle") {
            Text("\(app.gaps.count)").font(.caption).foregroundStyle(.secondary)
        } content: {
            if app.gaps.isEmpty {
                Label("None recorded — coverage has been complete.", systemImage: "checkmark.circle").font(.callout).foregroundStyle(.green)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(app.gaps) { GapRow(gap: $0) }
                    }
                }
            }
        }
    }
}

/// Where the selected folder's files live and what FileGuard can (and can't) tell about their cloud state (ADR-0015).
private struct StorageCard: View {
    @Environment(AppModel.self) private var app
    let folder: FolderStatus?
    @State private var diagnosis: CloudFolderDiagnosis?

    var body: some View {
        Card("Storage & cloud", systemImage: "icloud") {
            if let d = diagnosis { Text(d.location.title).font(.caption).foregroundStyle(.secondary) }
        } content: {
            if let folder, folder.folder.origin == .demo {
                HStack(spacing: 4) { DemoBadge(); Text("Demo folder — not a real location.").foregroundStyle(.secondary) }
            } else if folder == nil {
                Text("Select a folder to see where its files are stored.").foregroundStyle(.secondary)
            } else if let d = diagnosis {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(d.statements) { StatementRow(statement: $0) }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(folder?.id.uuidString ?? "")|\(app.dataVersion / 20)|\(folder?.state.title ?? "")") {
            diagnosis = nil
            if let folder { diagnosis = await app.cloudDiagnosis(for: folder) }
        }
    }
}

/// One diagnostic statement with its basis (Confirmed / Likely / Unknown) shown explicitly.
struct StatementRow: View {
    let statement: DiagnosticStatement

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(statement.basis.label)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 5).padding(.vertical, 1)
                .background(color.opacity(0.15), in: .capsule)
                .foregroundStyle(color)
                .frame(width: 74, alignment: .leading)
            Text(statement.text).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch statement.basis {
        case .fact: .green
        case .inference: .blue
        case .unknown: .gray
        }
    }
}
