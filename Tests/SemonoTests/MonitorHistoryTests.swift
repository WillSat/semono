import Foundation
import Testing
@testable import Semono

struct MonitorHistoryTests {
    @Test func boundsADayOfSamplesAndKeepsPeaks() throws {
        let series = MonitorSeries()
        series.setPersistence(true)
        for second in 0...90000 {
            series.record(second == 7001 ? 99 : 12, time: Double(second), interval: 1)
        }
        let day = series.samples(endingAt: 90000, duration: 86400)
        #expect(day.count == 145)
        #expect(day.first?.start == 3600)
        #expect(day.last?.end == 90000)
        #expect(day.map(\.maximum).max() == 99)
        #expect(day.reduce(0) { $0 + $1.count } == 86401)
        #expect(series.samples(endingAt: 90000, duration: 900).count == 901)
        #expect(series.samples(endingAt: 90000, duration: 60).count == 61)
        #expect(series.samples(endingAt: 180000, duration: 86400).isEmpty)
    }

    @Test func weightedBucketsPreserveZeroAndMissingDataBreaksTheLine() throws {
        let series = MonitorSeries()
        series.setPersistence(true)
        series.record(0, time: 1, interval: 1)
        series.record(9, time: 1.1, interval: 1)
        series.record(3, time: 2, interval: 1)
        series.record(nil, time: 3, interval: 1)
        #expect(series.current == nil)
        series.record(4, time: 4, interval: 1)
        series.record(8, time: 25, interval: 1)
        let points = series.samples(endingAt: 30, duration: 60)
        try #require(points.count == 4)
        #expect(points[0].minimum == 0)
        #expect(points[0].mean == 4.5)
        #expect(points[0].segment == points[1].segment)
        #expect(points[2].segment != points[1].segment)
        #expect(points[3].segment != points[2].segment)
        #expect(series.samples(endingAt: 30, duration: 3600).first?.mean == 4.8)
    }

    @Test @MainActor func partialSamplesAreNeverRepeatedAndClockRollbackResetsHistory() throws {
        let history = MonitorHistory()
        var flags = Sampler.Flags.none
        func record(_ time: Double) {
            history.record(.init(cpuUsage: 0.25, powerUsage: 10, temperatures: .init("Tp01=40 BAT=32")),
                           flags: flags, interval: 2, temperatureInterval: 4,
                           visible: false, date: Date(timeIntervalSince1970: time))
        }
        flags.collectCPU = true
        flags.temperature = .all
        record(100)
        flags = .none
        flags.collectPower = true
        record(101)
        #expect(history[.cpu].current == 25)
        #expect(history[.cpu].samples(endingAt: 101, duration: 60).count == 1)
        #expect(history[.power].current == 10)
        #expect(history[.cpuTemp].current == 40)
        history.interrupt()
        #expect(history[.cpuTemp].current == nil)
        record(99)
        #expect(history[.cpu].samples(endingAt: 101, duration: 60).isEmpty)
        #expect(history[.power].samples(endingAt: 101, duration: 60).count == 1)
    }
}
