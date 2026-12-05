import CoreServices
import Foundation

/// Thin wrapper around an FSEventStream. All callbacks arrive on `queue` (serial).
/// Not thread-safe by itself: start/stop must be called from one thread at a time.
final class EventStream: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let paths: [String]
    private let queue: DispatchQueue
    private let latency: CFTimeInterval
    private let handler: @Sendable ([RawEvent]) -> Void

    init(paths: [String], queue: DispatchQueue, latency: CFTimeInterval,
         handler: @escaping @Sendable ([RawEvent]) -> Void) {
        self.paths = paths
        self.queue = queue
        self.latency = latency
        self.handler = handler
    }

    /// Starts delivering events with IDs greater than `since` (pass kFSEventStreamEventIdSinceNow for live only).
    func start(since: FSEventStreamEventId) -> Bool {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes        // paths arrive as CF objects
            | kFSEventStreamCreateFlagUseExtendedData // ...as dictionaries with "path" + "fileID" (inode)
            | kFSEventStreamCreateFlagFileEvents      // per-file instead of per-directory events
            | kFSEventStreamCreateFlagWatchRoot       // tell us if the watched root itself moves/disappears
            | kFSEventStreamCreateFlagNoDefer)        // deliver first event of a burst immediately

        let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, eventIds in
            guard let info else { return }
            let me = Unmanaged<EventStream>.fromOpaque(info).takeUnretainedValue()
            let items = unsafeBitCast(eventPaths, to: NSArray.self)
            var batch: [RawEvent] = []
            batch.reserveCapacity(count)
            for i in 0..<count {
                var path = ""
                var fileID: UInt64?
                if let dict = items[i] as? NSDictionary {
                    path = dict["path"] as? String ?? ""
                    fileID = (dict["fileID"] as? NSNumber)?.uint64Value
                } else if let s = items[i] as? String {
                    path = s
                }
                batch.append(RawEvent(id: eventIds[i], path: path, flags: eventFlags[i], fileID: fileID))
            }
            me.handler(batch)
        }

        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context,
                                          paths as CFArray, since, latency, flags) else { return false }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s); FSEventStreamRelease(s)
            return false
        }
        stream = s
        return true
    }

    /// Flushes pending events synchronously, then tears the stream down.
    func stop() {
        guard let s = stream else { return }
        FSEventStreamFlushSync(s)
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    var latestEventID: FSEventStreamEventId? {
        stream.map { FSEventStreamGetLatestEventId($0) }
    }
}

/// UUID of the FSEvents database for a device. If it changes, stored event IDs are meaningless.
func fseventsUUID(forDevice dev: UInt64) -> String? {
    guard let uuid = FSEventsCopyUUIDForDevice(dev_t(truncatingIfNeeded: Int64(bitPattern: dev))) else { return nil }
    return CFUUIDCreateString(nil, uuid) as String?
}

func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }
