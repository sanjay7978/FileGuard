import FileGuardCore
import SwiftUI

/// Settings › Alerts: configurable thresholds, cooldowns, important locations and detection exclusions.
struct AlertSettings: View {
    @Environment(AppModel.self) private var app
    @State private var draft = DetectionSettings.default
    @State private var exclusionsText = ""
    @State private var importantText: [MonitoredFolder.ID: String] = [:]
    @State private var authorized: Bool?
    @State private var loaded = false

    private var changed: Bool { loaded && built() != app.detectionSettings }

    var body: some View {
        Form {
            Section {
                Toggle("Show alerts for new incidents", isOn: $draft.notificationsEnabled)
                if draft.notificationsEnabled, authorized == false {
                    HStack {
                        Text("macOS notifications are off for FileGuard.").foregroundStyle(.secondary)
                        Button("Allow Notifications…") { Task { authorized = await UserNotificationNotifier.requestPermission() } }
                    }
                }
                Picker("Don't repeat an alert for the same folder and rule within", selection: $draft.notificationCooldownSeconds) {
                    ForEach([300, 600, 1800, 3600], id: \.self) { Text("\($0 / 60) minutes").tag($0) }
                }
                Stepper("At most \(draft.maxNotificationsPerHour) alerts per hour", value: $draft.maxNotificationsPerHour, in: 1...30)
            } header: {
                Text("Alerts")
            } footer: {
                Text("Incidents are always recorded; these settings only limit how often FileGuard interrupts you.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                ThresholdRow(title: "Many files removed", threshold: $draft.bulkRemoval)
                ThresholdRow(title: "Many files changed", threshold: $draft.bulkModification)
                ThresholdRow(title: "Many files renamed or moved", threshold: $draft.massRename)
                ThresholdRow(title: "Changes in important locations", threshold: $draft.importantFolderChange)
                Toggle("Unusually high activity (compared with the folder's last 7 days)", isOn: $draft.unusualActivity.enabled)
                if draft.unusualActivity.enabled {
                    Stepper("At least \(Int(draft.unusualActivity.multiplier))× the usual amount", value: $draft.unusualActivity.multiplier, in: 2...100, step: 1)
                    Stepper("and at least \(draft.unusualActivity.minimumEvents) changes in \(draft.unusualActivity.windowMinutes) minutes",
                            value: $draft.unusualActivity.minimumEvents, in: 50...10_000, step: 50)
                }
                Toggle("A folder disappears or access is lost", isOn: $draft.folderAccess)
                Picker("Group related changes that arrive within", selection: $draft.groupingWindowSeconds) {
                    ForEach([30, 60, 120, 300, 600], id: \.self) { Text(DetectionSettings.Threshold.span($0)).tag($0) }
                }
            } header: {
                Text("Rules")
            } footer: {
                Text("These are starting points, not definitions of suspicious activity. Tune them to how you work.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if app.folders.filter({ $0.folder.origin == .live }).isEmpty {
                    Text("Add a folder first.").foregroundStyle(.secondary)
                }
                ForEach(app.folders.filter { $0.folder.origin == .live }) { f in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(f.folder.displayName).font(.callout.weight(.medium))
                        TextField("Paths inside it, one per line (e.g. Thesis or Documents/College); “.” = whole folder",
                                  text: Binding(get: { importantText[f.folder.id] ?? "" }, set: { importantText[f.folder.id] = $0 }), axis: .vertical)
                            .lineLimit(1...4)
                    }
                }
            } header: {
                Text("Important locations")
            } footer: {
                Text("Any removal, rename or change inside an important location opens an incident.").font(.caption).foregroundStyle(.secondary)
            }

            Section {
                TextField("One per line", text: $exclusionsText, axis: .vertical).lineLimit(3...8).font(.callout.monospaced())
            } header: {
                Text("Never alert about")
            } footer: {
                Text("Names (e.g. node_modules, *.tmp) or paths inside a folder (e.g. Photos/Cache/). Changes there are still recorded — they just never open incidents.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Restore Defaults") { apply(.default) }
                    Spacer()
                    Button("Save") { Task { await app.updateDetectionSettings(built()) } }
                        .buttonStyle(.borderedProminent).disabled(!changed)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            apply(app.detectionSettings)
            loaded = true
        }
        .task { authorized = await UserNotificationNotifier.isAuthorized() }
    }

    private func apply(_ s: DetectionSettings) {
        draft = s
        exclusionsText = s.exclusions.joined(separator: "\n")
        importantText = Dictionary(uniqueKeysWithValues: app.folders.map { f in
            (f.folder.id, s.importantPaths(for: f.folder.id).joined(separator: "\n"))
        })
    }

    private func built() -> DetectionSettings {
        var s = draft
        s.exclusions = lines(exclusionsText)
        var important: [String: [String]] = [:]
        for (id, text) in importantText {
            let l = lines(text).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }.map { $0.isEmpty ? "." : $0 }
            if !l.isEmpty { important[id.uuidString] = l }
        }
        s.importantPaths = important
        return s
    }

    private func lines(_ t: String) -> [String] {
        t.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

private struct ThresholdRow: View {
    let title: String
    @Binding var threshold: DetectionSettings.Threshold

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: $threshold.enabled)
            if threshold.enabled {
                HStack {
                    Stepper("\(threshold.count) file\(threshold.count == 1 ? "" : "s")", value: $threshold.count, in: 1...100_000,
                            step: threshold.count < 20 ? 1 : 10)
                    Picker("within", selection: $threshold.windowSeconds) {
                        ForEach([10, 30, 60, 120, 300, 600, 1800], id: \.self) { Text(DetectionSettings.Threshold.span($0)).tag($0) }
                    }
                    .fixedSize()
                }
                .font(.callout)
                .padding(.leading, 20)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
