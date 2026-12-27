import Foundation
import SQLite3
import Testing
@testable import Semono
@testable import WidgetSupport

struct HistoryArchiveTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var url: URL { folder.appendingPathComponent("data.sqlite") }

    private func record(_ date: Date, _ value: Double, metric: MonitorMetric = .cpu) -> HistoryRecord {
        var b = MonitorBucket()
        b.add(value, time: date.timeIntervalSince1970, segment: 0)
        return HistoryRecord(metric: metric, bucket: b)
    }

    @Test func widgetReadsWeightedMemoryFromLiveArchive() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = HistoryDatabase(url: url)
        defer { database.close() }
        func read() -> MemoryDay? { WidgetMemoryArchive.summary(at: now, path: url.path) }
        #expect(read() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try database.save([record(now, 99), record(now.addingTimeInterval(-86400), 99, metric: .memory),
                           record(now.addingTimeInterval(600), 99, metric: .memory)], at: now)
        #expect(read() == nil)
        try database.save([record(now.addingTimeInterval(-4000), 20, metric: .memory),
                           record(now.addingTimeInterval(-900), 60, metric: .memory),
                           record(now.addingTimeInterval(-20), 80, metric: .memory),
                           record(now.addingTimeInterval(-10), 80, metric: .memory)], at: now)
        let day = try #require(read())
        #expect(day.count == 4)
        #expect(abs((day.average ?? 0) - 0.6) < 0.000001)
        #expect(day.hours[22] == 0.2)
        #expect(abs((day.hours[23] ?? 0) - 2.2 / 3) < 0.000001)
        #expect(day.hours.compactMap { $0 }.count == 2)
    }

    @MainActor
    private func sample(_ history: MonitorHistory, _ offset: Double, _ fraction: Double) {
        var flags = Sampler.Flags.none
        flags.collectCPU = true
        history.record(.init(cpuUsage: fraction), flags: flags, interval: 2, temperatureInterval: 4,
                       visible: false, date: now.addingTimeInterval(offset))
    }

    @Test @MainActor func liveOnlyMetricsNeverReachSQLiteEvenAfterClockRollback() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = MonitorHistory()
        history.setPersistence(true, at: now) { HistoryArchive(url: url) }
        var flags = Sampler.Flags.none
        flags.collectNetwork = true
        flags.collectStorage = true
        flags.collectFans = true
        flags.temperature = .battery
        let live: [MonitorMetric] = [.upload, .download, .read, .write, .fan1, .fan2]
        for offset in [5.0, 0.0] {
            history.record(.init(downloadSpeed: 1, uploadSpeed: 2, diskReadSpeed: 3, diskWriteSpeed: 4,
                                 temperatures: .init("BAT=32"), fans: .init("2 1200 1300")),
                           flags: flags, interval: 2, temperatureInterval: 4,
                           visible: true, date: now.addingTimeInterval(offset))
            for metric in live {
                #expect(history[metric].current != nil)
                #expect(history[metric].samples(endingAt: history.end, duration: 900).count == 1)
                #expect(history[metric].pending.count == 0)
            }
            #expect(history[.battery].pending.mean == 32)
        }
        history.flush(wait: true, at: now)
        let date = now.addingTimeInterval(6)
        #expect(try await history.hourly(.battery, at: date).first?.mean == 32)
        for metric in live { #expect(try await history.hourly(metric, at: date).isEmpty) }
        history.finish()
        let writer = HistoryDatabase(url: url)
        try writer.save(live.map { record(now, 42, metric: $0) }, at: now)
        writer.close()
        var db: OpaquePointer?
        try #require(sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        var query: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, "SELECT metric FROM samples ORDER BY step", -1, &query, nil) == SQLITE_OK)
        defer { sqlite3_finalize(query) }
        var ids: [Int] = []
        while sqlite3_step(query) == SQLITE_ROW { ids.append(Int(sqlite3_column_int(query, 0))) }
        #expect(ids == [MonitorMetric.battery.rawValue, MonitorMetric.battery.rawValue])
    }

    @Test @MainActor func offKeepsOnlyShortReadingsAndNeverOpensStorage() async throws {
        #expect(!SettingsStore.Defaults.saveMonitorHistory)
        let history = MonitorHistory()
        history.setPersistence(false) { Issue.record("Opened database while disabled"); return HistoryArchive(url: url) }
        for t in stride(from: 0, through: 1800, by: 3) { sample(history, Double(t), 0.5) }
        history.flush(wait: true)
        #expect(history[.cpu].samples(endingAt: history.end, duration: 900).count == 301)
        #expect(history[.cpu].samples(endingAt: history.end, duration: 3600).isEmpty)
        #expect(history[.cpu].pending.count == 0)
        #expect(try await history.hourly(.cpu).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test @MainActor func optInDoesNotBackfillAndClosingOnlySavesPendingOnce() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = MonitorHistory()
        let archive = HistoryArchive(url: url)
        sample(history, -1, 0.75)
        history.setPersistence(true, at: now) { archive }
        sample(history, 1, 0.25)
        sample(history, 599, 0.5)
        let live = try await history.hourly(.cpu, at: now.addingTimeInterval(599))
        #expect(live.first?.count == 2)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        sample(history, 600, 1)
        let merged = try await history.hourly(.cpu, at: now.addingTimeInterval(601))
        #expect(merged.first?.count == 3)
        #expect(merged.first?.sum == 175)
        let db = HistoryDatabase(url: url)
        let date = now.addingTimeInterval(620)
        #expect(try db.load(.day, at: date).count == 1)
        history.flush(wait: true, at: date)
        history.flush(wait: true, at: date)
        history.setPersistence(false, at: date)
        sample(history, 621, 0.4)
        #expect(history[.cpu].samples(endingAt: history.end, duration: 3600).isEmpty)
        #expect(try db.load(.day, at: date).count == 2)
        #expect(try db.load(.halfYear, at: date).first?.bucket.count == 3)
        let next = MonitorHistory()
        next.setPersistence(true, at: date) { HistoryArchive(url: url) }
        sample(next, 630, 0.5)
        for _ in 0..<100 {
            if next[.cpu].samples(endingAt: next.end, duration: 3600).count == 2 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let restored = next[.cpu].samples(endingAt: next.end, duration: 3600)
        #expect(restored.map(\.count) == [2, 2])
        #expect(restored.last?.mean == 75)
        #expect(next[.cpu].samples(endingAt: next.end, duration: 900).count == 1)
        next.flush(wait: true, at: date)
        #expect(try db.load(.halfYear, at: now.addingTimeInterval(660)).first?.bucket.count == 4)
    }

    @Test func retentionFiltersImmediatelyButDeletesOnlyOnWeeklyWriteAcrossRestarts() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let early = now.addingTimeInterval(-2 * 86400)
        let old = HistoryTier.halfYear.cutoff(at: now).addingTimeInterval(-7200)
        do {
            let db = HistoryDatabase(url: url)
            try db.save([record(old, 3)], at: old)
            try db.save([record(early, 4)], at: early)
            #expect(db.cleanupCount == 2)
        }
        let db = HistoryDatabase(url: url)
        try db.save([record(now, 0), record(now, 42, metric: .gpu)], at: now)
        #expect(db.cleanupCount == 0)
        #expect(try db.load(.day, metric: .cpu, at: now).first?.bucket.mean == 0)
        #expect(try db.load(.day, at: now).count == 2)
        #expect(try db.load(.halfYear, at: now).count == 3)
        #expect(try db.load(.day, at: early).count == 1)
        #expect(try db.load(.halfYear, at: old).count == 1)
        let week = early.addingTimeInterval(604800)
        try db.save([], at: week)
        #expect(db.cleanupCount == 0)
        try db.save([record(week, 1)], at: week)
        #expect(db.cleanupCount == 1)
        #expect(try db.load(.day, at: early).isEmpty)
        #expect(try db.load(.halfYear, at: old).isEmpty)
    }

    @Test func durationBoundariesPreserveRealExtremesAndMissingHours() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = HistoryDatabase(url: url)
        let records = [record(now, 1), record(now.addingTimeInterval(5), 5),
                       record(now.addingTimeInterval(600), 0), record(now.addingTimeInterval(7200), 10)]
        let end = now.addingTimeInterval(7250)
        try db.save(records, at: end)
        let hours = try db.load(.halfYear, at: end).map(\.bucket)
        #expect(hours.count == 2)
        let recent = try db.load(.halfYear, metric: .cpu, since: now.addingTimeInterval(3600), at: end)
        #expect(recent.map { $0.bucket.mean } == [10])
        #expect(hours.first?.mean == 2)
        #expect(hours.first?.minimum == 0)
        #expect(hours.first?.maximum == 5)
        let report = HistoryReport(hours, range: .twoDays, now: end)
        #expect(report.axisLabels[0] != report.axisLabels[24])
        #expect(report.trend.count == 48)
        #expect(report.trend.suffix(3).map(\.count) == [3, 0, 1])
        #expect(report.total.mean == 4)
        let long = HistoryReport(hours, range: .halfYear, now: end)
        #expect((181...185).contains(long.dates.count))
        #expect(long.hours.reduce(0) { $0 + $1.count } == 4)
        #expect(long.weekdays.reduce(0) { $0 + $1.count } == 4)
        #expect(long.dailyHours.flatMap { $0 }.reduce(0) { $0 + $1.count } == 4)
    }

    @Test func failedWriteIsRetriedOnceStorageIsAvailable() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A regular file at the parent path blocks SQLite without altering permissions.
        try Data().write(to: folder)
        let archive = HistoryArchive(url: url)
        archive.submit([record(now, 1)], at: now, wait: true)
        try FileManager.default.removeItem(at: folder)
        archive.submit([record(now, 3)], at: now, wait: true)
        archive.close(wait: true)
        let db = HistoryDatabase(url: url)
        let bucket = try #require(try db.load(.day, at: now).first?.bucket)
        #expect(bucket.count == 2)
        #expect(bucket.mean == 2)
    }

    @Test func daylightSavingDoesNotShiftOrDuplicateDailyTotals() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        for (month, day, expectedHours) in [(3, 8, 23), (11, 1, 25)] {
            let date = try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day)))
            let end = try #require(calendar.date(byAdding: .day, value: 1, to: date))
            let samples = (0..<expectedHours).map { record(date.addingTimeInterval(Double($0 * 3600)), 1).bucket }
            let report = HistoryReport(samples, range: .month, now: end, calendar: calendar)
            #expect(report.trend.suffix(2).first?.count == expectedHours)
            #expect(report.hours.reduce(0) { $0 + $1.count } == expectedHours)
        }
    }

    @Test @MainActor func quittingImmediatelyAfterDisablingDrainsLastWrite() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = MonitorHistory()
        history.setPersistence(true, at: now) { HistoryArchive(url: url) }
        sample(history, 1, 0.4)
        let end = now.addingTimeInterval(2)
        history.setPersistence(false, at: end)
        history.finish()
        let rows = try HistoryDatabase(url: url).load(.day, at: end)
        #expect(rows.map { $0.bucket.mean } == [40])
    }

    @Test func ringIgnoresStaleSlotsOnWrapAndLongSleep() {
        var ring = MonitorRing(step: 1, capacity: 4)
        ring.add(8, time: 8, segment: 1)
        ring.add(3, time: 13, segment: 2)
        #expect(ring.samples(from: 10, to: 13).map(\.mean) == [3])
        ring.add(9, time: 3600, segment: 3)
        #expect(ring.samples(from: 3597, to: 3600).map(\.mean) == [9])
    }

    @Test func cancelledReadLeavesOtherReadsAndWritesAlone() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = HistoryDatabase(url: url)
        let token = HistoryReadToken()
        token.cancel()
        #expect(throws: CancellationError.self) { try db.load(.halfYear, at: now, token: token) }
        try db.save([record(now, 1)], at: now)
        let next = HistoryReadToken()
        #expect(try db.load(.halfYear, at: now, token: next).count == 1)
        next.cancel()
        try db.save([record(now, 3)], at: now)
        #expect(try db.load(.halfYear, at: now).first?.bucket.mean == 2)
    }
}
