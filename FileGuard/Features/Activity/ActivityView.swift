import FileGuardCore
import SwiftUI

/// Filter state + paginated loading for the Activity screen. Queries run in the database actor.
@MainActor
@Observable
final class ActivityModel {
    enum DateRange: String, CaseIterable, Identifiable {
        case all = "Any Time", hour = "Last Hour", day = "Last 24 Hours", week = "Last 7 Days", month = "Last 30 Days", custom = "Custom…"
        var id: String { rawValue }
        func from(_ now: Date) -> Date? {
            switch self {
            case .all, .custom: nil
            case .hour: now.addingTimeInterval(-3_600)
            case .day: now.addingTimeInterval(-86_400)
            case .week: now.addingTimeInterval(-7 * 86_400)
            case .month: now.addingTimeInterval(-30 * 86_400)
            }
        }
    }

    static let pageSize = 200

    var text = ""
    var kinds: Set<FileEventKind> = []          // empty = all
    var folderID: MonitoredFolder.ID?
    var dateRange: DateRange = .all
    var customFrom = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-7 * 86_400)
    var customTo = Date()
    var uncertainOnly = false

    private(set) var events: [FileEvent] = []
    private(set) var canLoadMore = false
    private(set) var isLoading = false
    private(set) var loadedOnce = false

    var hasFilters: Bool { !text.isEmpty || !kinds.isEmpty || folderID != nil || dateRange != .all || uncertainOnly }

    /// Stable key for `.task(id:)`: any filter change triggers a reload.
    var filterKey: String {
        "\(text)|\(kinds.map(\.rawValue).sorted())|\(folderID?.uuidString ?? "")|\(dateRange.rawValue)|\(customFrom.timeIntervalSince1970)|\(customTo.timeIntervalSince1970)|\(uncertainOnly)"
    }

    func query(limit: Int, offset: Int, now: Date = Date()) -> EventQuery {
        var q = EventQuery(text: text.isEmpty ? nil : text, folderID: folderID, kinds: kinds.isEmpty ? nil : kinds,
                           limit: limit, offset: offset)
        if dateRange == .custom {
            q.from = min(customFrom, customTo)
            q.to = max(customFrom, customTo)
        } else {
            q.from = dateRange.from(now)
        }
        if uncertainOnly { q.confidences = [.inferredLow, .unknown] }
        return q
    }

    /// Reloads from the top, keeping as many rows as were already shown (so live refresh doesn't collapse the list).
    func reload(_ db: FileGuardDatabase) async {
        isLoading = true
        defer { isLoading = false; loadedOnce = true }
        let want = max(Self.pageSize, events.count)
        let rows = (try? await db.events(matching: query(limit: want + 1, offset: 0))) ?? []
        canLoadMore = rows.count > want
        events = Array(rows.prefix(want))
    }

    func loadMore(_ db: FileGuardDatabase) async {
        guard canLoadMore, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let rows = (try? await db.events(matching: query(limit: Self.pageSize + 1, offset: events.count))) ?? []
        canLoadMore = rows.count > Self.pageSize
        events += rows.prefix(Self.pageSize)
    }

    func resetFilters() {
        text = ""; kinds = []; folderID = nil; dateRange = .all; uncertainOnly = false
    }
}

struct ActivityView: View {
    @Environment(AppModel.self) private var app
    @State private var model = ActivityModel()
    @State private var selection: FileEvent.ID?
    @State private var lastFilterKey = ""

    var body: some View {
        VStack(spacing: 0) {
            FilterBar(model: model)
            Divider()
            content
        }
        .searchable(text: $model.text, placement: .toolbar, prompt: "Filter by name or path")
        .task(id: "\(model.filterKey)#\(app.dataVersion)") {
            let filtersChanged = model.filterKey != lastFilterKey
            lastFilterKey = model.filterKey
            // Filter edits respond quickly; live updates during bursts are coalesced.
            try? await Task.sleep(for: .milliseconds(!model.loadedOnce ? 0 : filtersChanged ? 150 : 600))
            guard !Task.isCancelled else { return }
            await model.reload(app.database)
        }
        .onAppear {
            if let f = app.pendingActivityFocus {
                model.resetFilters()
                model.folderID = f.folderID
                model.dateRange = .custom
                model.customFrom = f.from
                model.customTo = f.to
                app.pendingActivityFocus = nil
            }
        }
        .onChange(of: selection) { _, id in
            if let e = model.events.first(where: { $0.id == id }) { Task { await app.inspect(e) } }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.loadedOnce {
            ProgressView("Loading activity…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.events.isEmpty {
            if model.hasFilters {
                ContentUnavailableView {
                    Label("No matching changes", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("Try a different name, type or time range.")
                } actions: {
                    Button("Clear Filters") { model.resetFilters() }
                }
            } else {
                ContentUnavailableView {
                    Label("No activity recorded yet", systemImage: "list.bullet.rectangle")
                } description: {
                    Text(app.folders.isEmpty ? "Add a folder and FileGuard will record changes inside it." : "Changes in your monitored folders will appear here as they happen.")
                } actions: {
                    if app.folders.isEmpty && !app.isDemo {
                        Button("Add Folder…") { Task { if let url = await FolderPicker.choose() { await app.addFolder(url) } } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        } else {
            table
        }
    }

    private var table: some View {
        Table(model.events, selection: $selection) {
            TableColumn("Observed") { e in
                Text(e.observedAt.formatted(date: .abbreviated, time: .standard))
                    .foregroundStyle(.secondary).monospacedDigit()
                    .help("When FileGuard observed the change — not necessarily when it happened")
            }
            .width(min: 170, ideal: 195)
            TableColumn("Change") { e in
                HStack(spacing: 4) {
                    KindLabel(kind: e.kind)
                    if e.origin == .demo { DemoBadge() }
                }
            }
            .width(min: 150, ideal: 200)
            TableColumn("File") { e in
                // One line per row: rows inserted live by NSTableView keep a uniform height (two-line cells were
                // measured inconsistently and overlapped when new changes arrived at the top).
                HStack(spacing: 6) {
                    Text(Fmt.name(e.path)).lineLimit(1).layoutPriority(1)
                    Text(e.previousPath.map { "from \($0)" } ?? Fmt.parent(e.path))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .help(e.previousPath.map { "\($0) → \(e.path)" } ?? e.path)
            }
            .width(min: 200, ideal: 320)
            TableColumn("Folder") { e in Text(app.folderName(e.folderID)).foregroundStyle(.secondary).lineLimit(1) }
                .width(min: 80, ideal: 120)
            TableColumn("Confidence") { e in ConfidenceBadge(confidence: e.confidence, compact: true) }
                .width(min: 80, ideal: 95)
        }
        .contextMenu(forSelectionType: FileEvent.ID.self) { ids in
            if let id = ids.first, let e = model.events.first(where: { $0.id == id }) {
                Button("Investigate File") { Task { await app.inspect(e) } }
                Button("Show in Finder") { reveal(e) }
                    .disabled(e.kind == .removed || e.origin == .demo)
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(e.path, forType: .string)
                }
            }
        } primaryAction: { ids in
            if let id = ids.first, let e = model.events.first(where: { $0.id == id }) { Task { await app.inspect(e) } }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Text("\(model.events.count) change\(model.events.count == 1 ? "" : "s") shown").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.isLoading { ProgressView().controlSize(.small) }
                if model.canLoadMore {
                    Button("Load More") { Task { await model.loadMore(app.database) } }.controlSize(.small)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
        }
    }

    private func reveal(_ e: FileEvent) {
        guard let folder = app.folderStatus(e.folderID)?.folder else { return }
        if !Finder.revealIfPresent(folderPath: folder.path, relativePath: e.path) {
            app.lastError = .folderNotAllowed(displayName: Fmt.name(e.path), reason: "it is no longer at that location. Open its history to see where it was last seen")
        }
    }
}

private struct FilterBar: View {
    @Bindable var model: ActivityModel
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 10) {
            Menu {
                Button("All Changes") { model.kinds = [] }
                Divider()
                ForEach(FileEventKind.allCases, id: \.self) { k in
                    Toggle(isOn: Binding(get: { model.kinds.contains(k) },
                                         set: { on in if on { model.kinds.insert(k) } else { model.kinds.remove(k) } })) {
                        Label(k.displayName, systemImage: k.symbol)
                    }
                }
            } label: {
                Label(model.kinds.isEmpty ? "All Changes" : "\(model.kinds.count) Type\(model.kinds.count == 1 ? "" : "s")",
                      systemImage: "line.3.horizontal.decrease.circle")
            }
            .fixedSize()
            .accessibilityLabel("Change type filter")

            Picker("Folder", selection: $model.folderID) {
                Text("All Folders").tag(MonitoredFolder.ID?.none)
                ForEach(app.folders) { Text($0.folder.displayName).tag(Optional($0.folder.id)) }
            }
            .fixedSize()

            Picker("Time", selection: $model.dateRange) {
                ForEach(ActivityModel.DateRange.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()

            if model.dateRange == .custom {
                DatePicker("From", selection: $model.customFrom).labelsHidden().fixedSize()
                Text("–").foregroundStyle(.secondary)
                DatePicker("To", selection: $model.customTo).labelsHidden().fixedSize()
            }

            Toggle("Uncertain only", isOn: $model.uncertainOnly)
                .toggleStyle(.checkbox)
                .help("Show only low-confidence conclusions")

            Spacer()
            if model.hasFilters { Button("Clear") { model.resetFilters() }.buttonStyle(.link) }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}
