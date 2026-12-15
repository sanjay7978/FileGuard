import Darwin
import Foundation
import Synchronization

/// Returns free allocator pages to the system after large one-off work (baseline scans, event bursts, full
/// checkpoint saves). Without this the freed memory stays in the process footprint (measured in Phase 10: after a
/// burst at 100,000 items the footprint stayed ~2× the live data). Uses the supported `malloc_zone_pressure_relief`
/// API; rate-limited so it never runs in a tight loop.
public enum MemoryRelief {
    private static let last = Mutex<ContinuousClock.Instant?>(nil)
    public static let minimumInterval: Duration = .seconds(10)

    /// Releases free pages if at least `minimumInterval` passed since the last release. Returns the bytes released.
    @discardableResult
    public static func releaseIfDue() -> Int {
        let now = ContinuousClock.now
        let due = last.withLock { l -> Bool in
            if let l, now - l < minimumInterval { return false }
            l = now
            return true
        }
        guard due else { return 0 }
        return malloc_zone_pressure_relief(nil, 0)
    }
}
