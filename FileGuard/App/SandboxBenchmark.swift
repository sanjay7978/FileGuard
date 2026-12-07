import AppKit
import Darwin
import SwiftUI
import FileGuardCore
import Foundation

/// `FileGuard --benchmark [--files N] [--idle-seconds S] [--burst N]` (Phase 9): measures the real engine
/// (MonitoringEngine + SQLite + incidents + AppModel stream handling) INSIDE the sandboxed app, on a disposable
/// folder in the app's own container (never a user folder). Prints JSON and exits. The app's window is not
/// opened by this mode, but AppKit and the main run loop are running, so idle cost includes the app shell.
@MainActor
enum SandboxBenchmark {
    static func arg(_ name: String, _ def: Int) -> Int {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: name), i + 1 < a.count, let v = Int(a[i + 1]) else { return def }
        return v
    }

    // MARK: Process metrics

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(u.ru_utime) + s(u.ru_stime)
    }

    /// Physical footprint in MB (what Activity Monitor reports as "Memory").
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Records the longest delay of a 20 ms main-thread heartbeat (responsiveness proxy).
    @MainActor final class MainThreadProbe {
        private var task: Task<Void, Never>?
        private(set) var maxStallMs = 0.0
        func start() {
            maxStallMs = 0
            task = Task { @MainActor [weak self] in
                var last = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(20))
                    let now = Date()
                    if let self { self.maxStallMs = max(self.maxStallMs, (now.timeIntervalSince(last) - 0.02) * 1000) }
                    last = now
                }
            }
        }
        func stop() { task?.cancel(); task = nil }
    }

    static func r(_ x: Double, _ digits: Int = 2) -> Double { (x * pow(10, Double(digits))).rounded() / pow(10, Double(digits)) }

    // MARK: Run

    struct Context {
        let model: AppModel
        let base: URL
        let root: URL
    }

    /// Disposable configuration in the container's temporary folder; no security-scoped access needed there.
    static func compose() -> Context {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("fileguard-bench-\(UUID().uuidString)", isDirectory: true)
        let config = AppConfiguration(dataDirectory: base.appendingPathComponent("data", isDirectory: true), demoMode: false)
        try? config.prepareDataDirectory()
        let env = AppEnvironment.live(configuration: config, settings: SettingsStore(defaults: UserDefaults(suiteName: "bench.\(UUID().uuidString)")!),
                                      folderAccess: FolderAccessManager(securityScoped: false))
        return Context(model: AppModel(environment: env), base: base, root: base.appendingPathComponent("watched", isDirectory: true))
    }

    static func measureIdle(_ seconds: Int) async -> Double {
        let cpu0 = cpuSeconds(), wall0 = Date()
        try? await Task.sleep(for: .seconds(seconds))
        return r((cpuSeconds() - cpu0) / Date().timeIntervalSince(wall0) * 100, 3)
    }

    /// Counts system sleeps during the run: a run with a sleep in it is reported as invalid, never as data.
    final class SleepWatch: @unchecked Sendable {
        private(set) var sleeps = 0
        private var token: NSObjectProtocol?
        init() {
            token = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
                self?.sleeps += 1
            }
        }
    }

    static func run(_ ctx: Context) async -> Int32 {
        // Keep the Mac from idle-sleeping during the benchmark (does not keep the display on; a closed lid still sleeps).
        let noSleep = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "FileGuard benchmark")
        defer { ProcessInfo.processInfo.endActivity(noSleep) }
        let sleepWatch = SleepWatch()
        let files = arg("--files", 20_000), idleSeconds = arg("--idle-seconds", 600), burstCount = arg("--burst", 10_000)
        var out: [String: Any] = ["hardware": hardware(), "files": files, "idleSeconds": idleSeconds, "burst": burstCount]
        let fm = FileManager.default
        let base = ctx.base, root = ctx.root
        defer { try? fm.removeItem(at: base) }
        out["footprintAtLaunchMB"] = r(footprintMB(), 1)

        // Tree: files spread over 1 % as many folders (~100 per folder), small contents.
        do {
            for i in 0..<files {
                let dir = root.appendingPathComponent("d\(i % max(1, files / 100))", isDirectory: true)
                if i < max(1, files / 100) { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
                try Data("file \(i)\n".utf8).write(to: dir.appendingPathComponent("f\(i).txt"))
            }
        } catch { print(#"{"result":"fail","reason":"cannot create tree"}"#); return 1 }

        let model = ctx.model
        let env = model.environment
        model.environment.settings.hasCompletedOnboarding = true
        await model.start()
        let db = env.database
        let clock = ContinuousClock()

        // 1. Baseline of a large tree.
        let t = clock.now
        guard let engine = env.monitoring as? MonitoringEngine else { return 1 }
        do { _ = try await engine.addFolder(at: root) } catch { print(#"{"result":"fail","reason":"addFolder"}"#); return 1 }
        while await engine.currentStatus() != .monitoring(folderCount: 1), clock.now - t < .seconds(300) { try? await Task.sleep(for: .milliseconds(50)) }
        out["baselineSeconds"] = r(Double((clock.now - t).components.seconds) + Double((clock.now - t).components.attoseconds) / 1e18)
        out["trackedItems"] = await engine.folderStatuses().first?.trackedItemCount ?? -1
        out["footprintAfterBaselineMB"] = r(footprintMB(), 1)

        // Phases with the main window OPEN (worst case), then CLOSED (menu bar only, the usual state).
        func visibleWindows() -> Int { NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.count }
        func ordinary(_ label: String, seconds: Int = 60) async {
            let probe = MainThreadProbe(); probe.start()
            let c0 = cpuSeconds(), w0 = Date()
            for i in 0..<seconds {
                try? Data("edit \(label) \(i) \(UUID())\n".utf8).write(to: root.appendingPathComponent("d0/f0.txt"))
                if i % 10 == 0 { try? Data("x".utf8).write(to: root.appendingPathComponent("d1/new-\(label)-\(i).txt")) }
                try? await Task.sleep(for: .seconds(1))
            }
            out["ordinary\(label)CPUPercent"] = r((cpuSeconds() - c0) / Date().timeIntervalSince(w0) * 100, 2)
            out["ordinary\(label)FootprintMB"] = r(footprintMB(), 1)
            out["ordinary\(label)MaxMainThreadStallMs"] = r(probe.maxStallMs, 1)
            probe.stop()
        }

        // Make sure the main window is really on screen for the "window open" phases.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if visibleWindows() == 0, let w = NSApp.windows.first(where: { $0.canBecomeMain }) { w.makeKeyAndOrderFront(nil) }
        var hostWindow: NSWindow?
        if visibleWindows() == 0 {
            // SwiftUI didn't present its Window scene in this launch: host the same MainWindow view (same model) ourselves.
            let w = NSWindow(contentViewController: NSHostingController(rootView: MainWindow().environment(model)))
            w.setContentSize(NSSize(width: 1180, height: 760))
            w.title = "FileGuard (benchmark)"
            w.isReleasedWhenClosed = false
            w.makeKeyAndOrderFront(nil)
            hostWindow = w
        }
        out["mainWindowHostedByBenchmark"] = hostWindow != nil
        out["windowsAtStart"] = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) main=\($0.canBecomeMain) title=\($0.title)" }
        try? await Task.sleep(for: .seconds(20))   // settle after the baseline
        out["visibleWindowsOpenPhase"] = visibleWindows()
        out["idleWindowOpenCPUPercent"] = await measureIdle(max(1, idleSeconds / 2))
        out["idleWindowOpenFootprintMB"] = r(footprintMB(), 1)

        // Responsiveness phases hold off App Nap, which would otherwise delay the probe's timer and look like a stall.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "benchmark responsiveness")
        await ordinary("WindowOpen")

        // Burst (window open): create, rename and remove `burstCount` files as fast as possible.
        let before = (try? await db.count()) ?? 0
        let burst = root.appendingPathComponent("burst", isDirectory: true)
        try? fm.createDirectory(at: burst, withIntermediateDirectories: true)
        let probe = MainThreadProbe(); probe.start()
        var peak = footprintMB()
        let c0 = cpuSeconds(), w0 = Date(), tBurst = clock.now
        for i in 0..<burstCount { try? Data("b".utf8).write(to: burst.appendingPathComponent("b\(i).tmp")) }
        for i in 0..<burstCount { try? fm.moveItem(at: burst.appendingPathComponent("b\(i).tmp"), to: burst.appendingPathComponent("b\(i).dat")) }
        for i in 0..<burstCount { try? fm.removeItem(at: burst.appendingPathComponent("b\(i).dat")) }
        let writeSeconds = Date().timeIntervalSince(w0)
        var last = -1, stableSince = Date()
        while Date().timeIntervalSince(stableSince) < 5, clock.now - tBurst < .seconds(600) {
            let n = (try? await db.count()) ?? 0
            if n != last { last = n; stableSince = Date() }
            peak = max(peak, footprintMB())
            try? await Task.sleep(for: .milliseconds(200))
        }
        let settled = Date().timeIntervalSince(w0) - 5
        out["burstFileOperations"] = burstCount * 3
        out["burstWriteSeconds"] = r(writeSeconds)
        out["burstAllStoredAfterSeconds"] = r(settled)
        out["burstEventsStored"] = last - before
        out["burstEventKinds"] = await kindCounts(db, since: Date(timeIntervalSinceNow: -settled - 10))
        out["burstCPUPercentWhileProcessing"] = r((cpuSeconds() - c0) / Date().timeIntervalSince(w0) * 100, 1)
        out["burstPeakFootprintMB"] = r(peak, 1)
        out["burstMaxMainThreadStallMs"] = r(probe.maxStallMs, 1)
        out["openGaps"] = model.openGaps.count
        out["incidentsOpened"] = model.incidents.count
        probe.stop()
        ProcessInfo.processInfo.endActivity(activity)

        for w in NSApp.windows where w.isVisible && w.canBecomeMain { w.close() }
        // Tear the hosted view down like a closed SwiftUI window (a closed-but-retained host would keep updating).
        hostWindow?.contentViewController = nil
        hostWindow = nil
        try? await Task.sleep(for: .seconds(5))
        out["visibleWindowsClosedPhase"] = visibleWindows()
        out["idleWindowClosedCPUPercent"] = await measureIdle(max(1, idleSeconds / 2))
        out["idleWindowClosedFootprintMB"] = r(footprintMB(), 1)
        await ordinary("WindowClosed")

        // 5. Storage: size per event, and retention bounding it.
        let size = await db.sizeInBytes
        let events = (try? await db.count()) ?? 0
        out["databaseBytes"] = size
        out["databaseEvents"] = events
        out["bytesPerEvent"] = events > 0 ? Int(size / Int64(events)) : 0
        let retention = try? await db.applyRetention(RetentionPolicy(maxAgeDays: 90, maxDatabaseBytes: max(1_048_576, size / 2)), now: Date())
        out["retentionToHalfSizeDeletedEvents"] = retention?.eventsDeleted ?? -1
        out["databaseBytesAfterRetention"] = await db.sizeInBytes

        // 6. Common searches on this real database.
        func ms(_ body: () async throws -> Int) async -> Double {
            var times: [Double] = []
            for _ in 0..<9 { let s = clock.now; _ = try? await body(); let d = clock.now - s; times.append(Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000) }
            return r(times.sorted()[4], 2)
        }
        out["searchNameMedianMs"] = await ms { try await db.searchFiles(FileSearchQuery(text: "f1234")).count }
        out["recentEventsMedianMs"] = await ms { try await db.recentEvents(limit: 100, offset: 0).count }
        out["footprintEndMB"] = r(footprintMB(), 1)

        await model.shutdown()
        out["systemSleepsDuringRun"] = sleepWatch.sleeps
        out["result"] = sleepWatch.sleeps == 0 ? "done" : "INVALID: the Mac slept during the run"
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        return 0
    }

    static func kindCounts(_ db: FileGuardDatabase, since: Date) async -> [String: Int] {
        let h = (try? await db.activityHistogram(since: since, bucket: 3600)) ?? []
        var m: [String: Int] = [:]
        for b in h { m[b.kind.rawValue, default: 0] += b.count }
        return m
    }

    static func hardware() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(1, size))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let name = String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return "\(name), \(ProcessInfo.processInfo.activeProcessorCount) cores, \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB, macOS \(os)"
    }
}
