import AppKit
import os
import UserNotifications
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
            // The self-test never opens the real database: the window gets a throwaway in-memory demo model.
            let m = AppModel(environment: .demo(configuration: AppConfiguration(dataDirectory: FileManager.default.temporaryDirectory, demoMode: true),
                                                interval: nil, seedHistory: false))
            _model = State(initialValue: m)
            AppDelegate.model = m
            return
        }
        if let dir = ScreenshotCapture.outputDirectory() {
            let m = ScreenshotCapture.makeModel()
            _model = State(initialValue: m)
            AppDelegate.model = m
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))   // let applicationDidFinishLaunching apply --appearance
                exit(await ScreenshotCapture.run(model: m, to: dir))
            }
            return
        }
        if ProcessInfo.processInfo.arguments.contains("--benchmark") {
            // The window shows the benchmark's own model (disposable data in the container), never the real database.
            let bench = SandboxBenchmark.compose()
            _model = State(initialValue: bench.model)
            AppDelegate.model = bench.model
            Task { @MainActor in exit(await SandboxBenchmark.run(bench)) }
            return
        }
        let model = Self.compose()
        _model = State(initialValue: model)
        AppDelegate.model = model
        // Monitoring runs independently of whether the window is open.
        if !ProcessInfo.processInfo.arguments.contains("--self-test") && !ProcessInfo.processInfo.arguments.contains("--benchmark") {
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
            return AppModel(environment: .make(configuration: config, notifier: UserNotificationNotifier()))
        } catch {
            let fgError = error as? FileGuardError ?? .applicationSupportUnavailable(underlying: String(describing: error))
            Log.app.error("Startup configuration failed: \(String(describing: fgError), privacy: .private)")
            let fallback = AppConfiguration(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("FileGuard", isDirectory: true),
                demoMode: ProcessInfo.processInfo.arguments.contains("--demo"))
            return AppModel(environment: .make(configuration: fallback), startupError: fgError)
        }
    }

    var body: some Scene {
        Window("FileGuard", id: WindowID.main) {
            MainWindow()
                .environment(model)
        }
        .defaultSize(width: 1180, height: 760)
        .windowResizability(.contentMinSize)
        .commands { AppCommands(model: model) }

        MenuBarExtra {
            MenuBarContent()
                .environment(model)
        } label: {
            Image(systemName: model.openIncidentCount > 0 ? "exclamationmark.shield.fill" : model.status.symbolName)
                .accessibilityLabel("FileGuard: \(model.status.title)\(model.openIncidentCount > 0 ? ", \(model.openIncidentCount) incidents to review" : "")")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Keyboard navigation: ⌘1–⌘4 switch screens, ⌘F finds a file, ⌘⇧N adds a folder, ⌘⌥I toggles details.
struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add Folder…") {
                Task { @MainActor in if let url = await FolderPicker.choose() { await model.addFolder(url) } }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(model.isDemo)
        }
        CommandMenu("Go") {
            ForEach(Array(SidebarItem.available.enumerated()), id: \.element) { i, item in
                Button(item.title) { model.selection = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Divider()
            Button("Find a File…") { model.find() }
                .keyboardShortcut("f", modifiers: .command)
            Button(model.showInspector ? "Hide File Details" : "Show File Details") { model.showInspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .option])
        }
        CommandMenu("Monitoring") {
            Button(model.status.isPaused ? "Resume Monitoring" : "Pause Monitoring") { Task { await model.togglePause() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!model.canTogglePause)
        }
    }
}

enum WindowID {
    static let main = "main"
}

/// AppKit lifecycle hooks SwiftUI doesn't cover.
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    @MainActor static var model: AppModel?

    /// Tapping an alert opens the incident.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let s = response.notification.request.content.userInfo["incidentID"] as? String, let id = UUID(uuidString: s) else { return }
        await MainActor.run {
            AppDelegate.model?.showIncident(id)
            NSApp.activate()
        }
    }

    /// Show alerts even while FileGuard is in front.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    /// Developer option `--appearance light|dark` (screenshots, contrast checks). Default: follow the system.
    func applicationDidFinishLaunching(_ notification: Notification) {
        if !ProcessInfo.processInfo.arguments.contains("--self-test") && !ProcessInfo.processInfo.arguments.contains("--benchmark") { UNUserNotificationCenter.current().delegate = self }
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "--appearance"), i + 1 < args.count {
            NSApp.appearance = args[i + 1] == "dark" ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false   // keep running in the menu bar
    }

    /// Safe shutdown: drain queued events and save checkpoints before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = MainActor.assumeIsolated({ AppDelegate.model }) else { return .terminateNow }
        // Reply exactly once: after a safe shutdown, or after a watchdog timeout so quitting (or logging out) never
        // hangs. Events already stored are safe either way; a skipped checkpoint only means events are replayed.
        let replied = OSAllocatedUnfairLock(initialState: false)
        let reply: @Sendable (String) -> Void = { reason in
            guard replied.withLock({ let was = $0; $0 = true; return !was }) else { return }
            Log.app.info("Terminating (\(reason, privacy: .public))")
            DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) }
        }
        Task { @MainActor in
            await model.shutdown()
            reply("after safe shutdown")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { reply("shutdown watchdog after 8 s") }
        return .terminateLater
    }
}
