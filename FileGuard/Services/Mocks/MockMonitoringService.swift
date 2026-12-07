import Foundation

/// Demo monitoring service for UI development and tests.
/// Every event it produces has `origin == .demo`, and the UI labels it as demo data.
public actor MockMonitoringService: FileMonitoringService {
    public static let demoFolder = MonitoredFolder(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000DE30")!,
        displayName: "Demo Folder", path: "/Demo/Folder", addedAt: Date(timeIntervalSince1970: 1_767_225_600),
        origin: .demo)

    private var status: MonitoringStatus = .stopped
    private let statusBroadcast = Broadcast<MonitoringStatus>(replayLatest: true)
    private let eventBroadcast = Broadcast<[FileEvent]>(replayLatest: false)
    private let gapBroadcast = Broadcast<MonitoringGap>(replayLatest: false)
    private let folderBroadcast = Broadcast<[FolderStatus]>(replayLatest: true)
    private let history: any HistoryStore
    private let interval: Duration?
    private var ticker: Task<Void, Never>?
    private var counter = 0
    private var gapList: [MonitoringGap] = []
    private let clock: @Sendable () -> Date

    /// - Parameter interval: emit a demo event this often while monitoring; nil = only on `emitDemoEvent()`.
    public init(history: any HistoryStore = InMemoryHistoryStore(capacity: 500), interval: Duration? = .seconds(4),
                clock: @escaping @Sendable () -> Date = Date.init) {
        self.history = history
        self.interval = interval
        self.clock = clock
        statusBroadcast.send(.stopped)
        folderBroadcast.send([FolderStatus(folder: Self.demoFolder, state: .paused)])
    }

    public nonisolated func statusUpdates() -> AsyncStream<MonitoringStatus> { statusBroadcast.stream() }
    public nonisolated func events() -> AsyncStream<[FileEvent]> { eventBroadcast.stream() }
    public nonisolated func gaps() -> AsyncStream<MonitoringGap> { gapBroadcast.stream() }
    public nonisolated func folderUpdates() -> AsyncStream<[FolderStatus]> { folderBroadcast.stream() }
    public func currentStatus() -> MonitoringStatus { status }
    public func recentGaps() -> [MonitoringGap] { gapList.reversed() }
    public func folderStatuses() -> [FolderStatus] {
        [FolderStatus(folder: Self.demoFolder, state: status.isPaused ? .paused : .monitoring, trackedItemCount: 42)]
    }

    public func start() async {
        if let db = history as? FileGuardDatabase { try? await db.upsertFolder(Self.demoFolder) }
        set(.monitoring(folderCount: 1))
        startTicker()
    }

    public func pause() {
        ticker?.cancel(); ticker = nil
        set(.paused)
        let gap = MonitoringGap(folderID: Self.demoFolder.id, reason: .paused, detectedAt: clock(), startedAt: clock(),
                                detail: "Demo data — monitoring paused.")
        gapList.append(gap)
        gapBroadcast.send(gap)
    }

    public func resume() async { await start() }

    public func stop() {
        ticker?.cancel(); ticker = nil
        set(.stopped)
    }

    public func addFolder(at url: URL) throws -> MonitoredFolder { throw FileGuardError.unsupportedInDemoMode }
    public func relinkFolder(id: MonitoredFolder.ID, to url: URL) throws { throw FileGuardError.unsupportedInDemoMode }
    public func removeFolder(id: MonitoredFolder.ID) {}
    public var userExclusions: ExclusionRules { ExclusionRules() }
    public func setUserExclusions(_ rules: ExclusionRules) throws { throw FileGuardError.unsupportedInDemoMode }

    /// Emits the next scripted demo event (no-op unless monitoring). Returns it for tests.
    @discardableResult
    public func emitDemoEvent() async -> FileEvent? {
        guard case .monitoring = status else { return nil }
        let script: [(FileEventKind, Confidence, String, String?)] = [
            (.created, .observed, "Assignment.pdf", nil),
            (.renamed, .inferredHigh, "DBMS_Assignment.pdf", "Assignment.pdf"),
            (.moved, .inferredHigh, "College/DBMS_Assignment.pdf", "DBMS_Assignment.pdf"),
            (.modified, .observed, "notes.md", nil),
            (.replaced, .inferredHigh, "report.docx", ".~report.docx.tmp"),
            (.removed, .observed, "old-draft.txt", nil),
        ]
        let s = script[counter % script.count]
        counter += 1
        let event = FileEvent(folderID: Self.demoFolder.id, kind: s.0, confidence: s.1, path: s.2, previousPath: s.3,
                              itemKind: .file, observedAt: clock(), notes: ["Demo data — not real activity"],
                              origin: .demo)
        try? await history.append([event])
        eventBroadcast.send([event])
        return event
    }

    private func startTicker() {
        guard ticker == nil, let interval else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.emitDemoEvent()
            }
        }
    }

    private func set(_ s: MonitoringStatus) {
        status = s
        statusBroadcast.send(s)
        folderBroadcast.send(folderStatuses())
    }
}
