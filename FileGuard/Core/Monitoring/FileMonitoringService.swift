import Foundation

/// Boundary of the FileMonitoringEngine (live: `MonitoringEngine`, demo: `MockMonitoringService`).
///
/// Persistence is the service's job: events are written to the `HistoryStore` by the service before they
/// are broadcast. The streams below are notifications for the UI and may drop old values under load
/// (bounded buffers) — they are never the system of record.
public protocol FileMonitoringService: Sendable {
    /// Overall status; replays the current value to each new subscriber.
    func statusUpdates() -> AsyncStream<MonitoringStatus>
    /// Batches of normalized events, after they were stored.
    func events() -> AsyncStream<[FileEvent]>
    /// New or updated monitoring gaps (same `id` = update).
    func gaps() -> AsyncStream<MonitoringGap>
    /// Per-folder status; replays the latest list to each new subscriber.
    func folderUpdates() -> AsyncStream<[FolderStatus]>

    func currentStatus() async -> MonitoringStatus
    func folderStatuses() async -> [FolderStatus]
    func recentGaps() async -> [MonitoringGap]

    func start() async
    func pause() async
    func resume() async
    /// Safe shutdown: drains queued events and saves checkpoints.
    func stop() async

    /// Starts monitoring a folder the user selected. Throws `FileGuardError` if it is not allowed.
    @discardableResult
    func addFolder(at url: URL) async throws -> MonitoredFolder
    /// Stops monitoring a folder and forgets its checkpoint. Recorded history is kept.
    func removeFolder(id: MonitoredFolder.ID) async
    /// Re-grants access to a folder whose permission was lost (user picked it again). History continues.
    func relinkFolder(id: MonitoredFolder.ID, to url: URL) async throws

    /// The user's own exclusions (built-in housekeeping items are always excluded in addition).
    var userExclusions: ExclusionRules { get async }
    /// Replaces and applies the user's exclusions (folders are re-baselined).
    func setUserExclusions(_ rules: ExclusionRules) async throws
}
