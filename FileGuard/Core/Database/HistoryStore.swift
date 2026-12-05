import Foundation

/// Boundary of the DatabaseLayer. The SQLite (GRDB) implementation arrives in Phase 3.
public protocol HistoryStore: Sendable {
    func append(_ events: [FileEvent]) async throws
    /// Newest first.
    func recentEvents(limit: Int, offset: Int) async throws -> [FileEvent]
    func count() async throws -> Int
    /// Explicit user action only ("Clear history").
    func removeAll() async throws
}

/// Bounded in-memory store used by demo mode and tests. Oldest events are evicted beyond `capacity`.
public actor InMemoryHistoryStore: HistoryStore {
    private var events: [FileEvent] = []   // oldest first
    public let capacity: Int

    public init(capacity: Int = 10_000) {
        precondition(capacity > 0, "capacity must be positive")
        self.capacity = capacity
    }

    public func append(_ newEvents: [FileEvent]) {
        events.append(contentsOf: newEvents)
        if events.count > capacity { events.removeFirst(events.count - capacity) }
    }

    public func recentEvents(limit: Int, offset: Int) -> [FileEvent] {
        guard limit > 0, offset >= 0, offset < events.count else { return [] }
        let end = events.count - offset
        let start = max(0, end - limit)
        return Array(events[start..<end].reversed())
    }

    public func count() -> Int { events.count }
    public func removeAll() { events.removeAll() }
}
