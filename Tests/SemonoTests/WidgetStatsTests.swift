import Foundation
import SQLite3
import Testing
@testable import WidgetSupport

struct WidgetStatsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func widgetRefreshFollowsLowPowerMode() {
        #expect(WidgetRefresh.interval(lowPower: false) == 600)
        #expect(WidgetRefresh.interval(lowPower: true) == 1800)
    }

    @Test func excludesExpiredFutureAndInvalidMeasurements() throws {
        var history = WidgetHistory()
        history.record(0.9, at: now.addingTimeInterval(-86_400))
        history.record(0.2, at: now.addingTimeInterval(-86_300))
        history.record(0.6, at: now.addingTimeInterval(-30))
        history.record(0.9, at: now.addingTimeInterval(60))
        history.record(.nan, at: now)
        history.record(1.1, at: now)
        let day = history.summary(at: now)
        #expect(day.count == 2)
        #expect(day.average == 0.4)
        #expect(day.hours.count == 24)
        #expect(day.hours[0] == 0.2 && day.hours[23] == 0.6)
        #expect(day.hours[1...22].allSatisfy { $0 == nil })
        #expect(history.summary(at: now.addingTimeInterval(90_000)).average == nil)
    }

    @Test func rollingBoundaryIsExactAndWarmupUsesOnlyRealReadings() {
        var history = WidgetHistory()
        #expect(history.summary(at: now).average == nil)
        history.record(0, at: now.addingTimeInterval(-86_400))
        #expect(history.summary(at: now).average == nil)
        #expect(history.summary(at: now.addingTimeInterval(-1)).average == 0)
        var recent = WidgetHistory()
        recent.record(0.45, at: now.addingTimeInterval(-86_399))
        #expect(recent.summary(at: now).average == 0.45)
        history.record(0.25, at: now)
        #expect(history.summary(at: now).average == 0.25)
    }

    @Test func averageWeightsSampledMinutesAndKeepsMissingHoursEmpty() {
        var history = WidgetHistory()
        history.record(1, at: now.addingTimeInterval(-7200))
        history.record(0.25, at: now.addingTimeInterval(-60))
        history.record(0.25, at: now)
        let day = history.summary(at: now)
        #expect(day.average == 0.5)
        #expect(day.hours[21] == 1)
        #expect(day.hours[22] == nil)
        #expect(day.hours[23] == 0.25)
    }

    @Test func fastHUDAndWidgetRefreshesCannotDoubleCountAMinute() {
        var host = WidgetHistory()
        var widget = WidgetHistory()
        for second in 0..<60 {
            host.record(second == 0 ? 0.25 : 1, at: now.addingTimeInterval(Double(second)))
        }
        widget.record(0.1, at: now.addingTimeInterval(30))
        widget.record(0.75, at: now.addingTimeInterval(60))
        let combined = host.summary(at: now.addingTimeInterval(61), fallback: widget)
        #expect(combined.count == 2)
        #expect(combined.average == 0.5)
        #expect(combined.hours[23] == 0.5)
    }

    @Test func localHistorySurvivesRestartAndRecoversFromCorruption() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("samples.plist")
        var history = WidgetHistory.load(from: url)
        history.language = "zh-Hans"
        history.record(0.71, at: now)
        try history.save(to: url)
        let restored = WidgetHistory.load(from: url)
        #expect(restored.language == "zh-Hans")
        #expect(restored.summary(at: now).average == 0.71)
        try Data("invalid".utf8).write(to: url)
        #expect(WidgetHistory.load(from: url).summary(at: now).average == nil)
    }

    @Test func zeroAvailableDiskIsValidButImpossibleSizesAreNot() {
        #expect(DiskSpace(available: 0, total: 100)?.available == 0)
        #expect(DiskSpace(available: 2, total: 1) == nil)
        #expect(DiskSpace(available: -1, total: 1) == nil)
        #expect(DiskSpace(available: 0, total: 0) == nil)
    }

    @Test func diskChangeUsesLastReadingYesterdayAndSurvivesRestart() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        // The previous local day was only 23 hours long.
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, minute: 30)))
        var widget = WidgetHistory()
        func update(_ offset: Double, _ available: Int64, total: Int64 = 100, record: Bool = true) -> Int64? {
            widget.refresh(at: today.addingTimeInterval(offset), record: record, displayAwake: true,
                           calendar: calendar, readDisk: { DiskSpace(available: available, total: total) },
                           readMemory: { nil }).change
        }
        #expect(update(-86400, 90) == nil)
        #expect(update(-7200, 50) == -40)
        #expect(update(-3600, 40) == -50)
        #expect(update(-3000, 99, record: false) == 9)
        let encoded = try PropertyListEncoder().encode(widget)
        widget = try PropertyListDecoder().decode(WidgetHistory.self, from: encoded)
        #expect(update(0, 35) == -5)
        #expect(update(1800, 45) == 5)
        #expect(update(3600, 40) == 0)
        #expect(update(5400, 45, total: 200) == nil)
        #expect(update(172800, 42, total: 200) == nil)
    }

    @Test func standaloneWidgetsShareHistoryButOnlyReadTheirOwnMetric() throws {
        let yesterday = now.addingTimeInterval(-86_400)
        var widget = WidgetHistory()
        _ = widget.refresh(at: yesterday, record: true, displayAwake: true,
                           readDisk: { DiskSpace(available: 60, total: 100) }, readMemory: { 0.3 })
        let memory = widget.refresh(at: now, record: true, displayAwake: true, kind: .memory,
                                    readDisk: { Issue.record("Unexpected disk read"); return nil },
                                    readMemory: { 0.6 })
        #expect(memory.needsSave && memory.disk == nil)
        let encoded = try PropertyListEncoder().encode(widget)
        widget = try PropertyListDecoder().decode(WidgetHistory.self, from: encoded)
        let disk = widget.refresh(at: now, record: true, displayAwake: true, kind: .disk,
                                  readDisk: { DiskSpace(available: 55, total: 100) },
                                  readMemory: { Issue.record("Unexpected memory read"); return nil })
        #expect(disk.needsSave && disk.change == -5)
        #expect(widget.summary(at: now).average == 0.6)
        #expect(WidgetKind.combined.rawValue == "Semono.StorageMemory")
    }

    @Test func batteryUsesOnlySystemRowsAndKeepsGapsAndCharging() throws {
        let charge = try #require(BatteryLevel(current: 60, maximum: 100, charging: true))
        let last = try #require(BatteryLevel(current: 80, maximum: 100, charging: false))
        let rows = [-86400, -10800, -7200, -60, 1].map {
            BatteryReading(date: now.addingTimeInterval(Double($0)), level: charge)
        }
        let day = try #require(BatteryDay.systemReadings([BatteryReading(date: now, level: last)] + rows, at: now))
        #expect(day.hours.count == 24 && day.hours.prefix(20).allSatisfy { $0 == nil })
        #expect(day.hours[22] == nil && day.hours[23] == 0.8)
        #expect(Array(day.chargingHours.rangeView) == [20..<22, 23..<24])
        #expect(!day.chargingHours.contains(22))
        #expect(BatteryDay.systemReadings([], at: now) == nil)
        #expect(BatteryDay.systemReadings(rows, at: now.addingTimeInterval(90_000)) == nil)
    }

    @Test func hourlyDrainWeightsOnlyObservedNonChargingTime() throws {
        func reading(_ minutesAgo: Int, _ percent: Int, charging: Bool = false) throws -> BatteryReading {
            let level = try #require(BatteryLevel(current: percent, maximum: 100, charging: charging))
            return BatteryReading(date: now.addingTimeInterval(Double(-60 * minutesAgo)), level: level)
        }
        let rows = try [
            reading(240, 100), reading(180, 100), reading(165, 95),
            reading(160, 94, charging: true), reading(155, 99),
            reading(60, 85), reading(50, 86), reading(5, 83)
        ]
        // Flat for 60 minutes, then drops of 5 and 3 points over 15 and 45 minutes.
        let day = try #require(BatteryDay.systemReadings(rows.reversed(), at: now))
        let rate = try #require(day.hourlyDrain)
        #expect(abs(rate - 0.04) < 0.000001)
        #expect(day.hours.count == 24)
        #expect(BatteryDay.systemReadings(Array(rows.prefix(2)), at: now)?.hourlyDrain == 0)
        let insufficient = try #require(BatteryDay.systemReadings(Array(rows[2...6]), at: now))
        #expect(insufficient.hourlyDrain == nil)
        #expect(!insufficient.chargingHours.isEmpty)
    }

    @Test func oldBatteryCacheIsIgnoredAndOmittedOnNextSave() throws {
        let json = #"{"readings":[],"batteries":[{"date":5,"level":{"fraction":0.12,"charging":true,"lowPower":true}}]}"#
        var history = try JSONDecoder().decode(WidgetHistory.self, from: Data(json.utf8))
        let sample = history.refresh(at: now, record: true, displayAwake: true, kind: .battery,
                                     readDisk: { Issue.record("Unexpected disk read"); return nil },
                                     readMemory: { Issue.record("Unexpected memory read"); return nil })
        #expect(!sample.needsSave)
        let data = try JSONEncoder().encode(history)
        #expect(!String(decoding: data, as: UTF8.self).contains("batteries"))
    }

    @Test func batteryRejectsInvalidCapacityAndRetainsZero() {
        #expect(BatteryLevel(current: 0, maximum: 100, charging: false)?.fraction == 0)
        #expect(BatteryLevel(current: 3000, maximum: 4000, charging: true)?.fraction == 0.75)
        #expect(BatteryLevel(current: 101, maximum: 100, charging: false) == nil)
        #expect(BatteryLevel(current: 0, maximum: 0, charging: false) == nil)
    }

    #if DEBUG
    @Test func powerlogIsReadOnlyBoundedAndReturnsNoDataWhenUnavailable() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(PowerlogBattery.readings(at: now, path: file.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        #expect(PowerlogBattery.readings(at: now, path: file.path).isEmpty)
        let t = now.timeIntervalSince1970
        let sql = """
            CREATE TABLE PLBatteryAgent_EventBackward_BatteryUI(timestamp REAL, Level REAL, IsCharging INTEGER);
            INSERT INTO PLBatteryAgent_EventBackward_BatteryUI VALUES
            (\(t - 86400), 80, 0), (\(t + 1), 99, 1), (\(t - 200), NULL, 0), (\(t - 10), 120, 1),
            (\(t - 7200), 60, 0), (\(t - 100), 72, 1), (\(t - 2000), 70, 1);
            """
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        let system = PowerlogBattery.readings(at: now, path: file.path)
        #expect(system.map { $0.level.fraction } == [0.6, 0.7, 0.72])
        let day = try #require(BatteryDay.systemReadings(system, at: now))
        #expect(day.chargingHours == IndexSet(integer: 23))
        #expect(day.hours[21] == 0.6 && day.hours[23] == 0.72)
        #expect(BatteryDay.systemReadings([], at: now) == nil)
    }
    #endif

    @Test(arguments: WidgetKind.allCases)
    func sleepingWidgetSkipsReadersAndLeavesMissingHoursEmpty(kind: WidgetKind) {
        var widget = WidgetHistory()
        let disk = DiskSpace(available: 60, total: 100)
        let first = widget.refresh(at: now, record: true, displayAwake: true,
                                   readDisk: { disk }, readMemory: { 0.5 })
        #expect(first.needsSave && first.change == nil)
        let later = now.addingTimeInterval(7200)
        for record in [true, false] {
            let asleep = widget.refresh(at: later, record: record, displayAwake: false, kind: kind,
                                        readDisk: { Issue.record("Read disk during sleep"); return nil },
                                        readMemory: { Issue.record("Read memory during sleep"); return nil })
            #expect(!asleep.needsSave && asleep.change == nil)
            #expect(asleep.disk == (kind == .disk || kind == .combined ? disk : nil))
        }
        let day = widget.summary(at: later)
        #expect(day.count == 1 && day.average == 0.5)
        #expect(day.hours[21] == 0.5 && day.hours[22] == nil && day.hours[23] == nil)
        let awake = widget.refresh(at: later, record: true, displayAwake: true,
                                   readDisk: { nil }, readMemory: { 0.75 })
        #expect(awake.needsSave && awake.disk == nil)
        #expect(widget.summary(at: later).hours[23] == 0.75)
    }

    @Test func rollingWindowSurvivesCompactionRestartAndClockRollback() throws {
        var host = WidgetHistory()
        for i in 0..<3200 {
            host.record(0.25, at: now.addingTimeInterval(Double(i - 3199) * 60))
        }
        let encoded = try PropertyListEncoder().encode(host)
        var restored = try PropertyListDecoder().decode(WidgetHistory.self, from: encoded)
        #expect(restored.summary(at: now).count == 1440)
        let earlier = now.addingTimeInterval(-3600)
        restored.record(0.75, at: earlier)
        #expect(restored.summary(at: now).count == 1380)
        var local = WidgetHistory()
        local.record(1, at: now.addingTimeInterval(60))
        let day = restored.summary(at: now.addingTimeInterval(60), fallback: local)
        #expect(day.count == 1380)
        #expect(day.hours.last! == 1)
    }
}
