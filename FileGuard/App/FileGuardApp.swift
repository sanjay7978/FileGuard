import AppKit
import FileGuardCore
import SwiftUI

@main
struct FileGuardApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        if ProcessInfo.processInfo.arguments.contains("--self-test") {
            Task.detached {
                let code = await SandboxSelfTest.run()
                exit(code)
            }
        }
        let model = Self.compose()
        _model = State(initialValue: model)
        AppDelegate.model = model
        // Monitoring runs independently of whether the window is open.
        if !ProcessInfo.processInfo.arguments.contains("--self-test") {
            Task { await model.start() }
        }
    }

    /// Builds the dependency graph. Falls back to a temporary data directory (and reports it) if
    /// Application Support is unavailable, so the app still launches and explains the problem.
    @MainActor
    static func compose() -> AppModel {
        do {
            let config = try AppConfiguration.standard()
            try config.prepareDataDirectory()
            return AppModel(environment: .make(configuration: config))
        } catch {
            let fgError = error as? FileGuardError ?? .applicationSupportUnavailable(underlying: String(describing: error))
            Log.app.error("Startup configuration failed: \(String(describing: fgError), privacy: .public)")
            let fallback = AppConfiguration(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("FileGuard", isDirectory: true),
                demoMode: ProcessInfo.processInfo.arguments.contains("--demo"))
            return AppModel(environment: .make(configuration: fallback), startupError: fgError)
        }
    }

    var body: some Scene {
        Window("FileGuard", id: WindowID.main) {
            DashboardView()
                .environment(model)
                .frame(minWidth: 640, minHeight: 440)
        }
        .defaultSize(width: 860, height: 600)

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.status.symbolName)
                .accessibilityLabel("FileGuard: \(model.status.title)")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

enum WindowID {
    static let main = "main"
}

/// AppKit lifecycle hooks SwiftUI doesn't cover.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false   // keep running in the menu bar
    }

    /// Safe shutdown: drain queued events and save checkpoints before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = MainActor.assumeIsolated({ AppDelegate.model }) else { return .terminateNow }
        Task { @MainActor in
            await model.shutdown()
            Log.app.info("Terminating after safe shutdown")
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
