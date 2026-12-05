import Foundation

/// Boundary of the FileMonitoringEngine. The real FSEvents implementation arrives in Phase 2;
/// Phase 1 ships `InactiveMonitoringService` (live, does nothing) and `MockMonitoringService` (demo).
public protocol FileMonitoringService: Sendable {
    /// Status stream; replays the current status to each new subscriber.
    func statusUpdates() -> AsyncStream<MonitoringStatus>
    /// Normalized events as they are produced.
    func events() -> AsyncStream<FileEvent>
    func currentStatus() async -> MonitoringStatus
    func start() async
    func pause() async
    func resume() async
    func stop() async
}

/// The live service before Phase 2: honest about not monitoring anything yet.
public actor InactiveMonitoringService: FileMonitoringService {
    private var status: MonitoringStatus = .notConfigured
    private let statusBroadcast = Broadcast<MonitoringStatus>(replayLatest: true)
    private let eventBroadcast = Broadcast<FileEvent>(replayLatest: false)

    public init() {
        statusBroadcast.send(.notConfigured)
    }

    public nonisolated func statusUpdates() -> AsyncStream<MonitoringStatus> { statusBroadcast.stream() }
    public nonisolated func events() -> AsyncStream<FileEvent> { eventBroadcast.stream() }
    public func currentStatus() -> MonitoringStatus { status }

    public func start() {
        Log.monitoring.info("Monitoring requested, but no folders are configured (engine arrives in Phase 2)")
        set(.notConfigured)
    }
    public func pause() { set(.paused) }
    public func resume() { set(.notConfigured) }
    public func stop() { set(.stopped) }

    private func set(_ s: MonitoringStatus) {
        status = s
        statusBroadcast.send(s)
    }
}
