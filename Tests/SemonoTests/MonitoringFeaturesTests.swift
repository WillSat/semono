import Foundation
import Testing
@testable import Semono

struct MonitoringFeaturesTests {
    @Test func displaySelectionPreservesDisconnectedScreensAndRespectsPointer() {
        let screens = ["main", "left", "right"]
        let initial = DisplaySelection("")
        #expect(initial.targets(connected: screens, following: false, pointer: "right") == ["main"])
        let two = DisplaySelection(initial.toggling("left", connected: screens))
        #expect(two.saved == ["main", "left"])
        #expect(two.targets(connected: screens, following: true, pointer: "right") == ["right"])
        let left = DisplaySelection(two.toggling("main", connected: screens))
        #expect(left.toggling("left", connected: screens) == "left")
        #expect(left.targets(connected: ["main"], following: false, pointer: nil).isEmpty)
        #expect(left.targets(connected: screens.reversed(), following: false, pointer: nil) == ["left"])
        #expect(left.targets(connected: [], following: true, pointer: nil).isEmpty)
    }

    @Test func proximityNeverHidesAnOverlayOnAnAdjacentDisplay() {
        let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let hud = CGRect(x: -232, y: 0, width: 232, height: 43)
        func hidden(_ x: Double, wasHidden: Bool = false) -> Bool {
            HUDProximity.shouldHide(pointer: CGPoint(x: x, y: 20), screen: screen, hud: hud, wasHidden: wasHidden)
        }
        #expect(hidden(-1))
        #expect(!hidden(0, wasHidden: true))
        #expect(!hidden(1))
        #expect(!hidden(-262))
        #expect(hidden(-262, wasHidden: true))
        #expect(!hidden(-281, wasHidden: true))
    }

    @Test func cursorFindsClosestReadingButNeverBridgesSleep() {
        let series = MonitorSeries()
        series.record(0, time: 10, interval: 3)
        series.record(15, time: 13, interval: 3)
        series.interrupt()
        series.record(20, time: 18, interval: 3)
        let points = series.samples(endingAt: 20, duration: 60)
        #expect(MonitorSeries.value(at: 9, in: points, duration: 60) == nil)
        #expect(MonitorSeries.value(at: 10.5, in: points, duration: 60) == 0)
        #expect(MonitorSeries.value(at: 12, in: points, duration: 60) == 15)
        #expect(MonitorSeries.value(at: 16, in: points, duration: 60) == nil)
        #expect(MonitorSeries.value(at: 18, in: points, duration: 60) == 20)
        let minutes = series.samples(endingAt: 120, duration: 3600)
        #expect(MonitorSeries.value(at: 59, in: minutes, duration: 3600) == 35.0 / 3)
        #expect(MonitorSeries.value(at: 60, in: minutes, duration: 3600) == nil)
    }

    @Test @MainActor func historyHandlesAbsentAndStoppedFansAndOnlyRecordsRequestedFields() {
        let history = MonitorHistory()
        var flags = Sampler.Flags.none
        flags.collectFans = true
        flags.collectMemory = true
        flags.collectStorage = true
        flags.collectNetwork = true
        flags.collectSwap = true
        let sample = Sampler.Sample(downloadSpeed: 32, uploadSpeed: 4, compressedBytes: 55, swapBytes: 2_500_000_000,
                                    diskReadSpeed: 1, diskWriteSpeed: 2, fans: .init("1 0 na"))
        history.record(sample, flags: flags, interval: 1, temperatureInterval: 3, visible: true)
        #expect(history[.fan1].current == 0)
        #expect(history[.fan2].current == nil)
        #expect(history[.read].current == 1)
        #expect(history[.write].current == 2)
        #expect(history[.download].current == 32)
        #expect(history[.upload].current == 4)
        #expect(history[.compressed].current == 55)
        #expect(history[.swap].current == 2_500_000_000)
        history.retainCurrent(for: .none)
        history.record(sample, flags: .none, interval: 1, temperatureInterval: 3, visible: false)
        #expect(MonitorMetric.allCases.allSatisfy { history[$0].current == nil })
        #expect(history[.download].samples(endingAt: history.end, duration: 60).count == 1)
    }

    @Test func batteryHandlesSignedCurrentAndMissingEstimates() {
        let b = BatteryReading(["CurrentCapacity": 75, "MaxCapacity": 100, "ExternalConnected": false,
                                "Voltage": 12000, "InstantAmperage": NSNumber(value: UInt64.max - 999),
                                "BatteryData": ["NominalChargeCapacity": 4500, "DesignCapacity": 5000],
                                "CycleCount": 34, "AvgTimeToEmpty": 65535])
        #expect(b.watts == -12 && b.level == 0.75 && b.health == 0.9)
        #expect(b.cycles == 34 && b.minutes == nil && b.state == "Discharging")
        let charging = BatteryReading(["IsCharging": true, "AvgTimeToFull": 42, "AvgTimeToEmpty": 20,
                                       "Voltage": 10000, "Amperage": 1200])
        #expect(charging.watts == 12 && charging.minutes == 42)
        #expect(charging.level == nil && charging.health == nil)
        #expect(BatteryReading([:]).watts == nil)
    }

    @Test func batteryPrefersValidFallbacksAndSuppressesStaleACRuntime() {
        let b = BatteryReading(["ExternalConnected": false, "AvgTimeToEmpty": 65535, "TimeRemaining": 123,
                                "NominalChargeCapacity": 0, "AppleRawMaxCapacity": 4000, "DesignCapacity": 5000])
        #expect(b.minutes == 123 && b.health == 0.8)
        #expect(BatteryReading(["IsCharging": true, "AvgTimeToFull": 0, "TimeRemaining": 19]).minutes == 19)
        #expect(BatteryReading(["ExternalConnected": true, "TimeRemaining": 55]).minutes == nil)
        #expect(BatteryReading(["NominalChargeCapacity": 0, "DesignCapacity": 5000]).health == nil)
    }

    @Test func processCPUIsPerCoreAndTopFiveExcludesUnmeasuredCPU() {
        func row(_ id: Int32, _ started: UInt64 = 10, _ ticks: UInt64 = 50, _ time: UInt64 = 100) -> ProcessReading {
            ProcessReading(id: id, started: started, name: "app", footprint: UInt64(id),
                           cpuTicks: ticks, timestamp: time)
        }
        let sample = row(1, 10, 250, 200)
        #expect(sample.usage(since: row(1)) == 200)
        #expect(sample.usage(since: row(1, 7)) == nil)
        #expect(sample.usage(since: row(1, 10, 500)) == nil)
        #expect(sample.usage(since: sample) == nil)
        var list = [Int32: ProcessReading]()
        for id in Int32(1)...7 {
            list[id] = row(id)
            if id != 1 { list[id]?.cpu = Double(10 - id) }
        }
        #expect(ProcessReading.top(list, byMemory: false).map(\.id) == [2, 3, 4, 5, 6])
        #expect(ProcessReading.top(list, byMemory: true).map(\.id) == [7, 6, 5, 4, 3])
    }

    @Test func sustainedAlertsResetAcrossInterruptionsAndDoNotRepeat() {
        #expect(SettingsStore.Defaults.alertsEnabled)
        var rule = SustainedReading()
        func observe(_ high: Bool, at now: Double, interval: Double) -> Bool {
            rule.observe(high, at: now, interval: interval)
        }
        for second in 0...45 { #expect(!observe(true, at: Double(second), interval: 1)) }
        for second in 100...159 { #expect(!observe(true, at: Double(second), interval: 1)) }
        #expect(observe(true, at: 160, interval: 1))
        #expect(!observe(true, at: 161, interval: 1))
        #expect(!observe(false, at: 162, interval: 1))
        #expect(!observe(true, at: 163, interval: 1))
    }
}
