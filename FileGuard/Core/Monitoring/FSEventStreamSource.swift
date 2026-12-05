import CoreServices
import Foundation
import Synchronization

/// Owns one FSEventStream for one monitored folder and turns its callbacks into an ordered,
/// BOUNDED `AsyncStream` of batches.
///
/// The FSEvents callback does as little as possible: copy the batch and `yield` it. If the consumer
/// falls behind and the buffer is full, the batch is dropped and `overflowed` is set; the consumer then
/// performs a reconciliation rescan and records a `queueOverflow` gap. Memory stays bounded and
/// nothing is silently lost — it is either delivered or reported.
///
/// `start()`/`stop()` must be called from one owner at a time (the `FolderMonitor` actor).
public final class FSEventStreamSource: @unchecked Sendable {
    public let batches: AsyncStream<[RawFSEvent]>
    private let continuation: AsyncStream<[RawFSEvent]>.Continuation
    private let overflowed = Atomic<Bool>(false)
    private let droppedBatches = Atomic<Int>(0)
    private let queue: DispatchQueue
    private let path: String
    private let sinceWhen: UInt64
    private let latency: CFTimeInterval
    private var stream: FSEventStreamRef?   // owner-confined (see type comment)

    /// - Parameters:
    ///   - sinceWhen: first event ID to deliver after (pass the checkpoint, or `currentEventID()` captured before a scan).
    ///   - capacity: maximum number of undelivered batches held in memory.
    public init(path: String, sinceWhen: UInt64, latency: CFTimeInterval = 0.2, capacity: Int = 1024) {
        self.path = path
        self.sinceWhen = sinceWhen
        self.latency = latency
        self.queue = DispatchQueue(label: "fileguard.fsevents", qos: .utility)
        (batches, continuation) = AsyncStream.makeStream(of: [RawFSEvent].self, bufferingPolicy: .bufferingOldest(capacity))
    }

    deinit { stop() }

    /// True once if a batch was dropped since the last call.
    public func takeOverflow() -> Bool { overflowed.exchange(false, ordering: .acquiringAndReleasing) }
    public var droppedBatchCount: Int { droppedBatches.load(ordering: .relaxed) }

    public func start() throws {
        guard stream == nil else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes          // CF objects…
            | kFSEventStreamCreateFlagUseExtendedData   // …as dictionaries with "path" and "fileID" (inode)
            | kFSEventStreamCreateFlagFileEvents        // per-item events, not just per-directory
            | kFSEventStreamCreateFlagWatchRoot         // tell us if the folder itself moves or disappears
            | kFSEventStreamCreateFlagNoDefer)          // deliver the first event of a burst promptly

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, eventIds in
            guard let info else { return }
            let me = Unmanaged<FSEventStreamSource>.fromOpaque(info).takeUnretainedValue()
            let items = unsafeBitCast(eventPaths, to: NSArray.self)
            var batch: [RawFSEvent] = []
            batch.reserveCapacity(count)
            for i in 0..<count {
                var p = ""
                var fileID: UInt64?
                if let d = items[i] as? NSDictionary {
                    p = d["path"] as? String ?? ""
                    fileID = (d["fileID"] as? NSNumber)?.uint64Value
                } else if let s = items[i] as? String {
                    p = s
                }
                batch.append(RawFSEvent(id: eventIds[i], path: p, flags: FSEventFlags(rawValue: eventFlags[i]), fileID: fileID))
            }
            if case .dropped = me.continuation.yield(batch) {
                me.overflowed.store(true, ordering: .releasing)
                me.droppedBatches.add(1, ordering: .relaxed)
            }
        }

        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [path] as CFArray,
                                          sinceWhen, latency, flags) else {
            throw FileGuardError.monitoringUnavailable(reason: "macOS refused to create an event stream")
        }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            throw FileGuardError.monitoringUnavailable(reason: "macOS refused to start the event stream")
        }
        stream = s
    }

    /// Safe shutdown: delivers already-queued events, stops the stream, then ends the AsyncStream
    /// (the consumer can drain what is buffered).
    public func stop() {
        if let s = stream {
            FSEventStreamFlushSync(s)
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        continuation.finish()
    }
}

/// The FSEvents database UUID for a device. Event IDs are only meaningful together with it.
public func fseventsDatabaseUUID(forDevice device: UInt64) -> String? {
    guard let uuid = FSEventsCopyUUIDForDevice(dev_t(Int32(bitPattern: UInt32(truncatingIfNeeded: device)))) else { return nil }
    return CFUUIDCreateString(nil, uuid) as String?
}

public func currentFSEventID() -> UInt64 { FSEventsGetCurrentEventId() }
