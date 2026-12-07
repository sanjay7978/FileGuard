import Foundation
import Synchronization

/// Fan-out of values to any number of `AsyncStream` subscribers.
///
/// Concurrency convention: services expose state changes as `AsyncStream`s created from a Broadcast.
/// Each subscriber gets its own bounded buffer (`bufferingNewest`), so a slow UI can never block
/// or grow memory without limit — it just sees the latest values.
public final class Broadcast<Element: Sendable>: Sendable {
    private struct State {
        var continuations: [UUID: AsyncStream<Element>.Continuation] = [:]
        var latest: Element?
    }
    /// One lock for subscribers AND the latest value: registering + replaying, and updating + delivering, are each
    /// atomic, so a new subscriber can never end up with an older value than one delivered meanwhile (Phase 9 fix).
    /// `yield` never blocks (bounded buffer), so delivering under the lock is safe.
    private let state = Mutex(State())
    private let replayLatest: Bool
    private let bufferSize: Int

    /// - Parameters:
    ///   - replayLatest: new subscribers immediately receive the most recent value (useful for status).
    ///   - bufferSize: per-subscriber buffer; oldest values are dropped when full.
    public init(replayLatest: Bool, bufferSize: Int = 256) {
        self.replayLatest = replayLatest
        self.bufferSize = bufferSize
    }

    public func stream() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream<Element>.makeStream(bufferingPolicy: .bufferingNewest(bufferSize))
        let id = UUID()
        state.withLock { s in
            s.continuations[id] = continuation
            if replayLatest, let value = s.latest { continuation.yield(value) }
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.continuations.removeValue(forKey: id) }
        }
        return stream
    }

    public func send(_ value: Element) {
        state.withLock { s in
            s.latest = value
            for c in s.continuations.values { c.yield(value) }
        }
    }

    public func finish() {
        let targets = state.withLock { s in
            defer { s.continuations.removeAll() }
            return Array(s.continuations.values)
        }
        for c in targets { c.finish() }
    }

    public var subscriberCount: Int { state.withLock { $0.continuations.count } }
}
