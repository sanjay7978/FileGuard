import Foundation
import Synchronization

/// Fan-out of values to any number of `AsyncStream` subscribers.
///
/// Concurrency convention: services expose state changes as `AsyncStream`s created from a Broadcast.
/// Each subscriber gets its own bounded buffer (`bufferingNewest`), so a slow UI can never block
/// or grow memory without limit — it just sees the latest values.
public final class Broadcast<Element: Sendable>: Sendable {
    private let continuations = Mutex<[UUID: AsyncStream<Element>.Continuation]>([:])
    private let latest = Mutex<Element?>(nil)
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
        continuations.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.continuations.withLock { $0.removeValue(forKey: id) }
        }
        if replayLatest, let value = latest.withLock({ $0 }) {
            continuation.yield(value)
        }
        return stream
    }

    public func send(_ value: Element) {
        latest.withLock { $0 = value }
        let targets = continuations.withLock { Array($0.values) }
        for c in targets { c.yield(value) }
    }

    public func finish() {
        let targets = continuations.withLock { dict in
            defer { dict.removeAll() }
            return Array(dict.values)
        }
        for c in targets { c.finish() }
    }

    public var subscriberCount: Int { continuations.withLock { $0.count } }
}
