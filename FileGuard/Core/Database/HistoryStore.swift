import Foundation

/// Boundary of the DatabaseLayer for history. Live: `FileGuardDatabase` (SQLite). Demo/tests: `InMemoryHistoryStore`.
public protocol HistoryStore: Sendable {
    /// Transactional: either all events (and the file records they update) are stored, or the call throws.
    func append(_ events: [FileEvent]) async throws
    /// Newest first.
    func recentEvents(limit: Int, offset: Int) async throws -> [FileEvent]
    func count() async throws -> Int
    /// Explicit user action only ("Clear history").
    func removeAll() async throws
    /// Files by current or any previous name.
    func searchFiles(_ query: FileSearchQuery) async throws -> [FileSearchResult]
    /// Filtered, paginated events (newest first).
    func events(matching query: EventQuery) async throws -> [FileEvent]
}

/// Bounded in-memory store used by demo mode and tests. Oldest events are evicted beyond `capacity`.
/// Search is approximate (event names only) — it exists so demo mode can exercise the UI.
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

    public func searchFiles(_ query: FileSearchQuery) -> [FileSearchResult] {
        let q = query.text.searchNormalized.lowercased()
        guard !q.isEmpty else { return [] }
        var seen = Set<String>()
        var out: [FileSearchResult] = []
        for (i, e) in events.enumerated().reversed() {
            let names = [e.path, e.previousPath].compactMap { $0 }.map { ($0 as NSString).lastPathComponent }
            let matched = names.filter { $0.searchNormalized.lowercased().contains(q) }
            guard !matched.isEmpty, seen.insert(e.path).inserted else { continue }
            if let f = query.folderID, f != e.folderID { continue }
            let rec = FileRecord(id: Int64(i), folderID: e.folderID, identity: e.identity, itemKind: e.itemKind,
                                 currentPath: e.path, currentName: (e.path as NSString).lastPathComponent,
                                 status: e.kind == .removed ? .removed : .present, firstSeenAt: e.observedAt,
                                 lastSeenAt: e.observedAt, removedAt: e.kind == .removed ? e.observedAt : nil,
                                 size: e.size, modifiedAt: e.modifiedAt)
            if !query.includeRemoved && rec.status == .removed { continue }
            out.append(FileSearchResult(record: rec, matchedNames: matched))
        }
        return Array(out.dropFirst(query.offset).prefix(query.limit))
    }

    public func events(matching q: EventQuery) -> [FileEvent] {
        let filtered = events.reversed().filter { e in
            if let f = q.folderID, f != e.folderID { return false }
            if let k = q.kinds, !k.contains(e.kind) { return false }
            if let from = q.from, e.observedAt < from { return false }
            if let to = q.to, e.observedAt > to { return false }
            if let t = q.text?.lowercased(), !t.isEmpty,
               !(e.path.lowercased().contains(t) || (e.previousPath?.lowercased().contains(t) ?? false)) { return false }
            if let x = q.fileExtension?.lowercased(), !e.path.lowercased().hasSuffix("." + x) { return false }
            return true
        }
        return Array(filtered.dropFirst(q.offset).prefix(q.limit))
    }
}
