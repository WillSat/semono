import Combine
import Foundation
import Testing
@testable import Semono

struct SamplingPolicyTests {
    @Test func helperReadsOnlyRequestedSensors() {
        var flags = Sampler.Flags.forTick(scope: .full, demand: SamplingDemand())
        for (gpu, power, disk, command) in [
            (true, true, true, "all" as String?),
            (true, true, false, "gpu+power"),
            (true, false, true, "gpu+disk"),
            (false, true, true, "power+disk"),
            (true, false, false, "gpu"),
            (false, true, false, "power"),
            (false, false, true, "disk"),
            (false, false, false, nil)
        ] {
            flags.collectGPU = gpu
            flags.collectPower = power
            flags.collectStorage = disk
            #expect(flags.helperCommand == command)
        }
    }

    @Test func compressedAndUsageShareOneMemoryReadWithoutSwap() {
        let memory = Sampler.Flags.forTick(scope: .statusBarOnly, demand: .init(statusBarMetric: .memory))
        let compressed = Sampler.Flags.forTick(scope: .statusBarOnly, demand: .init(statusBarMetric: .compressed))
        #expect(memory == compressed)
        #expect(compressed.collectMemory && !compressed.collectSwap && !compressed.needsHelper)
        #expect(!StatusBarVisibility.affectsSampling(hudVisible: true, demand: .init(statusBarMetric: .compressed)))
    }

    @Test func probeOnlyWhenVisibilityChangesDemand() {
        var demand = SamplingDemand(statusBarMetric: .icon)
        #expect(!StatusBarVisibility.affectsSampling(hudVisible: false, demand: demand))
        demand.statusBarMetric = .memory
        #expect(StatusBarVisibility.affectsSampling(hudVisible: false, demand: demand))
        #expect(!StatusBarVisibility.affectsSampling(hudVisible: true, demand: demand))
        demand.memoryColumn = false
        #expect(StatusBarVisibility.affectsSampling(hudVisible: true, demand: demand))
    }
}

@MainActor
struct SamplingCoordinatorTests {
    private let gpu = SamplingDemand(statusBarMetric: .gpu)
    private let cpu = SamplingDemand(statusBarMetric: .cpu)

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !(await condition()), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await condition())
    }

    @Test func changingScopeRejectsAnInFlightReading() async throws {
        let started = ReadCount()
        let release = AsyncStream<Void>.makeStream()
        let finished = ReadCount()
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            if flags.collectGPU {
                _ = await started.next()
                // A non-cooperative read can finish after cancellation.
                await Task.detached {
                    for await _ in release.stream { break }
                }.value
                _ = await finished.next()
                return .init(gpuUsage: 0.42)
            }
            return .init(cpuUsage: 0.7)
        }
        defer { loop.stop(); release.continuation.finish() }
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 100)
        try await waitFor { await started.value == 1 }
        loop.configure(scope: .statusBarOnly, demand: cpu, interval: 100)
        try await waitFor { loop.snapshot.cpuUsage == 0.7 }
        release.continuation.yield()
        try await waitFor { await finished.value == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(loop.snapshot == .init(cpuUsage: 0.7))
        loop.configure(scope: .none, demand: cpu, interval: 100)
        #expect(loop.snapshot == Sampler.Sample())
    }

    @Test func reschedulingIsImmediateAndSnapshotsAreAtomic() async throws {
        let count = ReadCount()
        let loop = SamplingCoordinator(shutdown: {}) { _, _ in
            let n = await count.next()
            return .init(gpuUsage: 0.5, cpuUsage: n == 1 ? 0.6 : 0.7)
        }
        var frames: [Sampler.Sample] = []
        let subscription = loop.$snapshot.dropFirst().sink { frames.append($0) }
        defer { subscription.cancel(); loop.stop() }
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 100)
        try await waitFor { frames.count == 1 }
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 10)
        try await waitFor { frames.count == 2 }
        #expect(frames == [.init(gpuUsage: 0.5, cpuUsage: 0.6), .init(gpuUsage: 0.5, cpuUsage: 0.7)])
        loop.resetAfterWake()
        try await waitFor { await count.value == 3 }
        #expect(frames.count == 2)
    }

    @Test func shortHidesReuseTheChildAndPersistentIdleReleasesIt() async throws {
        var releases = 0
        let loop = SamplingCoordinator(idleDelay: .milliseconds(40), shutdown: { releases += 1 }) { _, _ in
            .init(gpuUsage: 0.2)
        }
        defer { loop.stop() }
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 1)
        try await waitFor { loop.snapshot.gpuUsage != nil }
        loop.configure(scope: .none, demand: gpu, interval: 1)
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(releases == 0)
        loop.configure(scope: .none, demand: gpu, interval: 1)
        try await waitFor { releases == 1 }
        #expect(loop.snapshot == .init())
    }
}

private actor ReadCount {
    private(set) var value = 0
    func next() -> Int {
        value += 1
        return value
    }
}
