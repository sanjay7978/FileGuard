import FileGuardCore
import SwiftUI

@MainActor
@Observable
final class SearchModel {
    enum Seen: String, CaseIterable, Identifiable {
        case any = "Any time", day = "Last 24 hours", week = "Last 7 days", month = "Last 30 days"
        var id: String { rawValue }
        func from(_ now: Date) -> Date? {
            switch self {
            case .any: nil
            case .day: now.addingTimeInterval(-86_400)
            case .week: now.addingTimeInterval(-7 * 86_400)
            case .month: now.addingTimeInterval(-30 * 86_400)
            }
        }
    }

    var text = ""
    var pathContains = ""
    var fileExtension = ""
    var seen: Seen = .any
    var includeRemoved = true
    var folderID: MonitoredFolder.ID?
    private(set) var results: [FileSearchResult] = []
    /// Description of the last search that ran ("" = none yet).
    private(set) var searchedText = ""
    private(set) var isSearching = false

    var key: String { "\(text)|\(pathContains)|\(fileExtension)|\(seen.rawValue)|\(includeRemoved)|\(folderID?.uuidString ?? "")" }

    func query(now: Date = Date()) -> FileSearchQuery {
        FileSearchQuery(text: text.trimmingCharacters(in: .whitespaces), folderID: folderID, includeRemoved: includeRemoved,
                        pathContains: pathContains.isEmpty ? nil : pathContains,
                        fileExtension: fileExtension.isEmpty ? nil : fileExtension,
                        seenFrom: seen.from(now), limit: 200)
    }

    var hasCriteria: Bool {
        let q = query()
        return !q.text.isEmpty || q.hasNonTextFilters
    }

    func run(_ db: FileGuardDatabase) async {
        guard hasCriteria else { results = []; searchedText = ""; return }
        isSearching = true
        defer { isSearching = false }
        let q = query()
        let r = (try? await db.searchFiles(q)) ?? []
        guard !Task.isCancelled else { return }
        results = r
        searchedText = [q.text, q.pathContains.map { "in “\($0)”" }, q.fileExtension.map { ".\($0.trimmingCharacters(in: CharacterSet(charactersIn: ".")))" },
                        seen == .any ? nil : seen.rawValue.lowercased()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @State private var model = SearchModel()
    @State private var selection: Int64?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            results.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            if let t = app.pendingSearchText { model.text = t; app.pendingSearchText = nil }
            fieldFocused = true
        }
        .task(id: "\(model.key)#\(app.dataVersion)") {
            try? await Task.sleep(for: .milliseconds(200))   // debounce typing and live updates
            guard !Task.isCancelled else { return }
            await model.run(app.database)
        }
        .onChange(of: selection) { _, id in if let id { app.inspect(recordID: id) } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search by current or former file name", text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .accessibilityLabel("File name")
                if model.isSearching { ProgressView().controlSize(.small) }
                if !model.text.isEmpty {
                    Button { model.text = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(10)
            .background(.background.secondary, in: .rect(cornerRadius: 10))

            HStack(spacing: 8) {
                TextField("In path (current or former)", text: $model.pathContains)
                    .textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                    .accessibilityLabel("Path contains")
                TextField("Extension", text: $model.fileExtension)
                    .textFieldStyle(.roundedBorder).frame(width: 100)
                    .accessibilityLabel("File extension")
                Picker("Seen", selection: $model.seen) {
                    ForEach(SearchModel.Seen.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                .help("Files FileGuard knew about during this period")
                Spacer()
            }
            .controlSize(.small)

            HStack(spacing: 12) {
                Picker("Folder", selection: $model.folderID) {
                    Text("All Folders").tag(MonitoredFolder.ID?.none)
                    ForEach(app.folders) { Text($0.folder.displayName).tag(Optional($0.folder.id)) }
                }
                .fixedSize()
                Toggle("Include files no longer in the folder", isOn: $model.includeRemoved).toggleStyle(.checkbox)
                Spacer()
            }
            .controlSize(.small)
        }
        .padding(16)
    }

    @ViewBuilder
    private var results: some View {
        if model.searchedText.isEmpty {
            ContentUnavailableView {
                Label("Find a file", systemImage: "doc.text.magnifyingglass")
            } description: {
                Text("Type part of a name — even an old one — or search by a path it was in, an extension or a time. FileGuard follows files across renames and moves, so “Assignment” also finds a file now called “DBMS_Final.pdf” if it was once named that.")
            }
        } else if model.results.isEmpty {
            ContentUnavailableView.search(text: model.searchedText)
        } else {
            List(model.results, selection: $selection) { r in
                SearchResultRow(result: r, query: model.searchedText).tag(r.record.id)
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text("\(model.results.count) file\(model.results.count == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 6).background(.bar)
            }
        }
    }
}

struct SearchResultRow: View {
    @Environment(AppModel.self) private var app
    let result: FileSearchResult
    let query: String

    var body: some View {
        let r = result.record
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(r.status == .present ? Color.accentColor : .secondary)
                .frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(r.currentName).font(.headline).lineLimit(1)
                    StatusChip(status: r.status)
                    if r.folderID == MockMonitoringService.demoFolder.id { DemoBadge() }
                }
                Text(r.status == .present ? "\(app.folderName(r.folderID)) › \(r.currentPath)"
                                          : "Last seen at \(app.folderName(r.folderID)) › \(r.currentPath)")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                // Always three lines: rows inserted live by the list keep a uniform height (no overlap).
                let former = result.matchedNames.filter { $0 != r.currentName.searchNormalized }
                if former.isEmpty {
                    Label("Matched its current name", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Label("Previously named \(former.map { "“\($0)”" }.joined(separator: ", "))", systemImage: "clock.arrow.circlepath")
                        .font(.caption).foregroundStyle(.purple).lineLimit(1)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(r.status == .present ? "Last change" : "Removed").font(.caption2).foregroundStyle(.secondary)
                Text(Fmt.ago(r.removedAt ?? r.lastSeenAt)).font(.caption)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows this file's history")
    }

    private var icon: String {
        switch result.record.itemKind {
        case .directory: "folder"
        case .symlink: "link"
        default: result.record.status == .present ? "doc" : "doc.badge.ellipsis"
        }
    }
}

struct StatusChip: View {
    let status: RecordStatus

    var body: some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.15), in: .capsule)
            .foregroundStyle(color)
            .help(help)
    }

    private var title: String {
        switch status {
        case .present: "In folder"
        case .removed: "No longer in folder"
        case .merged: "Became another file"
        }
    }
    private var color: Color { status == .present ? .green : .orange }
    private var help: String {
        switch status {
        case .present: "FileGuard last saw this file at the location shown."
        case .removed: "It left the monitored folder or was deleted. This is not proof the data is gone — check the Trash or your backups."
        case .merged: "A temporary file that became the new version of another file (typical of app saves)."
        }
    }
}
