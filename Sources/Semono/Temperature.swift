import Combine
import Foundation

enum TemperatureSource: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU", gpu = "GPU", battery = "BAT"
    var id: Self { self }
}

enum TemperatureDemand: String, Sendable {
    case all = "temp", cpu = "temp-cpu", gpu = "temp-gpu", battery = "temp-bat"

    init?(metric: StatusBarMetric) {
        switch metric {
        case .cpuTemperature: self = .cpu
        case .gpuTemperature: self = .gpu
        case .batteryTemperature: self = .battery
        default: return nil
        }
    }
}

struct TemperatureReadings: Equatable, Sendable {
    struct Sensor: Identifiable, Equatable, Sendable {
        let id: String
        let celsius: Double
    }

    private(set) var sensors: [TemperatureSource: [Sensor]] = [:]
    private var means: [TemperatureSource: Double] = [:]

    init(_ payload: String = "") {
        var seen = Set<String>()
        for field in payload.split(separator: " ") {
            let pair = field.split(separator: "=", omittingEmptySubsequences: false)
            guard pair.count == 2, let value = Double(pair[1]), value > 0, value < 130 else { continue }
            let key = String(pair[0])
            let source: TemperatureSource
            if key == "BAT" {
                source = .battery
            } else {
                guard key.utf8.count == 4, key.utf8.allSatisfy({ isalnum(Int32($0)) != 0 }) else { continue }
                switch key.prefix(2) {
                case "Tp", "Te": source = .cpu
                case "Tg": source = .gpu
                default: continue
                }
            }
            guard seen.insert(key).inserted else { continue }
            sensors[source, default: []].append(Sensor(id: key, celsius: value))
        }
        means = sensors.mapValues { $0.reduce(0) { $0 + $1.celsius } / Double($0.count) }
    }

    subscript(_ source: TemperatureSource) -> Double? { means[source] }

    func degrees(_ source: TemperatureSource) -> String? {
        self[source].map { "\(Int($0.rounded()))°" }
    }
}

@MainActor
final class TemperatureHistory: ObservableObject {
    struct Entry: Identifiable {
        let date: Date
        let readings: TemperatureReadings
        let interval: TimeInterval
        let segments: [TemperatureSource: Int]
        var id: Date { date }

        func series(_ source: TemperatureSource) -> String {
            "\(source.rawValue)-\(segments[source, default: 0])"
        }
    }

    @Published private(set) var entries: [Entry] = []

    func record(_ readings: TemperatureReadings, at date: Date = Date(), interval: TimeInterval = 3) {
        var updated = entries
        if let last = updated.last, date <= last.date { updated.removeAll() }

        // Never interpolate through sleep, paused sampling, or a missing sensor.
        var segments = updated.last?.segments ?? [:]
        if let last = updated.last {
            let gap = date.timeIntervalSince(last.date) > last.interval + 2
            for source in TemperatureSource.allCases where gap || last.readings[source] == nil {
                segments[source, default: 0] += 1
            }
        }
        let cutoff = date.addingTimeInterval(-900)
        let expired = updated.prefix { $0.date < cutoff }.count
        updated.removeFirst(max(expired, updated.count - 300))
        updated.append(Entry(date: date, readings: readings, interval: interval, segments: segments))
        entries = updated
    }
}
