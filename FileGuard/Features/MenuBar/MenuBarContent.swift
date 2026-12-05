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
        Text("Incidents: not available yet (Phase 6)")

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
