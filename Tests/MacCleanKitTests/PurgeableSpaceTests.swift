import Foundation
import XCTest

@testable import MacCleanKit

/// #281: the menu bar showed statfs free space (20.76 GB) while System
/// Settings showed 114 GB, because statfs leaves out purgeable space that
/// macOS frees on demand (local snapshots, evictable iCloud files, caches).
final class PurgeableSpaceTests: XCTestCase {
    private let gb: UInt64 = 1_000_000_000

    func testPurgeableIsTheGapBetweenImportantUsageAndStatfsFree() {
        XCTAssertEqual(
            DiskUsage.purgeableBytes(availableForImportantUsage: 114 * gb, statfsFree: 21 * gb),
            93 * gb
        )
    }

    func testPurgeableIsZeroWhenImportantUsageIsNotLarger() {
        XCTAssertEqual(DiskUsage.purgeableBytes(availableForImportantUsage: 10 * gb, statfsFree: 12 * gb), 0)
        XCTAssertEqual(DiskUsage.purgeableBytes(availableForImportantUsage: 12 * gb, statfsFree: 12 * gb), 0)
    }

    func testAddingPurgeableMatchesSystemSettings() {
        let live = DiskUsage(total: 245 * gb, free: 21 * gb)
        let shown = live.addingPurgeable(93 * gb)
        XCTAssertEqual(shown.free, 114 * gb)
        XCTAssertEqual(shown.total, 245 * gb)
        XCTAssertEqual(shown.used, 131 * gb)
    }

    func testAddingPurgeableNeverExceedsTotalOrOverflows() {
        XCTAssertEqual(DiskUsage(total: 100, free: 90).addingPurgeable(50).free, 100)
        XCTAssertEqual(DiskUsage(total: .max, free: .max - 1).addingPurgeable(.max).free, .max)
    }

    func testProbeStartsEmptyAndCachesTheLastReading() async {
        let probe = PurgeableSpaceProbe(read: { 7 * 1_000_000_000 })
        XCTAssertNil(probe.lastKnown)
        let value = await probe.refresh()
        XCTAssertEqual(value, 7 * gb)
        XCTAssertEqual(probe.lastKnown, 7 * gb)
    }

    func testProbeKeepsTheLastValueWhenAReadFails() async {
        let readings = LockedQueue<UInt64?>([5, nil])
        let probe = PurgeableSpaceProbe(read: { readings.next() })
        _ = await probe.refresh()
        let second = await probe.refresh()
        XCTAssertEqual(second, 5)
        XCTAssertEqual(probe.lastKnown, 5)
    }

    /// A wedged read must not pile up more reads behind it: while one is in
    /// flight, refresh returns the cached value straight away.
    func testProbeDoesNotStartASecondReadWhileOneIsStuck() async throws {
        let gate = DispatchSemaphore(value: 0)
        let calls = LockedQueue<UInt64?>([])
        let probe = PurgeableSpaceProbe(read: {
            calls.record()
            gate.wait()
            return 3
        })

        let stuck = Task { await probe.refresh() }
        try await waitUntil { calls.count == 1 }

        let whileStuck = await probe.refresh()
        XCTAssertNil(whileStuck)
        XCTAssertEqual(calls.count, 1)

        gate.signal()
        let finished = await stuck.value
        XCTAssertEqual(finished, 3)
        XCTAssertEqual(probe.lastKnown, 3)
    }

    private func waitUntil(_ condition: @escaping @Sendable () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition())
    }
}

/// Thread-safe scripted readings and call counter for the probe tests.
private final class LockedQueue<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T]
    private var calls = 0

    init(_ items: [T]) { self.items = items }

    func next() -> T {
        lock.lock(); defer { lock.unlock() }
        calls += 1
        return items.removeFirst()
    }

    func record() {
        lock.lock(); defer { lock.unlock() }
        calls += 1
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return calls
    }
}
