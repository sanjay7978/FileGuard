import FileGuardCore
import Foundation
import Observation

/// UI-facing state for the whole app. Lives on the main actor; all heavy work stays in services.
@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment
    private(set) var status: MonitoringStatus = .starting
    /// Newest first, bounded.
    private(set) var recentEvents: [FileEvent] = []
    private(set) var totalEventCount = 0
    private(set) var lastError: FileGuardError?
    let startupError: FileGuardError?

    static let recentLimit = 50
    private var subscriptions: [Task<Void, Never>] = []
    private var started = false

    init(environment: AppEnvironment, startupError: FileGuardError? = nil) {
        self.environment = environment
        self.startupError = startupError
    }

    var isDemo: Bool { environment.isDemo }
    var canTogglePause: Bool { status != .starting && status != .stopped }

    /// Idempotent. Subscribes to service streams, then starts monitoring.
    func start() async {
        guard !started else { return }
        started = true
        Log.app.info("Starting (demo: \(self.isDemo, privacy: .public))")

        let statusStream = environment.monitoring.statusUpdates()
        subscriptions.append(Task { [weak self] in
            for await s in statusStream { self?.status = s }
        })
        let eventStream = environment.monitoring.events()
        let history = environment.history
        subscriptions.append(Task { [weak self] in
            for await e in eventStream {
                do { try await history.append([e]) } catch {
                    self?.lastError = .storageFailure(underlying: String(describing: error))
                }
                self?.record(e)
            }
        })
        await environment.monitoring.start()
    }

    func togglePause() async {
        if status.isPaused { await environment.monitoring.resume() } else { await environment.monitoring.pause() }
    }

    func clearHistory() async {
        do {
            try await environment.history.removeAll()
            recentEvents = []
            totalEventCount = 0
            Log.app.notice("History cleared by user")
        } catch {
            lastError = .storageFailure(underlying: String(describing: error))
        }
    }

    func shutdown() async {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        await environment.monitoring.stop()
    }

    private func record(_ e: FileEvent) {
        recentEvents.insert(e, at: 0)
        if recentEvents.count > Self.recentLimit { recentEvents.removeLast(recentEvents.count - Self.recentLimit) }
        totalEventCount += 1
    }
}
