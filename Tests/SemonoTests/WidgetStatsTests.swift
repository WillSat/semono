import Foundation
import Testing
@testable import WidgetSupport

struct WidgetStatsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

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
