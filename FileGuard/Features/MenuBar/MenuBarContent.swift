import FileGuardCore
import SwiftUI

/// Menu bar menu: status, recent activity, (future) incidents, find a file, dashboard, pause, settings, quit.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.status.title)
        if model.isDemo { Text("Demo mode — simulated activity") }
        if model.environment.settings.showActivityCountInMenuBar {
            Text("\(model.totalEventCount) change\(model.totalEventCount == 1 ? "" : "s") recorded")
        }
        if !model.openGaps.isEmpty {
            Text("⚠︎ \(model.openGaps.count) monitoring gap\(model.openGaps.count == 1 ? "" : "s") open")
        }
        if model.openIncidentCount > 0 {
            Button("⚠︎ \(model.openIncidentCount) incident\(model.openIncidentCount == 1 ? "" : "s") to review…") { show(.incidents) }
        } else {
            Text("No open incidents")
        }

        Divider()

        if let s = model.activeSession {
            Text("● Session running: \(s.name)")
            Button("Stop Session and Show Report") { Task { await model.stopActiveSession(); show(.developer) } }
        } else {
            Button("Start Developer Session…") { show(.developer) }
        }

        Divider()

        Button("Find a File…") { show(.search) }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Button("Open Dashboard") { show(.dashboard) }
            .keyboardShortcut("d")
        Button(model.status.isPaused ? "Resume Monitoring" : "Pause Monitoring") {
            Task { await model.togglePause() }
        }
        .disabled(!model.canTogglePause)

        Divider()

        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
        Button("Quit FileGuard") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private func show(_ item: SidebarItem) {
        model.selection = item
        openWindow(id: WindowID.main)
        NSApp.activate()
    }
}
