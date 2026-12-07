import AppKit
import Charts
import FileGuardCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class DeveloperModel {
    private(set) var sessions: [DeveloperSession] = []
    private(set) var report: SessionReport?
    private(set) var loadingReport = false

    func loadSessions(_ app: AppModel) async {
        sessions = (try? await app.environment.sessions.sessions()) ?? []
    }

    func loadReport(_ app: AppModel, id: Int64?) async {
        guard let id else { report = nil; return }
        if report?.session.id != id { loadingReport = true }
        report = try? await app.environment.sessions.report(id, folderNames: app.folderNames)
        loadingReport = false
    }
}

struct DeveloperSessionsView: View {
    @Environment(AppModel.self) private var app
    @State private var model = DeveloperModel()
    @State private var showStart = false
    @State private var confirmDelete: DeveloperSession?
    @State private var stopping = false

    var body: some View {
        @Bindable var app = app
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $app.selectedSessionID) {
                    if let a = app.activeSession {
                        Section("Running") {
                            ActiveSessionRow(session: a, stopping: stopping) { stop() }.tag(a.id)
                        }
                    }
                    Section("Sessions") {
                        let past = model.sessions.filter { !$0.isActive }
                        if past.isEmpty { Text("No finished sessions yet.").foregroundStyle(.secondary) }
                        ForEach(past) { s in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.name).fontWeight(.medium).lineLimit(1)
                                Text("\(s.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(Fmt.duration(s.startedAt, s.endedAt ?? Date()))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(s.id)
                            .contextMenu { Button("Delete Session…", role: .destructive) { confirmDelete = s } }
                        }
                    }
                }
                Divider()
                Button {
                    showStart = true
                } label: {
                    Label("Start Session…", systemImage: "record.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(10)
                .disabled(app.activeSession != nil || app.folders.isEmpty)
                .help(app.activeSession != nil ? "Stop the running session first." : app.folders.isEmpty ? "Add a monitored folder first." : "Start a named session")
            }
            .frame(minWidth: 230, idealWidth: 270, maxWidth: 360)

            Group {
                if let r = model.report, r.session.id == app.selectedSessionID {
                    SessionReportView(report: r)
                } else if model.loadingReport {
                    ProgressView("Building report…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("Developer sessions", systemImage: "hammer")
                    } description: {
                        Text("Start a named session before a build, a refactor or a run of an AI coding agent. When you stop it, FileGuard reports every file it observed being created, changed, moved or removed in the chosen folders — and, if you ask, compares Git status from the start and the end (read-only).")
                            .frame(maxWidth: 520)
                    }
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: app.sessionsVersion) { await model.loadSessions(app) }
        .task(id: "\(app.selectedSessionID ?? -1)|\(app.sessionsVersion)|\(app.activeSession?.id == app.selectedSessionID ? app.dataVersion : 0)") {
            try? await Task.sleep(for: .milliseconds(250))   // debounce live updates
            await model.loadReport(app, id: app.selectedSessionID)
        }
        .sheet(isPresented: $showStart) { StartSessionSheet() }
        .confirmationDialog("Delete the session “\(confirmDelete?.name ?? "")”?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { s in
            Button("Delete Session", role: .destructive) { Task { await app.deleteSession(s.id) } }
        } message: { _ in
            Text("Only the session and its report are removed. The recorded file history stays, and your files are not touched.")
        }
    }

    private func stop() {
        stopping = true
        Task { await app.stopActiveSession(); stopping = false }
    }
}

private struct ActiveSessionRow: View {
    let session: DeveloperSession
    let stopping: Bool
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "record.circle.fill").foregroundStyle(.red).symbolEffect(.pulse)
                Text(session.name).fontWeight(.semibold).lineLimit(1)
            }
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text("Running for \(Fmt.duration(session.startedAt, ctx.date))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Button(stopping ? "Stopping…" : "Stop Session", systemImage: "stop.fill", action: stop)
                .disabled(stopping)
                .help("Stops the session and builds its report (waits a moment for the last changes to arrive)")
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Start sheet

private struct StartSessionSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var chosen: Set<MonitoredFolder.ID> = []
    @State private var compareGit = false
    @State private var starting = false

    private var gitAvailable: Bool { app.environment.sessions.gitAvailable }

    private var gitExplanation: String {
        if app.isDemo { return "Not available in demo mode: demo folders aren't real folders, so there is no repository to read." }
        if !gitAvailable { return "Unavailable: no Git installation was found. Install the Xcode Command Line Tools (or Homebrew Git) to use this. FileGuard does not use /usr/bin/git, which can't run inside the App Sandbox." }
        return "Runs “git status” in repositories in these folders (the folder itself or one level down), with options that stop Git from writing or running repository programs. Repositories containing cloud placeholders are skipped so nothing is downloaded."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Start a Developer Session").font(.title2.weight(.semibold))
            TextField("Session name (for example “Refactor login with an agent”)", text: $name).textFieldStyle(.roundedBorder)
            Text("Folders").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(app.folders) { f in
                        Toggle(isOn: Binding(get: { chosen.contains(f.folder.id) },
                                             set: { if $0 { chosen.insert(f.folder.id) } else { chosen.remove(f.folder.id) } })) {
                            HStack(spacing: 4) {
                                Text(f.folder.displayName)
                                if f.folder.origin == .demo { DemoBadge() }
                                if f.state.isUnavailable { Text("unavailable").font(.caption).foregroundStyle(.orange) }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            Toggle("Compare Git status at start and stop (read-only)", isOn: $compareGit)
                .disabled(!gitAvailable || app.isDemo)
            Text(gitExplanation)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(4)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            Text("FileGuard records which files changed, not which app changed them. The report won't name an agent or tool as the cause.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(starting ? "Starting…" : "Start Session") {
                    starting = true
                    Task {
                        if await app.startSession(name: name, folderIDs: Array(chosen), compareGit: compareGit && gitAvailable) { dismiss() }
                        starting = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || starting)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if chosen.isEmpty { chosen = Set(app.folders.filter { !$0.state.isUnavailable }.map(\.folder.id)) }
        }
    }
}

// MARK: - Report

struct SessionReportView: View {
    @Environment(AppModel.self) private var app
    let report: SessionReport
    @State private var outcomeFilter: SessionFileChange.Outcome?
    @State private var renaming = false
    @State private var newName = ""
    @State private var exportError: String?

    private var shownChanges: [SessionFileChange] {
        report.changes.filter { outcomeFilter == nil || $0.outcome == outcomeFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if report.session.folderIDs.contains(MockMonitoringService.demoFolder.id) {
                    Banner(style: .demo, title: "Demo data", message: "This session covers the demo folder. Its changes are simulated, not real activity.")
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                    StatTile(title: "Created", value: "\(report.count(.created))", systemImage: "plus.circle", tint: .green,
                             footnote: "new files")
                    StatTile(title: "Modified", value: "\(report.count(.modified))", systemImage: "pencil.circle", tint: .blue,
                             footnote: "contents changed")
                    StatTile(title: "Moved / renamed", value: "\(report.count(.moved))", systemImage: "arrow.right.circle", tint: .purple,
                             footnote: "new name or place")
                    StatTile(title: "Removed", value: "\(report.count(.removed))", systemImage: "minus.circle", tint: .orange,
                             footnote: "left the folder")
                    StatTile(title: "Temporary", value: "\(report.count(.temporary))", systemImage: "sparkle", tint: .gray,
                             footnote: "created and removed")
                }
                Card("About this report", systemImage: "info.circle") {
                    ForEach(report.statements, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
                }
                timeline
                changes
                if !report.untrackedChanged.isEmpty {
                    Card("Untracked files changed during the session", systemImage: "questionmark.folder") {
                        Text("Git reported these as untracked at the end of the session, and FileGuard observed them change during it.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(report.untrackedChanged, id: \.self) { Text($0).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle) }
                    }
                }
                ForEach(Array(report.git.enumerated()), id: \.offset) { _, g in GitComparisonCard(comparison: g, folderName: app.folderNames[g.folderID] ?? "Folder") }
                if !report.gaps.isEmpty {
                    Card("Monitoring gaps during the session", systemImage: "exclamationmark.triangle") {
                        ForEach(report.gaps) { GapRow(gap: $0) }
                    }
                }
            }
            .padding(20)
        }
        .alert("Export failed", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("OK") {}
        } message: { Text(exportError ?? "") }
        .alert("Rename session", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { Task { await app.renameSession(report.session.id, to: newName, note: report.session.note) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(report.session.name).font(.title2.weight(.semibold))
                    if report.session.isActive {
                        Text("RUNNING").font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.red.opacity(0.15), in: .capsule).foregroundStyle(.red)
                    }
                }
                Text("\(report.session.startedAt.formatted(date: .abbreviated, time: .standard)) – \(report.session.endedAt?.formatted(date: .omitted, time: .standard) ?? "now") · \(Fmt.duration(report.session.startedAt, report.windowEnd))")
                    .foregroundStyle(.secondary)
                Text(report.session.folderIDs.map { app.folderNames[$0] ?? "Removed folder" }.joined(separator: ", "))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Export as Markdown…") { export(.markdown) }
                Button("Export as JSON…") { export(.json) }
                Divider()
                Button("Rename…") { newName = report.session.name; renaming = true }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .fixedSize()
        }
    }

    @ViewBuilder private var timeline: some View {
        Card("Activity timeline", systemImage: "chart.bar") {
            Text("events per \(Int(report.bucketSeconds / 60)) min").font(.caption).foregroundStyle(.secondary)
        } content: {
            if report.timeline.isEmpty {
                Text("No events were stored during this session.").foregroundStyle(.secondary)
            } else {
                Chart(report.timeline, id: \.start) { b in
                    BarMark(x: .value("Time", b.start), y: .value("Events", b.count)).foregroundStyle(Color.accentColor)
                }
                .chartXScale(domain: report.session.startedAt...max(report.windowEnd, report.session.startedAt.addingTimeInterval(60)))
                .frame(height: 140)
                .accessibilityLabel("Activity timeline: \(report.events.count) events")
            }
        }
    }

    @ViewBuilder private var changes: some View {
        Card("Changed files", systemImage: "doc.on.doc") {
            Picker("Show", selection: $outcomeFilter) {
                Text("All (\(report.changes.count))").tag(SessionFileChange.Outcome?.none)
                ForEach(SessionFileChange.Outcome.allCases, id: \.self) { o in
                    if report.changes.contains(where: { $0.outcome == o }) { Text(o.displayName).tag(Optional(o)) }
                }
            }
            .labelsHidden().fixedSize()
        } content: {
            if shownChanges.isEmpty {
                Text(report.changes.isEmpty ? "FileGuard observed no changes in these folders during the session." : "No changes of this kind.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shownChanges.prefix(2000)) { c in
                        ChangeRow(change: c, folderName: app.folderNames[c.folderID] ?? "Folder")
                        Divider()
                    }
                    if shownChanges.count > 2000 {
                        Text("Showing 2,000 of \(shownChanges.count). Export the report to see all of them.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func export(_ format: SessionReportExporter.Format) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = SessionReportExporter.suggestedFileName(report, format: format)
        panel.allowedContentTypes = [format == .json ? .json : UTType(filenameExtension: "md") ?? .plainText]
        panel.message = "The report lists file paths and changes only — never file contents. It is saved readable by you only."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // Never replace an existing file silently: the save panel already asked the user to confirm replacing.
            try SessionReportExporter.data(report, format: format).write(to: url, options: .atomic)
            // The report lists file paths: readable by the user only.
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            exportError = error.localizedDescription
        }
    }
}

private struct ChangeRow: View {
    @Environment(AppModel.self) private var app
    let change: SessionFileChange
    let folderName: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Fmt.name(change.path)).fontWeight(.medium).lineLimit(1)
                    if change.isDirectory { Text("folder").font(.caption2).foregroundStyle(.secondary) }
                    if let g = change.gitState {
                        Text("Git: \(g.displayName)").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.secondary.opacity(0.12), in: .capsule)
                    } else if change.gitReportedNothing {
                        Text("Git: not reported").font(.caption2).foregroundStyle(.secondary)
                            .help("Git didn't list this file at the end: it may be ignored, unchanged in content, or already committed.")
                    }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            ConfidenceBadge(confidence: change.weakestConfidence, compact: true)
            Text(change.lastObservedAt.formatted(date: .omitted, time: .shortened)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.vertical, 5)
        .frame(height: 40)
        .contentShape(.rect)
        .onTapGesture(count: 2) { inspect() }
        .contextMenu { Button("Show History") { inspect() } }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(change.outcome.displayName): \(change.path)")
    }

    private var detail: String {
        var d = "\(change.outcome.displayName) · \(folderName) › \(change.path)"
        if let o = change.originalPath { d += " (was \(o))" }
        if change.contentChanged && change.outcome == .moved { d += " · also edited" }
        if change.eventCount > 1 { d += " · \(change.eventCount) events" }
        return d
    }

    private var symbol: String {
        switch change.outcome {
        case .created: "plus.circle.fill"
        case .modified: "pencil.circle.fill"
        case .moved: "arrow.right.circle.fill"
        case .removed: "minus.circle.fill"
        case .temporary: "sparkle"
        case .attributesOnly: "info.circle.fill"
        case .cloudState: "icloud"
        }
    }

    private var tint: Color {
        switch change.outcome {
        case .created: .green
        case .modified, .attributesOnly: .blue
        case .moved: .purple
        case .removed: .orange
        case .temporary: .gray
        case .cloudState: .teal
        }
    }

    private func inspect() {
        Task {
            if let id = try? await app.database.recordID(forEvent: change.lastEventID) { app.inspect(recordID: id) }
        }
    }
}

private struct GitComparisonCard: View {
    let comparison: GitRepoComparison
    let folderName: String

    var body: some View {
        Card("Git: \(folderName)\(comparison.repoPath.isEmpty ? "" : "/" + comparison.repoPath)", systemImage: "arrow.triangle.branch") {
            Text("read-only").font(.caption).foregroundStyle(.secondary)
        } content: {
            if let why = comparison.unavailableReason {
                Label(why, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow { Text("Branch").foregroundStyle(.secondary); Text("\(comparison.branchAtStart ?? "none/detached") → \(comparison.branchAtEnd ?? "none/detached")") }
                    GridRow {
                        Text("HEAD").foregroundStyle(.secondary)
                        Text("\(short(comparison.headAtStart)) → \(short(comparison.headAtEnd))"
                             + (comparison.commitsDuringSession.map { " · \($0) new commit\($0 == 1 ? "" : "s")" } ?? (comparison.headChanged ? " · commit count unknown" : "")))
                            .monospaced()
                    }
                    GridRow { Text("Newly changed").foregroundStyle(.secondary); Text("\(comparison.newlyChanged.count)") }
                    GridRow { Text("Already changed at start").foregroundStyle(.secondary); Text("\(comparison.preExisting.count)") }
                    GridRow { Text("No longer changed").foregroundStyle(.secondary); Text("\(comparison.noLongerChanged.count)") }
                }
                .font(.callout)
                if !comparison.preExisting.isEmpty {
                    Text("Files already changed when the session started are listed by Git again at the end; that alone doesn't mean they were touched during the session.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !comparison.notObserved.isEmpty {
                    DisclosureGroup("Reported by Git but not observed by FileGuard (\(comparison.notObserved.count))") {
                        Text("Changed before monitoring started, during a monitoring gap, or only in Git's index (for example, staged).")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(comparison.notObserved, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                }
            }
        }
    }

    private func short(_ h: String?) -> String { h.map { String($0.prefix(8)) } ?? "none" }
}
