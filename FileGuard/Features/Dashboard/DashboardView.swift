import AppKit
import FileGuardCore
import SwiftUI

/// Phase 2 dashboard: status, monitored folders, monitoring gaps, recent events. Full UI is Phase 4.
struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isDemo { DemoBanner() }
            if let error = model.startupError ?? model.lastError {
                ErrorBanner(error: error) { model.lastError = nil }
            }

            StatusHeader(status: model.status, eventCount: model.totalEventCount) {
                Task { if let url = await FolderPicker.choose() { await model.addFolder(url) } }
            }
            .padding(20)

            Divider()

            if model.folders.isEmpty && model.recentEvents.isEmpty {
                ContentUnavailableView {
                    Label("No folders monitored yet", systemImage: "folder.badge.plus")
                } description: {
                    Text("FileGuard only watches folders you choose. It records names, locations and changes — never file contents.")
                } actions: {
                    Button("Choose a Folder…") {
                        Task { if let url = await FolderPicker.choose() { await model.addFolder(url) } }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                        Section("Files matching “\(model.searchText)” (current or former names)") {
                            if model.searchResults.isEmpty {
                                Text("No recorded file has had a name containing this text.").foregroundStyle(.secondary)
                            }
                            ForEach(model.searchResults) { SearchResultRow(result: $0) }
                        }
                    }
                    Section("Monitored Folders") {
                        ForEach(model.folders) { FolderRow(status: $0) }
                    }
                    if !model.gaps.isEmpty {
                        Section {
                            ForEach(model.gaps.prefix(10)) { GapRow(gap: $0) }
                        } header: {
                            Text("Monitoring Gaps")
                        } footer: {
                            Text("Periods where FileGuard's record may be incomplete. Changes found by rescans are marked as inferred.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("Recent Activity") {
                        if model.recentEvents.isEmpty {
                            Text("No changes observed yet.").foregroundStyle(.secondary)
                        }
                        ForEach(model.recentEvents) { EventRow(event: $0) }
                    }
                }
                .accessibilityLabel("FileGuard dashboard")
                .searchable(text: Binding(get: { model.searchText }, set: { model.search($0) }),
                            prompt: "Find a file by current or former name")
            }
        }
        .navigationTitle("FileGuard")
    }
}

/// System folder picker. The chosen folder is the user's explicit consent (and, in the sandbox,
/// what grants FileGuard read access to it).
@MainActor
enum FolderPicker {
    static func choose() async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = "Monitor Folder"
        panel.message = "Choose a folder for FileGuard to monitor. FileGuard reads names and metadata only, and never changes files."
        return await panel.begin() == .OK ? panel.url : nil
    }
}

private struct StatusHeader: View {
    let status: MonitoringStatus
    let eventCount: Int
    let addFolder: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: status.symbolName)
                .font(.system(size: 34))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title).font(.title2.weight(.semibold))
                Text("\(eventCount) event\(eventCount == 1 ? "" : "s") recorded this session")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button("Add Folder…", systemImage: "folder.badge.plus", action: addFolder)
        }
    }

    private var tint: Color {
        switch status {
        case .monitoring: .green
        case .degraded: .orange
        case .paused: .yellow
        default: .secondary
        }
    }
}

private struct FolderRow: View {
    @Environment(AppModel.self) private var model
    let status: FolderStatus

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.folder.displayName).fontWeight(.medium)
                Text(status.folder.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(status.state.title).font(.caption)
                Text("\(status.trackedItemCount) items").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            if status.folder.origin == .live {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: status.folder.path)])
                }
                Button("Stop Monitoring", role: .destructive) {
                    Task { await model.removeFolder(status.folder.id) }
                }
            }
        }
    }

    private var symbol: String {
        switch status.state {
        case .monitoring: "folder.fill"
        case .paused: "pause.circle"
        case .unavailable: "exclamationmark.triangle"
        default: "hourglass"
        }
    }

    private var tint: Color {
        switch status.state {
        case .monitoring: .accentColor
        case .unavailable: .orange
        default: .secondary
        }
    }
}

private struct GapRow: View {
    let gap: MonitoringGap

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(gap.reason.displayName).fontWeight(.medium)
                    if gap.startedAt != nil && gap.endedAt == nil && gap.reason != .inaccessibleItems {
                        Text("ONGOING").font(.caption2.bold()).padding(.horizontal, 4)
                            .background(.orange.opacity(0.2), in: .capsule)
                    }
                }
                Text(gap.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(gap.detectedAt, style: .time).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SearchResultRow: View {
    let result: FileSearchResult

    var body: some View {
        let r = result.record
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: r.status == .present ? "doc" : "doc.badge.ellipsis")
                .foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.currentName).fontWeight(.medium)
                Text(r.status == .present ? "Last known location: \(r.currentPath)"
                                          : "Removed from the folder (last seen at \(r.currentPath)) — not necessarily deleted")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                let former = result.matchedNames.filter { $0 != r.currentName.searchNormalized }
                if !former.isEmpty {
                    Text("Previously named: \(former.joined(separator: ", "))").font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Text(r.lastSeenAt, style: .date).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct EventRow: View {
    let event: FileEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(event.kind.displayName).fontWeight(.medium)
                    ConfidenceBadge(confidence: event.confidence)
                    if event.origin == .demo {
                        Text("DEMO").font(.caption2.bold()).padding(.horizontal, 4)
                            .background(.purple.opacity(0.2), in: .capsule)
                    }
                }
                Text(event.previousPath.map { "\($0) → \(event.path)" } ?? event.path)
                    .font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let note = event.notes.first {
                    Text(note).font(.caption).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
            Spacer()
            Text(event.observedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                .help("When FileGuard observed the change (not necessarily when it happened)")
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch event.kind {
        case .created: "plus.circle"
        case .modified: "pencil.circle"
        case .metadataChanged: "info.circle"
        case .renamed: "character.cursor.ibeam"
        case .moved: "arrow.right.circle"
        case .replaced: "arrow.triangle.2.circlepath"
        case .hardLinkCreated: "link"
        case .removed: "minus.circle"
        case .movedIntoScope: "arrow.down.circle"
        case .transient: "sparkle"
        }
    }
}

struct ConfidenceBadge: View {
    let confidence: Confidence

    var body: some View {
        Text(confidence.displayName)
            .font(.caption2)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.18), in: .capsule)
            .help("How sure FileGuard is about this conclusion")
    }

    private var color: Color {
        switch confidence {
        case .observed: .green
        case .inferredHigh: .blue
        case .inferredLow: .orange
        case .unknown: .gray
        }
    }
}

private struct DemoBanner: View {
    var body: some View {
        Label("Demo mode — all activity shown is simulated, not real file activity.", systemImage: "theatermasks")
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.purple.opacity(0.15))
    }
}

private struct ErrorBanner: View {
    let error: FileGuardError
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Label(error.errorDescription ?? "Something went wrong", systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.medium))
                if let s = error.recoverySuggestion { Text(s).font(.caption) }
            }
            Spacer()
            Button("Dismiss", action: dismiss).buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.15))
    }
}
