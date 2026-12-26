import AppKit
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
        demand.statusBarMetric = .cpuTemperature
        #expect(!StatusBarVisibility.affectsSampling(hudVisible: false, demand: demand, monitorVisible: true))
        #expect(StatusBarVisibility.affectsSampling(hudVisible: false, demand: demand))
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

    @Test func monitorOnlyColumnsDoNotFollowFastMenuOrRunAfterClose() async throws {
        let log = ReadLog()
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            await log.record(flags)
            return .init(cpuUsage: 0.5, memoryUsage: flags.collectMemory ? 0.6 : nil)
        }
        defer { loop.stop() }
        loop.configure(scope: .statusBarOnly, demand: cpu, interval: 0.1)
        loop.setMonitorVisible(true)
        try await waitFor { await log.calls.count >= 3 }
        let reads = await log.calls
        #expect(reads.filter(\.collectMemory).count == 1)
        #expect(reads.filter(\.collectGPU).count == 1)
        #expect(reads.filter(\.collectPower).count == 1)
        #expect(reads.filter(\.collectNetwork).count == 1)
        #expect(reads.filter(\.collectSwap).count == 1)
        #expect(reads.filter(\.collectFans).count == 1)
        #expect(reads.filter(\.collectStorage).count == 1)
        #expect(loop.history[.memory].current == 60)
        loop.setMonitorVisible(false)
        #expect(loop.history[.memory].current == nil)
        #expect(loop.history[.memory].samples(endingAt: loop.history.end, duration: 60).count == 1)
        loop.configure(scope: .none, demand: cpu, interval: 0.1)
        let stopped = await log.calls.count
        try await Task.sleep(for: .milliseconds(220))
        #expect(await log.calls.count == stopped)
    }

    @Test func onlySlowMetricsDoNotWakeAtTheFastHUDInterval() async throws {
        let log = ReadLog()
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            await log.record(flags)
            return .init(powerUsage: 8, fans: .init("1 1200 na"))
        }
        defer { loop.stop() }
        let slow = SamplingDemand(computeColumn: false, temperatureColumn: false, fanColumn: true,
                                  memoryColumn: false, storageColumn: false, networkColumn: false,
                                  statusBarMetric: .pwr)
        loop.configure(scope: .full, demand: slow, interval: 0.1)
        try await waitFor { loop.snapshot.powerUsage == 8 }
        try await Task.sleep(for: .milliseconds(360))
        #expect(await log.calls.count == 1)
        loop.configure(scope: .statusBarOnly, demand: slow, interval: 0.1)
        try await waitFor { loop.snapshot.fans.count == nil }
        #expect(loop.snapshot.powerUsage == 8)
        #expect(await log.calls.count == 1)
    }

    @Test func fastTicksKeepSlowReadingsUntilTheirNextAttempt() async throws {
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            .init(cpuUsage: flags.collectPower ? 0.1 : 0.2,
                  powerUsage: flags.collectPower ? 6 : nil,
                  fans: flags.collectFans ? .init("1 900 na") : .init())
        }
        defer { loop.stop() }
        let demand = SamplingDemand(temperatureColumn: false, fanColumn: true,
                                    storageColumn: false, networkColumn: false)
        loop.configure(scope: .full, demand: demand, interval: 0.1)
        try await waitFor { loop.snapshot.cpuUsage == 0.2 }
        #expect(loop.snapshot.powerUsage == 6)
        #expect(loop.snapshot.fans.firstRPM == 900)

        let both = Sampler.Flags.forTick(scope: .full, demand: demand)
        let first = ContinuousClock.now
        let schedule = SamplingSchedule(sampled: both, lastPower: first, lastFans: first)
        let before = schedule.due(both, at: first + .milliseconds(999), regularDue: true, temperatureInterval: 3)
        #expect(before.helperCommand == "gpu")
        #expect(!before.collectFans)
        let second = schedule.due(both, at: first + .seconds(1), regularDue: true, temperatureInterval: 3)
        #expect(second.helperCommand == "gpu+power")
        #expect(!second.collectFans)
        #expect(schedule.nextSlowExpiry == first + .seconds(1))
        let due = schedule.due(both, at: first + .seconds(2), regularDue: true, temperatureInterval: 3)
        #expect(due == both)
        var frame = loop.snapshot
        frame.merge(.init(), for: due)
        #expect(frame.powerUsage == nil && frame.fans.firstRPM == nil)
    }

    @Test func changingToolsAndNetworkDoesNotRepeatOtherReads() async throws {
        let log = ReadLog()
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            await log.record(flags)
            return .init(cpuUsage: flags.collectCPU ? 0.54 : nil,
                         networkType: flags.collectNetwork ? "WiFi" : nil,
                         temperatures: flags.temperature == nil ? .init() : .init("Tp00=45"))
        }
        defer { loop.stop() }
        var demand = SamplingDemand(storageColumn: false)
        loop.configure(scope: .full, demand: demand, interval: 100)
        try await waitFor { loop.snapshot.cpuUsage == 0.54 }
        for open in [true, false, true, false] {
            loop.setMonitorVisible(open)
            try await Task.sleep(for: .milliseconds(15))
        }
        var extras = Sampler.Flags.none
        extras.collectFans = true
        extras.collectStorage = true
        #expect(await log.calls.dropFirst().allSatisfy { $0 == extras })
        let beforeChange = await log.calls.count
        loop.networkPathChanged()
        try await waitFor { await log.calls.count > beforeChange }
        let networkOnly = Sampler.Flags.forTick(scope: .statusBarOnly, demand: .init(statusBarMetric: .network))
        #expect(await log.calls.last == networkOnly)
        #expect(loop.snapshot.cpuUsage == 0.54)
        #expect(loop.snapshot.temperatures[.cpu] == 45)
        demand.temperatureColumn = false
        loop.configure(scope: .full, demand: demand, interval: 100)
        try await waitFor { loop.snapshot.temperatures[.cpu] == nil }
        loop.setMonitorVisible(true)
        try await waitFor { loop.snapshot.temperatures[.cpu] == 45 }
        var temperatureOnly = extras
        temperatureOnly.temperature = .all
        #expect(await log.calls.last == temperatureOnly)
        #expect(loop.snapshot.networkType == "WiFi")
        #expect(loop.snapshot.cpuUsage == 0.54)
    }

    @Test func launchDuringDarkWakeLeavesHistoryEmptyUntilDisplayWakes() async throws {
        var state = SamplingSleepState(hasAwakeDisplay: { false })
        let log = ReadLog()
        let loop = SamplingCoordinator(shutdown: {}) { _, flags in
            await log.record(flags)
            return .init(cpuUsage: 0.42)
        }
        defer { loop.stop() }
        loop.setSuspended(state.suspended)
        loop.configure(scope: .statusBarOnly, demand: cpu, interval: 0.1)
        #expect(loop.suspended)
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.willSleepNotification,
                      NSWorkspace.didWakeNotification] {
            state.receive(event)
            loop.setSuspended(state.suspended)
            #expect(loop.suspended)
        }
        try await Task.sleep(for: .milliseconds(150))
        #expect(await log.calls.isEmpty)
        #expect(loop.history[.cpu].samples(endingAt: Date().timeIntervalSince1970, duration: 60).isEmpty)

        state.receive(NSWorkspace.screensDidWakeNotification)
        loop.setSuspended(state.suspended)
        try await waitFor { loop.history[.cpu].current == 42 }
    }

    @Test func systemWakeRechecksDisplaysEvenWithoutDisplaySleepNotification() {
        var awake = true
        var state = SamplingSleepState(hasAwakeDisplay: { awake })
        #expect(!state.suspended)
        state.receive(NSWorkspace.willSleepNotification)
        awake = false
        state.receive(NSWorkspace.didWakeNotification)
        #expect(state.suspended)
        awake = true
        state.receive(NSWorkspace.didWakeNotification)
        #expect(!state.suspended)
    }

    @Test func displayWakeBeforeSystemWakeWaitsForBoth() {
        var state = SamplingSleepState(hasAwakeDisplay: { true })
        state.receive(NSWorkspace.screensDidSleepNotification)
        #expect(state.suspended)
        state.receive(NSWorkspace.willSleepNotification)
        state.receive(NSWorkspace.screensDidWakeNotification)
        #expect(state.suspended)
        state.receive(NSWorkspace.didWakeNotification)
        #expect(!state.suspended)
    }

    @Test func displaySleepStopsToolsAndRestoresCurrentDemand() async throws {
        var shutdowns = 0
        let log = ReadLog()
        let loop = SamplingCoordinator(shutdown: { shutdowns += 1 }) { _, flags in
            await log.record(flags)
            return .init(gpuUsage: flags.collectGPU ? 0.42 : nil, cpuUsage: flags.collectCPU ? 0.7 : nil)
        }
        defer { loop.stop() }
        loop.configure(scope: .statusBarOnly, demand: gpu, interval: 0.1)
        loop.setMonitorVisible(true)
        try await waitFor { loop.snapshot.gpuUsage == 0.42 }
        loop.setSuspended(true)
        #expect(shutdowns == 1)
        #expect(loop.snapshot == .init())
        loop.configure(scope: .statusBarOnly, demand: cpu, interval: 0.1)
        try await Task.sleep(for: .milliseconds(250))
        #expect(await log.calls.count == 1)
        loop.setSuspended(false)
        try await waitFor { loop.snapshot.cpuUsage == 0.7 }
        #expect(loop.snapshot.gpuUsage == 0.42)
        #expect(await log.calls.last?.temperature == .all)
        loop.setMonitorVisible(false)
        try await waitFor { loop.snapshot.gpuUsage == nil }
        #expect(loop.snapshot.cpuUsage == 0.7)
        #expect(PointerMonitor.interval == 0.1)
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

private actor ReadLog {
    private(set) var calls = [Sampler.Flags]()
    func record(_ flags: Sampler.Flags) { calls.append(flags) }
}
