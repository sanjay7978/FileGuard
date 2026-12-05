import FileGuardCore
import SwiftUI

/// Menu bar menu (MASTER_SPEC Phase 4 list; Phase 1 implements the basics).
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.status.title)
        if model.isDemo {
            Text("Demo mode — simulated activity")
        }
        if model.environment.settings.showActivityCountInMenuBar {
            Text("Recent activity: \(model.totalEventCount) event\(model.totalEventCount == 1 ? "" : "s")")
        }

        Divider()

        Button("Open Dashboard") {
            openWindow(id: WindowID.main)
            NSApp.activate()
        }
        .keyboardShortcut("d")

        Button("Find a File…") {}
            .disabled(true)   // Search arrives in Phase 4/5.

        Button(model.status.isPaused ? "Resume Monitoring" : "Pause Monitoring") {
            Task { await model.togglePause() }
        }
        .disabled(!model.canTogglePause)

        Divider()

        SettingsLink {
            Text("Settings…")
        }
        .keyboardShortcut(",")

        Button("Quit FileGuard") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
