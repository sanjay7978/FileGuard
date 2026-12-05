import FileGuardCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var retentionDays = SettingsStore.defaultRetentionDays
    @State private var showCount = true
    @State private var notifications = true
    @State private var confirmClear = false

    var body: some View {
        Form {
            Section("History") {
                Stepper(value: $retentionDays, in: SettingsStore.retentionRange) {
                    LabeledContent("Keep history for", value: "\(retentionDays) days")
                }
                .onChange(of: retentionDays) { _, v in model.environment.settings.historyRetentionDays = v }

                Button("Clear History…", role: .destructive) { confirmClear = true }
                    .confirmationDialog("Clear all recorded history?", isPresented: $confirmClear) {
                        Button("Clear History", role: .destructive) { Task { await model.clearHistory() } }
                    } message: {
                        Text("This deletes FileGuard's records only. Your files are not touched.")
                    }
            }

            Section("Menu Bar & Alerts") {
                Toggle("Show recent activity count", isOn: $showCount)
                    .onChange(of: showCount) { _, v in model.environment.settings.showActivityCountInMenuBar = v }
                Toggle("Notifications (coming in a later phase)", isOn: $notifications)
                    .onChange(of: notifications) { _, v in model.environment.settings.notificationsEnabled = v }
                    .disabled(true)
            }

            Section("Privacy") {
                LabeledContent("Data location") {
                    Text(model.environment.configuration.dataDirectory.path)
                        .font(.caption.monospaced()).textSelection(.enabled).lineLimit(2)
                }
                Text("FileGuard works offline. It records file names, paths and metadata — never file contents — and only for folders you choose.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development")
                LabeledContent("Mode", value: model.isDemo ? "Demo (simulated data)" : "Live")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onAppear {
            let s = model.environment.settings
            retentionDays = s.historyRetentionDays
            showCount = s.showActivityCountInMenuBar
            notifications = s.notificationsEnabled
        }
    }
}
