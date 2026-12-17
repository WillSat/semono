import Foundation
import Testing
@testable import Semono

struct TemperatureTests {
    @Test func readingsExcludeInvalidAndDuplicateSensors() throws {
        let payload = "Tp00=36.5 Tp00=60 Tp04=37.5 Te09=40 Tg0d=42 BAT=32.29 Tg01=nan Tp0a=inf Tg03=-1 Tp0=54 Te33=0 Tp0O=130 Tp02=1=2 junk=31"
        let response = try #require(HelperProtocol.parseResponse("8 temp 2 " + payload))
        let readings = TemperatureReadings(response.payload)
        #expect(readings[.cpu] == 38)
        #expect(readings[.gpu] == 42)
        #expect(readings[.battery] == 32.29)
        #expect(readings.sensors[.cpu]?.map(\.id) == ["Tp00", "Tp04", "Te09"])
        #expect(TemperatureReadings("na") == TemperatureReadings())
        #expect(TemperatureReadings("BAT=32")[.cpu] == nil)
    }

    @Test @MainActor func menuReadoutsAndDemand() {
        let readings = TemperatureReadings("Tp00=39.5 Tg0d=51.4 BAT=32.29")
        let metrics = Sampler.Sample(temperatures: readings)
        for (metric, demand, label, text) in [
            (StatusBarMetric.cpuTemperature, TemperatureDemand.cpu, "CPU", "40°C"),
            (.gpuTemperature, .gpu, "GPU", "51°C"),
            (.batteryTemperature, .battery, "BAT", "32°C")
        ] {
            let readout = metric.readout(from: metrics)
            #expect(readout.top == label)
            #expect(readout.bottom == text)
            #expect(metric.readout(from: .init()).bottom == "—")
            var settings = SamplingDemand(statusBarMetric: metric)
            #expect(Sampler.Flags.forTick(scope: .full, demand: settings).temperature == .all)
            settings.temperatureColumn = false
            #expect(Sampler.Flags.forTick(scope: .full, demand: settings).temperature == demand)
            #expect(Sampler.Flags.forTick(scope: .hudOnly, demand: settings).temperature == nil)
            let single = Sampler.Flags.forTick(scope: .statusBarOnly, demand: settings)
            #expect(single.temperature == demand)
            #expect(single.needsHelper && single.helperCommand == nil)
            #expect(!Sampler.Flags.forTick(scope: .none, demand: settings).needsHelper)
        }
    }

    @Test @MainActor func monitorWorksIndependentlyAndRestoresMenuDemand() async throws {
        let coordinator = SamplingCoordinator(shutdown: {}) { _, flags in
            let value = flags.temperature == .all ? "Tp00=47 Tg0d=42 BAT=32" : "BAT=31"
            return .init(temperatures: .init(value))
        }
        defer { coordinator.stop() }
        let bar = SamplingDemand(statusBarMetric: .batteryTemperature)
        coordinator.configure(scope: .none, demand: bar, interval: 100)
        coordinator.setMonitorVisible(true)
        try await waitFor { coordinator.snapshot.temperatures[.gpu] == 42 }
        coordinator.configure(scope: .statusBarOnly, demand: bar, interval: 100)
        coordinator.setMonitorVisible(false)
        try await waitFor { coordinator.snapshot.temperatures[.battery] == 31 }
        #expect(coordinator.snapshot.temperatures[.gpu] == nil)
        #expect(coordinator.history[.battery].current == 31)
        coordinator.configure(scope: .none, demand: bar, interval: 100)
        #expect(coordinator.snapshot == .init())
    }

    @Test @MainActor func fastHUDKeepsLastTemperatureBetweenReads() async throws {
        let coordinator = SamplingCoordinator(shutdown: {}) { _, flags in
            let first = flags.temperature != nil
            return .init(cpuUsage: first ? 0.1 : 0.2, temperatures: .init(first ? "Tp00=41" : "na"))
        }
        defer { coordinator.stop() }
        coordinator.configure(scope: .full, demand: .init(), interval: 0.1)
        try await waitFor { coordinator.snapshot.cpuUsage == 0.2 }
        #expect(coordinator.snapshot.temperatures[.cpu] == 41)
        #expect(coordinator.history[.cpuTemp].current == 41)
    }

    @MainActor private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }
}
