import FileGuardCore
import SwiftUI

/// Minimal Phase 1 dashboard: status, demo labelling, recent events, honest empty states.
struct DashboardView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isDemo { DemoBanner() }
            if let error = model.startupError ?? model.lastError { ErrorBanner(error: error) }

            StatusHeader(status: model.status, eventCount: model.totalEventCount)
                .padding(20)

            Divider()

            if model.recentEvents.isEmpty {
                emptyState
            } else {
                List(model.recentEvents) { EventRow(event: $0) }
                    .accessibilityLabel("Recent file activity")
            }
        }
        .navigationTitle("FileGuard")
    }

    @ViewBuilder
    private var emptyState: some View {
        if case .notConfigured = model.status {
            ContentUnavailableView {
                Label("No folders monitored yet", systemImage: "folder.badge.questionmark")
            } description: {
                Text("FileGuard only watches folders you choose. Folder selection and live monitoring are coming in the next development phase. Launch with --demo to preview the interface with simulated data.")
            }
        } else {
            ContentUnavailableView("No activity yet", systemImage: "clock",
                                   description: Text("Changes in monitored folders will appear here."))
        }
    }
}

private struct StatusHeader: View {
    let status: MonitoringStatus
    let eventCount: Int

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
            Spacer()
        }
        .accessibilityElement(children: .combine)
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
            }
            Spacer()
            Text(event.observedAt, style: .time).font(.caption).foregroundStyle(.secondary)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(error.errorDescription ?? "Something went wrong", systemImage: "exclamationmark.triangle")
                .font(.callout.weight(.medium))
            if let s = error.recoverySuggestion { Text(s).font(.caption) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.orange.opacity(0.15))
    }
}
