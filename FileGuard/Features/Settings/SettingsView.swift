import FileGuardCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            AlertSettings().tabItem { Label("Alerts", systemImage: "exclamationmark.shield") }
            HistorySettings().tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
            VersionsSettings().tabItem { Label("Versions", systemImage: "square.stack.3d.up") }
            PrivacySettings().tabItem { Label("Privacy", systemImage: "hand.raised") }
            AdvancedSettings().tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 560, height: 620)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    @State private var showCount = true

    var body: some View {
        Form {
            Section("Monitoring") {
                LabeledContent("Status") {
                    Label(app.status.title, systemImage: app.status.symbolName).foregroundStyle(app.status.tint)
                }
                Button(app.status.isPaused ? "Resume Monitoring" : "Pause Monitoring") { Task { await app.togglePause() } }
                    .disabled(!app.canTogglePause)
                LabeledContent("Folders", value: "\(app.folders.count)")
            }
            Section("Menu Bar") {
                Toggle("Show recent activity count", isOn: $showCount)
                    .onChange(of: showCount) { _, v in app.environment.settings.showActivityCountInMenuBar = v }
            }
            LoginItemSection()
        }
        .formStyle(.grouped)
        .onAppear { showCount = app.environment.settings.showActivityCountInMenuBar }
    }
}

private struct HistorySettings: View {
    @Environment(AppModel.self) private var app
    @State private var retentionDays = SettingsStore.defaultRetentionDays
    @State private var maxMB = SettingsStore.defaultMaxDatabaseMegabytes
    @State private var stats: DatabaseStatistics?
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section {
                Picker("Keep history for", selection: $retentionDays) {
                    ForEach([7, 30, 90, 180, 365, 730], id: \.self) { Text(label(days: $0)).tag($0) }
                    if ![7, 30, 90, 180, 365, 730].contains(retentionDays) { Text(label(days: retentionDays)).tag(retentionDays) }
                }
                .onChange(of: retentionDays) { _, v in app.environment.settings.historyRetentionDays = v }
                Stepper(value: $maxMB, in: SettingsStore.databaseSizeRange, step: 50) {
                    LabeledContent("Maximum size", value: "\(maxMB) MB")
                }
                .onChange(of: maxMB) { _, v in app.environment.settings.maxDatabaseMegabytes = v }
            } header: {
                Text("Retention")
            } footer: {
                Text("Older changes are removed automatically about once an hour. Files that still exist are never forgotten.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Stored") {
                if let s = stats {
                    LabeledContent("Changes", value: "\(s.events)")
                    LabeledContent("Files known", value: "\(s.records) (\(s.presentRecords) present)")
                    LabeledContent("Monitoring gaps", value: "\(s.gaps)")
                    LabeledContent("Size on disk", value: Fmt.bytes(s.bytes))
                    if s.pendingWrites > 0 {
                        LabeledContent("Waiting to be saved", value: "\(s.pendingWrites)").foregroundStyle(.orange)
                    }
                } else {
                    ProgressView()
                }
            }
            Section {
                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Clear all recorded history?", isPresented: $confirmClear) {
                        Button("Clear History", role: .destructive) {
                            Task { await app.clearHistory(); stats = try? await app.database.statistics() }
                        }
                    } message: {
                        Text("This permanently deletes FileGuard's records — changes, file histories, gaps, incidents and developer sessions. Monitoring continues, so FileGuard keeps its current list of files in monitored folders (removed when you stop monitoring a folder). Stored versions are deleted separately in Settings › Versions. Your files are not touched.")
                    }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            retentionDays = app.environment.settings.historyRetentionDays
            maxMB = app.environment.settings.maxDatabaseMegabytes
        }
        .task(id: app.dataVersion) { stats = try? await app.database.statistics() }
    }

    private func label(days: Int) -> String {
        switch days {
        case 7: "1 week"
        case 30: "1 month"
        case 365: "1 year"
        case 730: "2 years"
        default: "\(days) days"
        }
    }
}

private struct PrivacySettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section("What FileGuard records") {
                Label("File and folder names, locations, sizes and change times", systemImage: "checkmark.circle").foregroundStyle(.green)
                Label("Only inside folders you chose", systemImage: "checkmark.circle").foregroundStyle(.green)
                if app.versioningSettings.enabledFolders.isEmpty {
                    Label("Never file contents", systemImage: "xmark.circle").foregroundStyle(.secondary)
                } else {
                    Label("File contents only for the \(app.versioningSettings.enabledFolders.count) folder(s) you turned Versions on for — kept on this Mac", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
                Label("Never sent anywhere — FileGuard has no network access", systemImage: "xmark.circle").foregroundStyle(.secondary)
            }
            Section("Where it's stored") {
                LabeledContent("Data folder") {
                    Text(app.environment.configuration.dataDirectory.path)
                        .font(.caption.monospaced()).textSelection(.enabled).lineLimit(3)
                }
                Text("Readable only by your user account.").font(.caption).foregroundStyle(.secondary)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([app.environment.configuration.dataDirectory])
                }
                .disabled(app.isDemo)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AdvancedSettings: View {
    @Environment(AppModel.self) private var app
    @State private var integrity: String?
    @State private var maintenance: String?
    @State private var busy = false

    var body: some View {
        Form {
            Section("Database") {
                HStack {
                    Button("Check Integrity") { run {
                        let problems = try await app.database.integrityProblems()
                        integrity = problems.isEmpty ? "No problems found." : problems.prefix(5).joined(separator: "\n")
                    } }
                    if let integrity { Text(integrity).font(.caption).foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Apply Retention Now") { run {
                        let r = try await app.database.applyRetention(app.environment.settings.retentionPolicy)
                        try await app.database.maintenance()
                        maintenance = "Removed \(r.eventsDeleted + r.eventsDeletedForSize) old change(s); \(Fmt.bytes(r.bytesAfter)) used."
                    } }
                    if let maintenance { Text(maintenance).font(.caption).foregroundStyle(.secondary) }
                }
                if busy { ProgressView().controlSize(.small) }
            }
            Section("About") {
                LabeledContent("Version", value: Self.versionString)
                LabeledContent("Mode", value: app.isDemo ? "Demo (simulated data, not saved)" : "Live")
                LabeledContent("Schema") { Text("SQLite, zero third-party dependencies").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .disabled(busy)
    }

    static var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let v = info["CFBundleShortVersionString"] as? String ?? "development"
        return (info["FGReleaseChannel"] as? String).map { "\(v) (\($0))" } ?? v
    }

    private func run(_ work: @escaping () async throws -> Void) {
        busy = true
        Task {
            do { try await work() } catch { app.lastError = .storageFailure(underlying: String(describing: error)) }
            busy = false
        }
    }
}

/// Open at login: explicit user control through SMAppService (no helper or background service).
private struct LoginItemSection: View {
    @Environment(AppModel.self) private var app
    @State private var state = LaunchAtLogin.state
    @State private var error: String?

    var body: some View {
        Section {
            Toggle("Open FileGuard at login", isOn: Binding(
                get: { state == .on || state == .needsApproval },
                set: { on in
                    error = LaunchAtLogin.set(on)
                    state = LaunchAtLogin.state
                }))
                .disabled(app.isDemo)
            if state == .needsApproval {
                HStack {
                    Text("macOS needs your approval in System Settings › General › Login Items.").font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Open Login Items…") { LaunchAtLogin.openLoginItemsSettings() }
                }
            }
            if case .unavailable(let why) = state { Text(why).font(.caption).foregroundStyle(.secondary) }
            if let error { Text("Couldn't change it: \(error)").font(.caption).foregroundStyle(.red) }
        } header: {
            Text("Startup")
        } footer: {
            Text("Off unless you turn it on. FileGuard opens as a normal app in the menu bar; it installs no background service. You can also remove it in System Settings › General › Login Items.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { state = LaunchAtLogin.state }
    }
}
