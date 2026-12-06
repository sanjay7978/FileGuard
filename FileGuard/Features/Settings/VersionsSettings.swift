import FileGuardCore
import SwiftUI

/// Opt-in versioning (ADR-0014). Off for every folder until the user turns it on and confirms.
struct VersionsSettings: View {
    @Environment(AppModel.self) private var app
    @State private var pendingEnable: MonitoredFolder?
    @State private var confirmDeleteAll = false
    @State private var usage: (bytes: Int64, versions: Int) = (0, 0)
    @State private var patternsText = ""

    private var settings: VersioningSettings { app.versioningSettings }

    var body: some View {
        Form {
            Section {
                Text("FileGuard can keep copies of files in the folders you choose, so an earlier version can be restored. It copies a file after each change it sees — it can't capture what a file looked like before FileGuard first saw it, and very quick successive saves may be stored as one.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Folders") {
                if app.folders.isEmpty { Text("Add a monitored folder first.").foregroundStyle(.secondary) }
                ForEach(app.folders, id: \.folder.id) { status in
                    Toggle(isOn: Binding(
                        get: { settings.isEnabled(status.folder.id) },
                        set: { on in
                            if on { pendingEnable = status.folder } else { Task { await set(status.folder.id, enabled: false) } }
                        })) {
                        Text(status.folder.displayName)
                    }
                    .disabled(app.isDemo)
                }
            }
            Section("Limits") {
                Picker("Storage limit", selection: binding(\.quotaBytes)) {
                    ForEach([Int64(512), 1024, 2048, 5120, 10240], id: \.self) { mb in
                        Text(ByteCountFormatter.string(fromByteCount: mb * 1_048_576, countStyle: .file)).tag(mb * 1_048_576)
                    }
                }
                Picker("Keep versions for", selection: binding(\.retentionDays)) {
                    ForEach([7, 14, 30, 90, 365], id: \.self) { Text("\($0) days").tag($0) }
                }
                Picker("Skip files larger than", selection: binding(\.maxFileBytes)) {
                    ForEach([Int64(10), 50, 100, 500], id: \.self) { mb in Text("\(mb) MB").tag(mb * 1_048_576) }
                }
                LabeledContent("In use") {
                    Text("\(ByteCountFormatter.string(fromByteCount: usage.bytes, countStyle: .file)) · \(usage.versions) versions")
                }
                Text("When the limit is reached, the oldest versions are removed first.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Never copy (secrets and keys)") {
                TextEditor(text: $patternsText)
                    .font(.caption.monospaced())
                    .frame(height: 70)
                    .accessibilityLabel("Sensitive file patterns, one per line")
                HStack {
                    Text("One per line: a name (*.pem, .env) or a path in the folder (Private/, Taxes/*.pdf)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Save Patterns") {
                        var s = settings
                        s.sensitivePatterns = patternsText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        Task { await app.updateVersioningSettings(s) }
                    }
                }
            }
            Section {
                Button("Delete All Versions…", role: .destructive) { confirmDeleteAll = true }
                    .disabled(usage.versions == 0)
            }
        }
        .formStyle(.grouped)
        .task(id: app.versioningSettings) {
            patternsText = settings.sensitivePatterns.joined(separator: "\n")
            usage = await app.environment.versions.usage()
        }
        .alert("Keep copies of files in “\(pendingEnable?.displayName ?? "")”?", isPresented: Binding(
            get: { pendingEnable != nil }, set: { if !$0 { pendingEnable = nil } })) {
            Button("Turn On Versions") {
                if let f = pendingEnable { Task { await set(f.id, enabled: true) } }
                pendingEnable = nil
            }
            Button("Cancel", role: .cancel) { pendingEnable = nil }
        } message: {
            Text("FileGuard will copy the contents of files in this folder into its own data folder on this Mac after each change (up to the storage limit). Files matching the “Never copy” list, cloud placeholders and very large files are skipped. Nothing is ever uploaded.")
        }
        .alert("Delete all stored versions?", isPresented: $confirmDeleteAll) {
            Button("Delete Versions", role: .destructive) {
                Task {
                    await app.environment.versions.deleteAll()
                    usage = await app.environment.versions.usage()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes FileGuard's own copies only. Your files are not touched. This can't be undone.")
        }
    }

    private func set(_ id: MonitoredFolder.ID, enabled: Bool) async {
        var s = settings
        if enabled { s.enabledFolders.insert(id.uuidString) } else { s.enabledFolders.remove(id.uuidString) }
        await app.updateVersioningSettings(s)
    }

    private func binding<T>(_ key: WritableKeyPath<VersioningSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: key] }, set: { v in
            var s = settings
            s[keyPath: key] = v
            Task { await app.updateVersioningSettings(s) }
        })
    }
}
