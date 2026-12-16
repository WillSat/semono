import Foundation
import Testing
@testable import Semono

struct MemoryMonitorTests {
    @Test func usedAndSwapFractions() {
        let snapshot = MemoryMonitorSnapshot(
            totalBytes: 16_000_000_000,
            appBytes: 4_000_000_000,
            wiredBytes: 2_000_000_000,
            compressedBytes: 1_000_000_000,
            cachedBytes: 5_000_000_000,
            freeBytes: 4_000_000_000,
            swapUsedBytes: 1_000_000_000,
            swapTotalBytes: 2_000_000_000,
            pressureLevel: 1,
            processes: [],
            timestamp: Date()
        )

        #expect(snapshot.usedBytes == 7_000_000_000)
        #expect(abs(snapshot.usedFraction - 0.4375) < 0.0001)
        #expect(abs(snapshot.swapFraction - 0.5) < 0.0001)
        #expect(snapshot.categories.count == 5)
        #expect(snapshot.categories.reduce(0) { $0 + $1.bytes } == snapshot.totalBytes)
    }

    @Test func missingSwapIsUnavailable() {
        let snapshot = MemoryMonitorSnapshot(
            totalBytes: 16_000_000_000,
            appBytes: 0,
            wiredBytes: 0,
            compressedBytes: 0,
            cachedBytes: 0,
            freeBytes: 16_000_000_000,
            swapUsedBytes: nil,
            swapTotalBytes: nil,
            pressureLevel: nil,
            processes: [],
            timestamp: Date()
        )
        #expect(snapshot.swapFraction == 0)
        #expect(snapshot.usedFraction == 0)
    }
}

struct MemoryRankingTests {
    @Test func ranksAfterReadingAllEligibleAppsAndOnlyFallsBackWhenNeeded() {
        var fallback: [Int32] = []
        let result = MemoryMonitorSampler.topApps(
            pids: Array(Int32(1)...100),
            footprint: { $0 == 1 ? nil : UInt64($0) },
            rss: { fallback.append($0); return 101 }
        )
        #expect(fallback == [1])
        #expect(result.map(\.pid) == [1, 100, 99, 98, 97, 96, 95, 94, 93, 92])
    }

    @Test func skipsVanishedProcessesAndBreaksTiesByPid() {
        let result = MemoryMonitorSampler.topApps(
            pids: [-1, 0, 3, 2, 1], footprint: { $0 == 2 ? nil : 100 }, rss: { _ in nil }
        )
        #expect(result.map(\.pid) == [1, 3])
    }
}
