import Darwin
import Foundation
import os

/// Measures the startup disk's purgeable space off the menu bar's hot path.
///
/// The live free-space number comes from `statfs`, which is fast but leaves
/// out space macOS frees on demand, so the menu bar showed far less than
/// System Settings (#281). The purgeable figure needs
/// `volumeAvailableCapacityForImportantUsage`, which asks the storage
/// services and can be slow. So it is read here, apart from the stats
/// collector: each read runs on its own detached task, at most one at a time,
/// and callers fence it with a timeout. If a read never returns, later
/// refreshes keep returning the last good value instead of queueing more
/// reads, and the menu bar falls back to plain `statfs` until one succeeds.
public final class PurgeableSpaceProbe: Sendable {
    private struct State {
        var lastKnown: UInt64?
        var inFlight = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let read: @Sendable () -> UInt64?

    /// - Parameter read: returns the purgeable byte count, or nil if it could
    ///   not be measured. Defaults to the startup volume.
    public init(read: @escaping @Sendable () -> UInt64? = PurgeableSpaceProbe.readStartupVolume) {
        self.read = read
    }

    /// The most recent successful reading, or nil before the first one.
    public var lastKnown: UInt64? {
        state.withLock { $0.lastKnown }
    }

    /// Take a new reading and return it, or return the last known value at
    /// once while an earlier reading is still running. A failed read keeps
    /// the last known value.
    public func refresh() async -> UInt64? {
        let started = state.withLock { state -> Bool in
            guard !state.inFlight else { return false }
            state.inFlight = true
            return true
        }
        guard started else { return lastKnown }

        let read = self.read
        let value = await Task.detached(priority: .utility) { read() }.value
        return state.withLock { state in
            state.inFlight = false
            if let value { state.lastKnown = value }
            return state.lastKnown
        }
    }

    /// Purgeable bytes on the startup volume: the important-usage free space
    /// minus the `statfs` free blocks, both read now.
    @Sendable
    public static func readStartupVolume() -> UInt64? {
        let root = URL(fileURLWithPath: "/")
        guard let important = try? root.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ).volumeAvailableCapacityForImportantUsage, important > 0 else { return nil }

        var fs = statfs()
        guard statfs("/", &fs) == 0 else { return nil }
        let free = DiskUsage.fromStatfs(
            blocks: UInt64(fs.f_blocks),
            availableBlocks: UInt64(fs.f_bavail),
            blockSize: UInt64(fs.f_bsize)
        ).free
        return DiskUsage.purgeableBytes(availableForImportantUsage: UInt64(important), statfsFree: free)
    }
}
