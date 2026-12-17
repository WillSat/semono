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
    let temperatureHistory = TemperatureHistory()
    private var surfaceFlags = Sampler.Flags.none
    private(set) var monitoringTemperature = false
    var onTemperatureMonitorChange: (() -> Void)?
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
        surfaceFlags = Sampler.Flags.forTick(scope: scope, demand: demand)
        apply(interval: interval)
    }

    func setTemperatureMonitorVisible(_ visible: Bool) {
        guard monitoringTemperature != visible else { return }
        monitoringTemperature = visible
        apply(interval: interval, force: true)
        onTemperatureMonitorChange?()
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
        if monitoringTemperature { next.temperature = .all }
        guard force || next != flags || interval != self.interval else { return }
        let hadHelper = flags.needsHelper
        schedule.reconfigure(from: flags, to: next, intervalChanged: interval != self.interval)
        flags = next
        self.interval = interval
        sampler.retainBaselines(for: flags)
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
        sampler = Sampler()
        schedule = SamplingSchedule()
        reschedule()
    }

    func stop() {
        surfaceFlags = .none
        monitoringTemperature = false
        pause()
    }

    private func pause() {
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
            schedule = SamplingSchedule()
            publish(Sampler.Sample())
            return
        }

        // The next deadlines and the sample commit together. Restarting a
        // sleeping loop never makes unrelated readings due.
        let regularInterval = flags.hasFastReadings ? interval : max(SamplingSchedule.slowInterval, interval)
        let hasRegular = flags.hasFastReadings || flags.collectPower || flags.collectFans
        let sharedTick = !monitoringTemperature && hasRegular
        let temperatureInterval = Self.temperatureInterval(regularInterval, sharedTick: sharedTick,
                                                            monitoring: monitoringTemperature)
        loop = Task { [weak self, flags, read, sampler, schedule, snapshot] in
            var working = sampler
            var timing = schedule
            var frame = Sampler.Sample()
            frame.merge(snapshot, for: flags)
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let now = clock.now
                let regularDue = hasRegular && (timing.nextRegular ?? now) <= now
                let due = timing.due(flags, at: now, regularDue: regularDue,
                                     temperatureInterval: temperatureInterval)
                if !due.isEmpty {
                    let sample = await read(&working, due)
                    guard !Task.isCancelled, self != nil else { return }
                    let completed = clock.now
                    if due == flags {
                        frame = sample
                    } else {
                        frame.merge(sample, for: due)
                    }
                    if due.collectPower { timing.lastPower = completed }
                    if due.collectFans { timing.lastFans = completed }
                    if due.temperature != nil {
                        timing.lastTemperature = completed
                        self?.temperatureHistory.record(sample.temperatures, interval: temperatureInterval)
                    }
                    self?.sampler = working
                }
                if regularDue {
                    // A shorter interval or hiding the last fast metric can
                    // leave just a cached slow reading until its expiry.
                    if !flags.hasFastReadings, !due.collectPower, !due.collectFans,
                       let oldest = [timing.lastPower, timing.lastFans].compactMap({ $0 }).min() {
                        timing.nextRegular = oldest + .seconds(SamplingSchedule.slowInterval)
                    } else {
                        timing.nextRegular = clock.now + .seconds(regularInterval)
                    }
                }
                timing.sampled = flags
                self?.schedule = timing
                self?.publish(frame)

                var next = timing.nextRegular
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
    static let slowInterval: TimeInterval = 2
    var sampled = Sampler.Flags.none
    var nextRegular: Instant?
    var lastPower: Instant?
    var lastFans: Instant?
    var lastTemperature: Instant?

    mutating func reconfigure(from old: Sampler.Flags, to next: Sampler.Flags, intervalChanged: Bool) {
        let removed = sampled.subtracting(next)
        sampled = sampled.subtracting(removed)
        if intervalChanged || old.hasFastReadings != next.hasFastReadings ||
            !(next.hasFastReadings || next.collectPower || next.collectFans) {
            nextRegular = nil
        }
        if !next.collectPower { lastPower = nil }
        if !next.collectFans { lastFans = nil }
        if old.temperature != next.temperature { lastTemperature = nil }
    }

    func due(_ flags: Sampler.Flags, at now: Instant, regularDue: Bool,
             temperatureInterval: TimeInterval) -> Sampler.Flags {
        var result = regularDue ? flags : flags.subtracting(sampled)
        if let lastPower, now < lastPower + .seconds(Self.slowInterval) { result.collectPower = false }
        if let lastFans, now < lastFans + .seconds(Self.slowInterval) { result.collectFans = false }
        if let lastTemperature, now < lastTemperature + .seconds(temperatureInterval) {
            result.temperature = nil
        } else {
            result.temperature = flags.temperature
        }
        return result
    }
}
