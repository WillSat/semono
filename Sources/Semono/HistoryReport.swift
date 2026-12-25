import Foundation

enum HistoryRange: Int, CaseIterable, Sendable {
    case twoDays = 0, month = 1, quarter = 3, halfYear = 6
    func start(at now: Date, calendar: Calendar = .current) -> Date {
        if self == .twoDays {
            return Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600 - 47 * 3600)
        }
        return calendar.date(byAdding: .month, value: -rawValue, to: calendar.startOfDay(for: now))!
    }

    var title: String {
        switch self {
        case .twoDays: "48 hours"
        case .month: "1 month"
        case .quarter: "3 months"
        case .halfYear: "6 months"
        }
    }
}

/// Build a dense time axis, leaving missing measurements empty. Keep the
/// original sample counts when combining hours of unequal coverage.
struct HistoryReport: Sendable {
    let dates: [Date]
    let axisLabels: [String]
    let trend: [MonitorBucket]
    let total: MonitorBucket
    let hours: [MonitorBucket]
    let weekdays: [MonitorBucket]
    let dailyHours: [[MonitorBucket]]
    let weekdayLabels: [String]
    let hourly: Bool

    init(_ rows: [MonitorBucket], range: HistoryRange, now: Date, calendar: Calendar = .current) {
        hourly = range == .twoDays
        let today = calendar.startOfDay(for: now)
        let first = range.start(at: now, calendar: calendar)
        let count = hourly ? 48 : (calendar.dateComponents([.day], from: first, to: today).day ?? 0) + 1
        var dates: [Date] = []
        var dayIndex: [Date: Int] = [:]
        for i in 0..<count {
            let date = hourly ? first.addingTimeInterval(Double(i) * 3600) :
                calendar.date(byAdding: .day, value: i, to: first)!
            dates.append(date)
            dayIndex[date] = i
        }
        var trend = [MonitorBucket](repeating: .init(), count: count)
        var total = MonitorBucket()
        var hours = [MonitorBucket](repeating: .init(), count: 24)
        var weekdays = [MonitorBucket](repeating: .init(), count: 7)
        var daily = [[MonitorBucket]](repeating: hours, count: hourly ? 0 : count)
        for row in rows where row.count > 0 && row.end <= now.timeIntervalSince1970 {
            let date = Date(timeIntervalSince1970: floor(row.start / 3600) * 3600)
            guard let index = dayIndex[hourly ? date : calendar.startOfDay(for: date)] else { continue }
            let parts = calendar.dateComponents([.hour, .weekday], from: date)
            let hour = parts.hour ?? 0
            let weekday = ((parts.weekday ?? 1) + 7 - calendar.firstWeekday) % 7
            trend[index].merge(row)
            total.merge(row)
            hours[hour].merge(row)
            weekdays[weekday].merge(row)
            if !hourly { daily[index][hour].merge(row) }
        }
        let labels = calendar.shortStandaloneWeekdaySymbols
        self.weekdayLabels = (0..<7).map { labels[($0 + calendar.firstWeekday - 1) % 7] }
        self.dates = dates
        let format: Date.FormatStyle = range == .twoDays
            ? .dateTime.month(.defaultDigits).day().hour().minute()
            : .dateTime.month().day()
        var localized = format.locale(calendar.locale ?? .current)
        localized.timeZone = calendar.timeZone
        self.axisLabels = dates.map { $0.formatted(localized) }
        self.total = total
        self.trend = trend
        self.hours = hours
        self.weekdays = weekdays
        self.dailyHours = daily
    }
}
