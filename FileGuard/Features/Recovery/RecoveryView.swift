import AppKit
import FileGuardCore
import SwiftUI

@MainActor
@Observable
final class RecoveryModel {
    private(set) var removed: [FileRecord] = []
    private(set) var history: [RecoveryRecord] = []
    private(set) var assessment: RecoveryAssessment?
    private(set) var backupResults: [RecoveryOption]?
    private(set) var searchingBackup = false
    private(set) var assessing = false

    func loadLists(_ db: FileGuardDatabase) async {
        removed = (try? await db.removedRecords(limit: 200)) ?? []
        history = (try? await db.recoveryRecords(limit: 50)) ?? []
    }

    func assess(_ engine: RecoveryEngine, recordID: Int64) async {
        assessing = true
        backupResults = nil
        assessment = await engine.assess(recordID: recordID)
        assessing = false
    }

    func searchBackup(_ engine: RecoveryEngine, folder: URL) async {
        guard let r = assessment?.record else { return }
        searchingBackup = true
        let accessed = folder.startAccessingSecurityScopedResource()
        backupResults = await Task.detached { await engine.searchBackup(for: r, in: folder) }.value
        if accessed { folder.stopAccessingSecurityScopedResource() }
        searchingBackup = false
    }
}

struct RecoveryView: View {
    @Environment(AppModel.self) private var app
    @State private var model = RecoveryModel()
    @State private var filter = ""

    private var shown: [FileRecord] {
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return f.isEmpty ? model.removed : model.removed.filter { $0.currentName.lowercased().contains(f) || $0.currentPath.lowercased().contains(f) }
    }

    var body: some View {
        @Bindable var app = app
        HSplitView {
            VStack(spacing: 0) {
                TextField("Filter files that left their folder", text: $filter).textFieldStyle(.roundedBorder).padding(10)
                List(selection: $app.recoveryRecordID) {
                    Section("Left their folder recently") {
                        if shown.isEmpty {
                            Text(model.removed.isEmpty ? "No files have left a monitored folder." : "No matches.").foregroundStyle(.secondary)
                        }
                        ForEach(shown) { r in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(r.currentName).fontWeight(.medium).lineLimit(1)
                                    if r.folderID == MockMonitoringService.demoFolder.id { DemoBadge() }
                                }
                                Text("\(app.folderName(r.folderID)) › \(r.currentPath) · \(Fmt.ago(r.removedAt ?? r.lastSeenAt))")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .tag(r.id)
                        }
                    }
                    if !model.history.isEmpty {
                        Section("Recovery history") {
                            ForEach(model.history) { h in
                                VStack(alignment: .leading, spacing: 2) {
                                    Label(h.status == "completed" ? "Restored" : "Failed",
                                          systemImage: h.status == "completed" ? "checkmark.circle.fill" : "xmark.octagon")
                                        .foregroundStyle(h.status == "completed" ? .green : .red).font(.caption.weight(.semibold))
                                    Text(h.destination.map { ($0 as NSString).lastPathComponent } ?? "—").font(.caption).lineLimit(1)
                                    Text("\(h.source) · \(Fmt.ago(h.createdAt))\(h.verified ? " · verified" : "")").font(.caption2).foregroundStyle(.secondary)
                                }
                                .selectionDisabled()
                            }
                        }
                    }
                }
                .listStyle(.inset)
                Text("Tip: any file can be opened here from its details panel (Recovery options…).")
                    .font(.caption2).foregroundStyle(.tertiary).padding(8)
            }
            .frame(minWidth: 280, idealWidth: 330)

            Group {
                if app.recoveryRecordID != nil {
                    RecoveryDetail(model: model)
                } else {
                    ContentUnavailableView("Choose a file", systemImage: "arrow.uturn.backward.circle",
                                           description: Text("See where a copy might be — and restore it safely, without overwriting anything."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: app.dataVersion) { await model.loadLists(app.database) }
        .task(id: app.recoveryRecordID) {
            if let id = app.recoveryRecordID { await model.assess(app.makeRecoveryEngine(), recordID: id) }
        }
    }
}

private struct RecoveryDetail: View {
    @Environment(AppModel.self) private var app
    let model: RecoveryModel
    @State private var restoring: RecoveryOption?

    var body: some View {
        ScrollView {
            if let a = model.assessment {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: symbol(a.primary)).font(.system(size: 30)).foregroundStyle(tint(a.primary)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(a.record.currentName).font(.title2.weight(.semibold)).textSelection(.enabled)
                            Text(a.primary.title).font(.headline).foregroundStyle(tint(a.primary))
                            Text(a.explanation).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    ForEach(a.options) { option in OptionRow(option: option, restore: { restoring = option }) }
                    backupSearch(a)
                    Text("FileGuard only restores when you confirm, writes only where you choose, never replaces an existing file, and checks the restored file against its source.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            } else {
                ProgressView("Checking where copies might be…").padding(40)
            }
        }
        .sheet(item: $restoring) { option in
            RestoreSheet(option: option, record: model.assessment!.record) { restoring = nil }
        }
    }

    @ViewBuilder
    private func backupSearch(_ a: RecoveryAssessment) -> some View {
        if a.options.contains(where: { if case .timeMachineGuide = $0.kind { return true }; return false }) {
            Card("Search a backup folder", systemImage: "externaldrive", accessory: {
                Button("Choose Backup Folder…") {
                    Task {
                        if let url = await FolderPicker.choose(message: "Choose a backup folder (for example on a backup drive). FileGuard only looks at names and sizes until you choose to restore.",
                                                               prompt: "Search Here") {
                            await model.searchBackup(app.makeRecoveryEngine(), folder: url)
                        }
                    }
                }
                .disabled(model.searchingBackup)
            }) {
                if model.searchingBackup { ProgressView("Searching…").controlSize(.small) }
                if let results = model.backupResults {
                    if results.isEmpty {
                        Text("No file with a name this file has had was found there.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(results) { r in OptionRow(option: r, restore: { restoring = r }) }
                } else if !model.searchingBackup {
                    Text("FileGuard looks for files with any name this file has had, and ranks them by the same location, then the same size.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func symbol(_ a: RecoveryAvailability) -> String {
        switch a {
        case .existingElsewhere: "checkmark.seal.fill"
        case .fileguardVersion: "clock.arrow.circlepath"
        case .possiblyInTrash: "trash"
        case .backupCopy: "externaldrive.fill"
        case .unknown: "questionmark.circle"
        case .noKnownCopy: "xmark.circle"
        }
    }

    private func tint(_ a: RecoveryAvailability) -> Color {
        switch a {
        case .existingElsewhere, .fileguardVersion, .backupCopy: .green
        case .possiblyInTrash, .unknown: .orange
        case .noKnownCopy: .secondary
        }
    }
}

private struct OptionRow: View {
    @Environment(AppModel.self) private var app
    let option: RecoveryOption
    let restore: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(option.title).font(.callout.weight(.medium)).lineLimit(2)
                    if option.confidence != .unknown { ConfidenceBadge(confidence: option.confidence, compact: true) }
                }
                Text(option.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer()
            action
        }
        .padding(10)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
    }

    private var icon: String {
        switch option.kind {
        case .revealExisting: "folder"
        case .version: "clock.arrow.circlepath"
        case .checkTrash: "trash"
        case .backupFile: "externaldrive"
        case .timeMachineGuide: "clock.arrow.2.circlepath"
        }
    }

    @ViewBuilder
    private var action: some View {
        switch option.kind {
        case .revealExisting(let path):
            Button("Show in Finder") {
                // Verified again at click time: only a path that exists right now is revealed.
                if FileManager.default.fileExists(atPath: path) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        case .version, .backupFile:
            Button("Restore…", action: restore).buttonStyle(.borderedProminent)
        case .checkTrash:
            Button("Open Trash") { SystemPlaces.openTrash() }
        case .timeMachineGuide:
            Button("Open Time Machine") { SystemPlaces.openTimeMachine() }
        }
    }
}

/// Guided recovery places. FileGuard has no access to the Trash or backups; it only opens them for the user.
@MainActor
enum SystemPlaces {
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    static func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: realHome + "/.Trash", isDirectory: true))
    }

    static func openTimeMachine() {
        let tm = URL(fileURLWithPath: "/System/Applications/Time Machine.app")
        NSWorkspace.shared.openApplication(at: tm, configuration: .init())
    }
}

/// Preview → destination → confirm → verified result. Nothing happens until the user presses Restore.
private struct RestoreSheet: View {
    @Environment(AppModel.self) private var app
    let option: RecoveryOption
    let record: FileRecord
    let close: () -> Void

    @State private var destination: URL?
    @State private var name: String = ""
    @State private var plan: RestorePlan?
    @State private var planError: String?
    @State private var working = false
    @State private var result: RestoreResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Restore “\(record.currentName)”").font(.title3.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                GridRow { Text("From").foregroundStyle(.secondary); Text(option.title).lineLimit(2) }
                GridRow { Text("Details").foregroundStyle(.secondary); Text(option.detail).font(.caption).lineLimit(3) }
                GridRow {
                    Text("To").foregroundStyle(.secondary)
                    HStack {
                        Text(destination?.path ?? "Choose a folder…").font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { Task { await chooseDestination() } }
                    }
                }
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("File name", text: $name).textFieldStyle(.roundedBorder).onSubmit { Task { await makePlan() } }
                }
            }
            if let p = plan {
                VStack(alignment: .leading, spacing: 4) {
                    if p.hasConflict {
                        Label("A file named “\(p.requestedName)” already exists there. It will NOT be replaced — the copy will be saved as “\(p.finalName)”.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    } else {
                        Label("Will be saved as “\(p.finalName)”.", systemImage: "doc.badge.plus").font(.callout)
                    }
                    Text("\(ByteCountFormatter.string(fromByteCount: p.size, countStyle: .file)) · SHA-256 \(p.expectedSHA256.prefix(16))… (checked after copying)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let e = planError { Label(e, systemImage: "xmark.octagon").foregroundStyle(.red).font(.callout) }
            if let r = result {
                switch r {
                case .restored(let url, let sha):
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Restored and verified (SHA-256 \(sha.prefix(12))… matches the source).", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                case .failed(let reason):
                    Label(reason, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
                }
            }
            HStack {
                Spacer()
                Button(result == nil ? "Cancel" : "Done", action: close).keyboardShortcut(.cancelAction)
                if result == nil {
                    Button("Restore") { Task { await commit() } }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .disabled(plan == nil || working)
                }
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear { name = record.currentName }
        .onChange(of: name) { _, _ in Task { await makePlan() } }
    }

    private func chooseDestination() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Restore Here"
        panel.message = "Choose where to save the restored copy. FileGuard never replaces an existing file."
        if let f = app.folderStatus(record.folderID)?.folder {
            panel.directoryURL = URL(fileURLWithPath: f.path + "/" + record.currentPath).deletingLastPathComponent()
        }
        guard await panel.begin() == .OK, let url = panel.url else { return }
        destination = url
        await makePlan()
    }

    private func makePlan() async {
        guard let dest = destination else { return }
        planError = nil
        let source: RestorePlan.Source
        switch option.kind {
        case .version(let v): source = .version(v, objectURL: app.environment.versions.objectURL(v.sha256))
        case .backupFile(let url, _, _, _): source = .backup(url)
        default: return
        }
        let accessed = dest.startAccessingSecurityScopedResource()
        defer { if accessed { dest.stopAccessingSecurityScopedResource() } }
        do {
            plan = try await app.makeRecoveryEngine().plan(source, destination: dest, name: name.isEmpty ? record.currentName : name, recordID: record.id)
        } catch {
            plan = nil
            planError = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        }
    }

    private func commit() async {
        guard let p = plan, let dest = destination else { return }
        working = true
        let accessed = dest.startAccessingSecurityScopedResource()
        result = await app.makeRecoveryEngine().restore(p)
        if accessed { dest.stopAccessingSecurityScopedResource() }
        working = false
    }
}
