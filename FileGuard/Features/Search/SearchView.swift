import FileGuardCore
import SwiftUI

@MainActor
@Observable
final class SearchModel {
    var text = ""
    var includeRemoved = true
    var folderID: MonitoredFolder.ID?
    private(set) var results: [FileSearchResult] = []
    private(set) var searchedText = ""
    private(set) var isSearching = false

    var key: String { "\(text)|\(includeRemoved)|\(folderID?.uuidString ?? "")" }

    func run(_ db: FileGuardDatabase) async {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { results = []; searchedText = ""; return }
        isSearching = true
        defer { isSearching = false }
        let r = (try? await db.searchFiles(FileSearchQuery(text: t, folderID: folderID, includeRemoved: includeRemoved, limit: 200))) ?? []
        guard !Task.isCancelled else { return }
        results = r
        searchedText = t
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
                Text("Type part of a name — even an old one. FileGuard follows files across renames and moves, so “Assignment” also finds a file now called “DBMS_Final.pdf” if it was once named that.")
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
