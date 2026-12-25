import Foundation

package enum WidgetFiles {
    package static let kind = "Semono.StorageMemory"
    package static var sharedHistory: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "SemonoWidgetGroup") as? String,
              !group.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("memory-v1.plist")
    }
}

package struct DiskSpace: Sendable, Equatable {
    package let available: Int64
    package let total: Int64

    package init?(available: Int64, total: Int64) {
        guard total > 0, (0...total).contains(available) else { return nil }
        self.available = available
        self.total = total
    }

    package static func startupVolume() -> Self? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        guard let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity else { return nil }
        // Include reclaimable space where available, as Finder does for the startup disk.
        if let available = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
           let disk = Self(available: available, total: Int64(total)) { return disk }
        guard let free = values.volumeAvailableCapacity else { return nil }
        return Self(available: Int64(free), total: Int64(total))
    }
}

package struct MemoryDay: Sendable {
    package let average: Double?
    package let hours: [Double?]
    package let count: Int

    package init(average: Double?, hours: [Double?], count: Int) {
        self.average = average
        self.hours = hours
        self.count = count
    }
}

/// Keep one observation per minute. Sampling the HUD at 10 Hz must not
/// give those minutes extra weight compared with the normal two-second HUD.
package struct WidgetHistory: Codable, Sendable {
    private struct Reading: Codable, Sendable {
        let time: TimeInterval
        let value: Double
        var minute: Int { Int(time / 60) }

        func valid(at now: TimeInterval) -> Bool {
            time >= 0 && time <= now && time > now - 86_400 && (0...1).contains(value)
        }
    }

    private var readings: [Reading] = []
    package var language: String?
    package init() {}

    @discardableResult
    package mutating func record(_ value: Double, at date: Date) -> Bool {
        let time = date.timeIntervalSince1970
        let next = Reading(time: time, value: value)
        guard next.valid(at: time) else { return false }
        if let previous = readings.last, previous.time <= time && previous.minute == next.minute {
            return false
        }
        readings.removeAll { !$0.valid(at: time) }
        readings.append(next)
        return true
    }

    /// WidgetKit can still observe memory when the host is closed. Keep its
    /// file separate so the extension never races the host's atomic writes.
    package func summary(at date: Date, fallback: Self = .init()) -> MemoryDay {
        let now = date.timeIntervalSince1970
        var points = [Int: Reading]()
        for source in [fallback, self] {
            for reading in source.readings where reading.valid(at: now) {
                points[reading.minute] = reading
            }
        }
        var sums = [Double](repeating: 0, count: 24)
        var counts = [Int](repeating: 0, count: 24)
        for reading in points.values {
            let index = 23 - min(23, Int((now - reading.time) / 3600))
            sums[index] += reading.value
            counts[index] += 1
        }
        let hours = sums.indices.map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
        let average = points.isEmpty ? nil : sums.reduce(0, +) / Double(points.count)
        return MemoryDay(average: average, hours: hours, count: points.count)
    }

    package static func load(from file: URL?) -> Self {
        guard let file, let data = try? Data(contentsOf: file),
              let history = try? PropertyListDecoder().decode(Self.self, from: data) else { return Self() }
        return history
    }

    package func save(to file: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}
