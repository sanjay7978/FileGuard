import Charts
import FileGuardCore
import SwiftUI

/// Loads dashboard numbers off the main thread (database actor) and keeps them fresh.
@MainActor
@Observable
final class DashboardModel {
    enum Range: String, CaseIterable, Identifiable {
        case day = "24 Hours", week = "7 Days"
        var id: String { rawValue }
        var seconds: TimeInterval { self == .day ? 86_400 : 7 * 86_400 }
        var bucket: TimeInterval { self == .day ? 3_600 : 86_400 / 4 }
    }

    var range: Range = .day
    private(set) var summary: ActivitySummary?
    private(set) var buckets: [ActivityBucket] = []
    private(set) var loaded = false

    func load(_ db: FileGuardDatabase, now: Date = Date()) async {
        let since = now.addingTimeInterval(-range.seconds)
        async let s = db.summary(since: since)
        async let h = db.activityHistogram(since: since, bucket: range.bucket)
        // Assign only real changes: an unchanged assignment would still re-render the chart (Phase 9).
        let newSummary = try? await s
        let newBuckets = (try? await h) ?? []
        if newSummary != summary { summary = newSummary }
        if newBuckets != buckets { buckets = newBuckets }
        if !loaded { loaded = true }
    }
}

struct DashboardView: View {
    @Environment(AppModel.self) private var app
    @State private var model = DashboardModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StatusHero()
                tiles
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        chart.frame(minWidth: 420)
                        FoldersCard().frame(width: 300)
                    }
                    VStack(spacing: 16) { chart; FoldersCard() }
                }
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        RecentChangesCard().frame(minWidth: 420)
                        VStack(spacing: 16) { IncidentsCard(); GapsCard() }.frame(width: 300)
                    }
                    VStack(spacing: 16) { RecentChangesCard(); IncidentsCard(); GapsCard() }
                }
            }
            .padding(20)
        }
        .task(id: "\(app.dataVersion)-\(model.range.rawValue)") {
            // Debounce: during bursts dataVersion changes rapidly; only the last change triggers a query.
            try? await Task.sleep(for: .milliseconds(model.loaded ? 1000 : 0))
            guard !Task.isCancelled else { return }
            await model.load(app.database)
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
            StatTile(title: "Tracked files", value: model.summary.map { "\($0.presentFiles)" } ?? "—",
                     systemImage: "doc.on.doc", footnote: "Files FileGuard knows exist now")
            StatTile(title: "Changes", value: model.summary.map { "\($0.eventsInWindow)" } ?? "—",
                     systemImage: "waveform.path.ecg", tint: .blue, footnote: "Last \(model.range.rawValue.lowercased())")
            StatTile(title: "Removed from folders", value: model.summary.map { "\($0.removalsInWindow)" } ?? "—",
                     systemImage: "minus.circle", tint: .orange, footnote: "Not necessarily deleted")
            StatTile(title: "Open incidents", value: "\(app.openIncidentCount)",
                     systemImage: "exclamationmark.shield", tint: app.openIncidentCount == 0 ? .green : .orange,
                     footnote: app.openIncidentCount == 0 ? "Nothing needs review" : "Needs your review")
            StatTile(title: "Open gaps", value: "\(app.openGaps.count)",
                     systemImage: "exclamationmark.triangle", tint: app.openGaps.isEmpty ? .green : .orange,
                     footnote: app.openGaps.isEmpty ? "Coverage is complete" : "Coverage is reduced now")
        }
    }

    private var chart: some View {
        @Bindable var model = model
        return Card("Activity", systemImage: "chart.bar.xaxis") {
            Picker("Range", selection: $model.range) {
                ForEach(DashboardModel.Range.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 180)
        } content: {
            if !model.loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else if model.buckets.isEmpty {
                ContentUnavailableView("No changes in this period", systemImage: "chart.bar",
                                       description: Text(app.folders.isEmpty ? "Add a folder to start recording changes." : "Changes in monitored folders will appear here."))
                    .frame(minHeight: 180)
            } else {
                Chart(model.buckets) { b in
                    BarMark(x: .value("Time", b.start, unit: model.range == .day ? .hour : .day),
                            y: .value("Changes", b.count))
                        .foregroundStyle(by: .value("Kind", b.kind.chartGroup))
                }
                .chartForegroundStyleScale(["Added": Color.green, "Changed": Color.blue, "Renamed / moved": Color.purple,
                                            "Removed": Color.orange, "Other": Color.gray])
                .chartLegend(position: .bottom, alignment: .leading)
                .frame(minHeight: 180)
                .accessibilityLabel("Activity chart: \(model.buckets.reduce(0) { $0 + $1.count }) changes in the last \(model.range.rawValue.lowercased())")
                if app.isDemo { HStack { DemoBadge(); Text("Simulated activity").font(.caption).foregroundStyle(.secondary) } }
            }
        }
    }
}

private struct StatusHero: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: app.status.symbolName)
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(app.status.tint)
                .symbolEffect(.pulse, isActive: app.status == .starting)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.status.title).font(.title2.weight(.semibold))
                Text(subtitle).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            HStack(spacing: 8) {
                Button("Find a File…", systemImage: "magnifyingglass") { app.find() }
                Button(app.status.isPaused ? "Resume" : "Pause", systemImage: app.status.isPaused ? "play.fill" : "pause.fill") {
                    Task { await app.togglePause() }
                }
                .disabled(!app.canTogglePause)
                Button("Add Folder…", systemImage: "folder.badge.plus") {
                    Task { if let url = await FolderPicker.choose() { await app.addFolder(url) } }
                }
                .buttonStyle(.borderedProminent)
                .disabled(app.isDemo)
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(app.status.tint.opacity(0.08), in: .rect(cornerRadius: 14))
    }

    private var subtitle: String {
        switch app.status {
        case .notConfigured: "Choose a folder to start. FileGuard records names and changes — never file contents."
        case .paused: "Nothing is being recorded. Resume when you're ready."
        default: "\(app.totalEventCount) change\(app.totalEventCount == 1 ? "" : "s") recorded · \(app.folders.count) folder\(app.folders.count == 1 ? "" : "s")"
        }
    }
}

private struct FoldersCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Card("Monitored Folders", systemImage: "folder") {
            Button("Manage") { app.selection = .folders }.buttonStyle(.link)
        } content: {
            if app.folders.isEmpty {
                Text("No folders yet. FileGuard only watches folders you choose.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(app.folders) { f in
                HStack(spacing: 8) {
                    Image(systemName: f.state.symbol).foregroundStyle(f.state.tint).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Text(f.folder.displayName).fontWeight(.medium).lineLimit(1)
                            if f.folder.origin == .demo { DemoBadge() }
                        }
                        Text(f.state.isUnavailable ? f.state.title : "\(f.trackedItemCount) items · \(f.state.title)")
                            .font(.caption).foregroundStyle(f.state.isUnavailable ? .orange : .secondary).lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct RecentChangesCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Card("Recent Changes", systemImage: "clock.arrow.circlepath") {
            Button("Show All") { app.selection = .activity }.buttonStyle(.link)
        } content: {
            if app.recentEvents.isEmpty {
                Text(app.folders.isEmpty ? "Changes will appear here once you add a folder." : "No changes observed yet.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(app.recentEvents.prefix(8)) { e in
                Button { Task { await app.inspect(e) } } label: { EventRowCompact(event: e) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows this file's history")
                if e.id != app.recentEvents.prefix(8).last?.id { Divider() }
            }
        }
    }
}

struct EventRowCompact: View {
    let event: FileEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: event.kind.symbol).foregroundStyle(event.kind.tint).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Fmt.name(event.path)).fontWeight(.medium).lineLimit(1)
                    if event.origin == .demo { DemoBadge() }
                }
                Text(description).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            ConfidenceBadge(confidence: event.confidence, compact: true)
            Text(Fmt.ago(event.observedAt)).font(.caption).foregroundStyle(.secondary).frame(minWidth: 60, alignment: .trailing)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var description: String {
        if let p = event.previousPath { return "\(event.kind.displayName) from \(p)" }
        return "\(event.kind.displayName) in \(Fmt.parent(event.path))"
    }
}

private struct IncidentsCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let open = app.incidents.filter { $0.status == .open }
        Card("Incidents", systemImage: "exclamationmark.shield") {
            Button("Review") { app.selection = .incidents }.buttonStyle(.link)
        } content: {
            if open.isEmpty {
                Label("No open incidents", systemImage: "checkmark.shield").foregroundStyle(.green).font(.callout)
                Text("Alerts open when many files are removed, changed or renamed at once, important locations change, activity is unusually high, or a folder becomes unavailable.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(open.prefix(3)) { i in
                Button { app.showIncident(i.id) } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: i.severity.symbol).foregroundStyle(i.severity.tint).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(i.title).font(.callout.weight(.medium)).lineLimit(2)
                                if i.isDemo { DemoBadge() }
                            }
                            Text(Fmt.ago(i.openedAt)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            if open.count > 3 { Text("\(open.count - 3) more").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

private struct GapsCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Card("Monitoring Gaps", systemImage: "exclamationmark.triangle") {
            EmptyView()
        } content: {
            if app.gaps.isEmpty {
                Label("No gaps recorded", systemImage: "checkmark.circle").foregroundStyle(.green).font(.callout)
            }
            ForEach(app.gaps.prefix(4)) { GapRow(gap: $0) }
            if app.gaps.count > 4 {
                Text("\(app.gaps.count - 4) more in Folders").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct GapRow: View {
    @Environment(AppModel.self) private var app
    let gap: MonitoringGap

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(gap.reason.displayName).font(.callout.weight(.medium))
                if gap.startedAt != nil && gap.endedAt == nil && gap.reason != .inaccessibleItems {
                    Text("ONGOING").font(.caption2.bold()).foregroundStyle(.orange)
                }
                Spacer()
                Text(Fmt.ago(gap.detectedAt)).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(app.folderName(gap.folderID)) — \(gap.detail)").font(.caption).foregroundStyle(.secondary)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
