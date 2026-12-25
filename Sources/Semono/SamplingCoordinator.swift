import Combine
import Foundation
import Network

/// Owns scheduling and commits both the readings and their rate baselines
/// together. Every schedule has its own task. A superseded task can finish
/// a system call, but can no longer update either piece of state.
@MainActor
final class SamplingCoordinator: ObservableObject {
    typealias Read = @Sendable (inout Sampler, Sampler.Flags) async -> Sampler.Sample

    @Published private(set) var snapshot = Sampler.Sample()
    private var sampler = Sampler()
    private var flags = Sampler.Flags.none
    private var schedule = SamplingSchedule()
    @Published private(set) var suspended = false
    let history = MonitorHistory()
    private var surfaceFlags = Sampler.Flags.none
    private(set) var monitorVisible = false
    var onMemorySample: ((Double, Date) -> Void)?
    var onPowerSample: ((Double?, TimeInterval) -> Void)?
    var onMonitorChange: (() -> Void)?
    private var interval = TimeInterval(SettingsStore.Defaults.refreshInterval)
    private var loop: Task<Void, Never>?
    private var helperRelease: Task<Void, Never>?
    private var pathMonitor: NWPathMonitor?
    private var receivedInitialPath = false
    private let read: Read
    private let shutdown: () -> Void
    private let idleDelay: Duration

    init(
        idleDelay: Duration = .seconds(2),
        shutdown: @escaping () -> Void = { StatsHelper.shared.shutdown() },
        read: @escaping Read = { sampler, flags in await sampler.sampleOnce(flags: flags) }
    ) {
        self.idleDelay = idleDelay
        self.shutdown = shutdown
        self.read = read
    }

    func configure(scope: SamplingScope, demand: SamplingDemand, interval: TimeInterval) {
        let previous = surfaceFlags
        surfaceFlags = Sampler.Flags.forTick(scope: scope, demand: demand)
        if previous != surfaceFlags && monitorVisible {
            if SamplingSchedule.minimumInterval(for: previous) != SamplingSchedule.minimumInterval(for: surfaceFlags) {
                schedule.nextRegular = nil
            }
            apply(interval: interval, force: true)
        } else {
            apply(interval: interval)
        }
    }

    func setMonitorVisible(_ visible: Bool) {
        guard monitorVisible != visible else { return }
        monitorVisible = visible
        apply(interval: interval, force: true)
        onMonitorChange?()
    }

    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        if value {
            pause()
        } else {
            apply(interval: interval, force: true)
        }
    }

    private func apply(interval: TimeInterval, force: Bool = false) {
        guard !suspended else {
            self.interval = interval
            return
        }
        var next = surfaceFlags
        if monitorVisible {
            next.temperature = .all
            next.collectCPU = true
            next.collectGPU = true
            next.collectMemory = true
            next.collectPower = true
            next.collectNetwork = true
            next.collectStorage = true
            next.collectSwap = true
            next.collectFans = true
        }
        guard force || next != flags || interval != self.interval else { return }
        if flags.collectPower && !next.collectPower { onPowerSample?(nil, 1) }
        let hadHelper = flags.needsHelper
        schedule.reconfigure(from: flags, to: next, intervalChanged: interval != self.interval)
        flags = next
        self.interval = interval
        sampler.retainBaselines(for: flags)
        history.retainCurrent(for: flags)
        updatePathMonitor()
        reschedule()

        if flags.needsHelper {
            helperRelease?.cancel()
            helperRelease = nil
        } else if hadHelper {
            // A brief pointer hover should not tear down and respawn the child.
            helperRelease = Task { [weak self, idleDelay] in
                try? await Task.sleep(for: idleDelay)
                guard !Task.isCancelled else { return }
                self?.shutdown()
                self?.helperRelease = nil
            }
        }
    }

    func resetAfterWake() {
        history.interrupt()
        sampler = Sampler()
        schedule = SamplingSchedule()
        reschedule()
    }

    func stop() {
        surfaceFlags = .none
        monitorVisible = false
        pause()
    }

    private func pause() {
        onPowerSample?(nil, 1)
        history.interrupt()
        loop?.cancel()
        loop = nil
        helperRelease?.cancel()
        helperRelease = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        flags = .none
        schedule = SamplingSchedule()
        sampler = Sampler()
        shutdown()
        publish(Sampler.Sample())
    }

    private func reschedule() {
        loop?.cancel()
        loop = nil
        guard !flags.isEmpty else {
            history.interrupt()
            schedule = SamplingSchedule()
            publish(Sampler.Sample())
            return
        }

        // The next deadlines and the sample commit together. Restarting a
        // sleeping loop never makes unrelated readings due.
        let regularInterval = max(interval, SamplingSchedule.minimumInterval(for: surfaceFlags))
        let hasRegular = surfaceFlags.hasFastReadings || surfaceFlags.collectPower || surfaceFlags.collectFans
        let sharedTick = hasRegular
        let temperatureInterval = Self.temperatureInterval(regularInterval, sharedTick: sharedTick,
                                                           monitoring: monitorVisible && !hasRegular)
        loop = Task { [weak self, flags, read, sampler, schedule, snapshot, monitorVisible, surfaceFlags] in
            var working = sampler
            var timing = schedule
            var frame = Sampler.Sample()
            frame.merge(snapshot, for: flags)
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let now = clock.now
                let regularDue = hasRegular && (timing.nextRegular ?? now) <= now
                var due = timing.due(flags, at: now, regularDue: regularDue,
                                     temperatureInterval: temperatureInterval)
                // Monitor-only readings ride the existing temperature tick.
                // A 100 ms HUD must not poll hidden columns ten times a second.
                if monitorVisible {
                    let tick = due.temperature != nil
                    if !surfaceFlags.collectNetwork { due.collectNetwork = tick || !timing.sampled.collectNetwork }
                    if !surfaceFlags.collectStorage { due.collectStorage = tick || !timing.sampled.collectStorage }
                    if !surfaceFlags.collectSwap { due.collectSwap = tick || !timing.sampled.collectSwap }
                    if !surfaceFlags.collectFans {
                        due.collectFans = (tick || !timing.sampled.collectFans) && timing.canReadFans(at: now)
                    }
                    if !surfaceFlags.collectCPU { due.collectCPU = tick || !timing.sampled.collectCPU }
                    if !surfaceFlags.collectGPU { due.collectGPU = tick || !timing.sampled.collectGPU }
                    if !surfaceFlags.collectMemory { due.collectMemory = tick || !timing.sampled.collectMemory }
                    if !surfaceFlags.collectPower {
                        due.collectPower = (tick || !timing.sampled.collectPower) && timing.canReadPower(at: now)
                    }
                }
                if !due.isEmpty {
                    let sample = await read(&working, due)
                    guard !Task.isCancelled, self != nil else { return }
                    let completed = clock.now
                    if due == flags {
                        frame = sample
                    } else {
                        frame.merge(sample, for: due)
                    }
                    if due.collectPower {
                        timing.lastPower = completed
                        self?.onPowerSample?(sample.powerUsage, surfaceFlags.collectPower ? max(1, regularInterval) : temperatureInterval)
                    }
                    if due.collectFans { timing.lastFans = completed }
                    if due.temperature != nil {
                        timing.lastTemperature = completed
                    }
                    let date = Date()
                    if due.collectMemory, let usage = sample.memoryUsage {
                        self?.onMemorySample?(usage, date)
                    }
                    self?.history.record(sample, flags: due, interval: monitorVisible ? temperatureInterval : regularInterval,
                                         temperatureInterval: temperatureInterval, visible: monitorVisible, date: date)
                    self?.sampler = working
                }
                if regularDue {
                    // A shorter interval or hiding the last fast metric can
                    // leave just a cached slow reading until its expiry.
                    if !surfaceFlags.hasFastReadings, !monitorVisible, !due.collectPower, !due.collectFans,
                       let expiry = timing.nextSlowExpiry {
                        timing.nextRegular = expiry
                    } else {
                        timing.nextRegular = clock.now + .seconds(regularInterval)
                    }
                }
                timing.sampled = flags
                self?.schedule = timing
                self?.publish(frame)

                var next = hasRegular ? timing.nextRegular : nil
                if !sharedTick, flags.temperature != nil, let last = timing.lastTemperature {
                    let temperature = last + .seconds(temperatureInterval)
                    next = min(next ?? temperature, temperature)
                }
                guard let next else { return }
                do {
                    try await clock.sleep(until: next, tolerance: .seconds(min(regularInterval * 0.2, 0.5)))
                } catch { return }
            }
        }
    }

    static func temperatureInterval(_ interval: TimeInterval, sharedTick: Bool, monitoring: Bool) -> TimeInterval {
        if monitoring { return 3 }
        return sharedTick ? ceil(3 / interval) * interval : max(3, interval)
    }

    private func publish(_ sample: Sampler.Sample) {
        if sample != snapshot { snapshot = sample }
    }

    func networkPathChanged() {
        guard flags.collectNetwork else { return }
        sampler.invalidateConnectionCache()
        schedule.sampled.collectNetwork = false
        reschedule()
    }

    private func updatePathMonitor() {
        guard flags.collectNetwork else {
            pathMonitor?.cancel()
            pathMonitor = nil
            return
        }
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        receivedInitialPath = false
        monitor.pathUpdateHandler = { [weak self, weak monitor] _ in
            Task { @MainActor in
                guard let self, let monitor, self.pathMonitor === monitor else { return }
                // The first callback describes the current path, which the
                // initial sample already resolves. Don't interrupt that read.
                guard self.receivedInitialPath else {
                    self.receivedInitialPath = true
                    return
                }
                self.networkPathChanged()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.semono.app.network-path", qos: .utility))
    }
}

/// State from the last committed read. A new path, column or tool can request
/// an immediate partial sample without disturbing the other deadlines.
struct SamplingSchedule {
    typealias Instant = ContinuousClock.Instant
    private static let powerInterval: TimeInterval = 1
    private static let fanInterval: TimeInterval = 2

    static func minimumInterval(for flags: Sampler.Flags) -> TimeInterval {
        if flags.hasFastReadings { return 0 }
        return flags.collectPower ? powerInterval : fanInterval
    }

    var nextSlowExpiry: Instant? {
        let power = lastPower.map { $0 + .seconds(Self.powerInterval) }
        let fans = lastFans.map { $0 + .seconds(Self.fanInterval) }
        return [power, fans].compactMap { $0 }.min()
    }

    var sampled = Sampler.Flags.none
    var nextRegular: Instant?
    var lastPower: Instant?
    var lastFans: Instant?
    var lastTemperature: Instant?

    mutating func reconfigure(from old: Sampler.Flags, to next: Sampler.Flags, intervalChanged: Bool) {
        let removed = sampled.subtracting(next)
        sampled = sampled.subtracting(removed)
        if intervalChanged || Self.minimumInterval(for: old) != Self.minimumInterval(for: next) ||
            !(next.hasFastReadings || next.collectPower || next.collectFans) {
            nextRegular = nil
        }
        if !next.collectPower { lastPower = nil }
        if !next.collectFans { lastFans = nil }
        if old.temperature != next.temperature { lastTemperature = nil }
    }

    func canReadPower(at now: Instant) -> Bool {
        lastPower.map { now >= $0 + .seconds(Self.powerInterval) } ?? true
    }

    func canReadFans(at now: Instant) -> Bool {
        lastFans.map { now >= $0 + .seconds(Self.fanInterval) } ?? true
    }

    func due(_ flags: Sampler.Flags, at now: Instant, regularDue: Bool,
             temperatureInterval: TimeInterval) -> Sampler.Flags {
        var result = regularDue ? flags : flags.subtracting(sampled)
        if !canReadPower(at: now) { result.collectPower = false }
        if !canReadFans(at: now) { result.collectFans = false }
        if let lastTemperature, now < lastTemperature + .seconds(temperatureInterval) {
            result.temperature = nil
        } else {
            result.temperature = flags.temperature
        }
        return result
    }
}
