import Foundation

/// Volume usage summary from `URLResourceValues` or `statfs`.
public struct DiskUsage: Sendable, Equatable {
    public let total: UInt64
    public let free: UInt64

    public init(total: UInt64, free: UInt64) {
        self.total = total
        self.free = min(free, total) // sanity: free can never exceed total
    }

    /// Build from raw `statfs` fields, where capacities are reported as block
    /// counts that must be scaled by the filesystem block size. The menu-bar
    /// collector reads `statfs("/")` every tick because it is a fast in-kernel
    /// call. It leaves out purgeable space, which ``PurgeableSpaceProbe`` adds
    /// back from a separate, fenced read (#281).
    public static func fromStatfs(blocks: UInt64, availableBlocks: UInt64, blockSize: UInt64) -> DiskUsage {
        DiskUsage(total: blocks &* blockSize, free: availableBlocks &* blockSize)
    }

    /// Space macOS frees on demand (local Time Machine snapshots, iCloud files
    /// it can download again, caches): the gap between the free space Finder
    /// and System Settings show (`volumeAvailableCapacityForImportantUsage`)
    /// and the unallocated blocks `statfs` reports, read at the same moment.
    public static func purgeableBytes(availableForImportantUsage: UInt64, statfsFree: UInt64) -> UInt64 {
        availableForImportantUsage > statfsFree ? availableForImportantUsage - statfsFree : 0
    }

    /// This usage with `purgeable` bytes counted as free, the way System
    /// Settings counts them. Saturates instead of overflowing; `init` clamps
    /// the result to the volume size.
    public func addingPurgeable(_ purgeable: UInt64) -> DiskUsage {
        let (sum, overflow) = free.addingReportingOverflow(purgeable)
        return DiskUsage(total: total, free: overflow ? .max : sum)
    }

    public var used: UInt64 { total >= free ? total - free : 0 }

    /// Fraction of the volume that's in use (0…1).
    public var usedFraction: Double {
        total > 0 ? Double(used) / Double(total) : 0
    }
}
