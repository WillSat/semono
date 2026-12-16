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
    private var flags = Sampler.Flags.forTick(scope: .none, demand: SamplingDemand())
    let temperatureHistory = TemperatureHistory()
    private var surfaceFlags = Sampler.Flags.forTick(scope: .none, demand: SamplingDemand())
    private var monitoringTemperature = false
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
    }

    private func apply(interval: TimeInterval, force: Bool = false) {
        var next = surfaceFlags
        if monitoringTemperature { next.temperature = .all }
        guard force || next != flags || interval != self.interval else { return }
        let hadHelper = flags.needsHelper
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
        reschedule()
    }

    func stop() {
        loop?.cancel()
        loop = nil
        helperRelease?.cancel()
        helperRelease = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        flags = .forTick(scope: .none, demand: SamplingDemand())
        surfaceFlags = flags
        monitoringTemperature = false
        sampler = Sampler()
        shutdown()
        publish(Sampler.Sample())
    }

    private func reschedule() {
        loop?.cancel()
        loop = nil
        guard !flags.isEmpty else {
            publish(Sampler.Sample())
            return
        }

        // One loop serializes helper requests. The monitor can refresh every
        // three seconds without accelerating expensive, unrelated HUD reads.
        var regular = flags
        regular.temperature = nil
        let sharedTick = !monitoringTemperature && !regular.isEmpty
        let temperatureInterval = Self.temperatureInterval(interval, sharedTick: sharedTick,
                                                            monitoring: monitoringTemperature)
        loop = Task { [weak self, flags, interval, read, sampler, regular] in
            var working = sampler
            let clock = ContinuousClock()
            var nextRegular = regular.isEmpty ? nil : clock.now
            var nextTemperature = flags.temperature == nil ? nil : clock.now
            var frame = Sampler.Sample()
            while !Task.isCancelled {
                let now = clock.now
                let regularDue = nextRegular.map { $0 <= now } ?? false
                let temperatureDue = nextTemperature.map { $0 <= now } ?? false
                var due = regularDue ? regular : Sampler.Flags.forTick(scope: .none, demand: SamplingDemand())
                if temperatureDue { due.temperature = flags.temperature }
                let sample = await read(&working, due)
                guard !Task.isCancelled, self != nil else { return }
                let completed = clock.now
                let previous = frame.temperatures
                if regularDue {
                    frame = sample
                    nextRegular = completed + .seconds(interval)
                }
                frame.temperatures = temperatureDue ? sample.temperatures : previous
                if temperatureDue {
                    self?.temperatureHistory.record(sample.temperatures, interval: temperatureInterval)
                    nextTemperature = completed + .seconds(temperatureInterval)
                }
                self?.sampler = working
                self?.publish(frame)
                // A closed tool does not need a separate wakeup for temperature.
                let next: ContinuousClock.Instant
                if let regular = nextRegular {
                    next = sharedTick ? regular : min(regular, nextTemperature ?? regular)
                } else if let temperature = nextTemperature {
                    next = temperature
                } else {
                    return
                }
                do {
                    try await clock.sleep(until: next, tolerance: .seconds(min(interval * 0.2, 0.5)))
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
                self.sampler.invalidateConnectionCache()
                self.reschedule()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.semono.app.network-path", qos: .utility))
    }
}
