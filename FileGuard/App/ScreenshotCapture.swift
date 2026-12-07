import AppKit
import FileGuardCore
import SwiftUI

/// `FileGuard --capture-screenshots <dir> [--appearance light|dark]` (developer tool, Phase 10).
/// Renders each screen of the app in DEMO mode (simulated, clearly labelled data; no real folder is read) into PNGs,
/// using the app's own window (no screen-recording permission involved). Exits when done.
@MainActor
enum ScreenshotCapture {
    static func outputDirectory() -> URL? {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "--capture-screenshots"), i + 1 < a.count else { return nil }
        return URL(fileURLWithPath: a[i + 1], isDirectory: true)
    }

    static func makeModel() -> AppModel {
        let config = AppConfiguration(dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("fg-shots"), demoMode: true)
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "fg.shots.\(UUID().uuidString)")!)
        settings.hasCompletedOnboarding = true
        return AppModel(environment: .demo(configuration: config, settings: settings, interval: nil, seedHistory: true))
    }

    static func run(model: AppModel, to requested: URL) async -> Int32 {
        // The sandbox only allows writing inside the app's container: fall back to its temporary folder.
        var dir = requested
        if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) == nil {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("FileGuard-screenshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let suffix = NSApp.appearance?.name == .darkAqua ? "dark" : "light"
        await model.start()
        try? await Task.sleep(for: .seconds(2))
        let mock = model.environment.monitoring as? MockMonitoringService

        // A finished developer session over the demo folder, so its report has content.
        if let folder = model.folders.first?.folder.id, await model.startSession(name: "Refactor with a coding agent (demo)", folderIDs: [folder], compareGit: false) {
            for _ in 0..<8 { _ = await mock?.emitDemoEvent(); try? await Task.sleep(for: .milliseconds(150)) }
            await model.stopActiveSession()
        }

        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "FileGuard — Demo"
        window.contentViewController = NSHostingController(rootView: MainWindow().environment(model))
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        var written: [String] = []
        func shot(_ name: String, settle: Duration = .seconds(2)) async {
            try? await Task.sleep(for: settle)
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let url = dir.appendingPathComponent("\(name)-\(suffix).png")
            if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil { written.append(url.lastPathComponent) }
        }

        model.selection = .dashboard; await shot("dashboard")
        model.selection = .activity; await shot("activity")
        model.find("report"); await shot("search")
        model.selection = .folders; await shot("folders")
        model.selection = .incidents
        if let i = model.incidents.first { model.selectedIncidentID = i.id }
        await shot("incidents")
        model.selection = .recovery; await shot("recovery")
        model.selection = .developer
        if let s = try? await model.environment.sessions.sessions().first { model.selectedSessionID = s.id }
        await shot("developer-session", settle: .seconds(3))
        if let r = model.recentEvents.first(where: { $0.kind == .renamed }) ?? model.recentEvents.first {
            model.selection = .activity
            await model.inspect(r)
            await shot("file-details")
        }
        print("Wrote \(written.count) screenshots to \(dir.path): \(written.joined(separator: ", "))")
        window.close()
        return written.isEmpty ? 1 : 0
    }
}
