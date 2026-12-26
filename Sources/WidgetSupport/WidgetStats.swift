import Foundation

package enum WidgetKind: String, CaseIterable, Sendable {
    // Preserve the original small widget's identity and history.
    case combined = "Semono.StorageMemory"
    case disk = "Semono.Disk"
    case memory = "Semono.Memory"
}

package enum WidgetFiles {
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

/// Keep one observation per minute regardless of the HUD refresh preset.
package struct WidgetHistory: Codable, Sendable {
    private struct Reading: Codable, Sendable {
        let time: TimeInterval
        let value: Double
        var minute: Int { Int(time / 60) }

        func valid(at now: TimeInterval) -> Bool {
            time >= 0 && time <= now && time > now - 86_400 && (0...1).contains(value)
        }
    }

    // Only the widget writes disk samples. Keep the last reading of each
    // local calendar day so midnight does not require a scheduled refresh.
    private struct DiskReading: Codable, Sendable {
        let date: Date
        let available: Int64
        let total: Int64

        var space: DiskSpace? { DiskSpace(available: available, total: total) }
    }

    private var readings: ArraySlice<Reading> = []
    private var disks: [DiskReading] = []
    private enum CodingKeys: String, CodingKey { case readings, language, disks }

    // Keep the existing shared plist format. Only active entries go to disk.
    package init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        language = try data.decodeIfPresent(String.self, forKey: .language)
        disks = try data.decodeIfPresent([DiskReading].self, forKey: .disks) ?? []
        let saved = try data.decode([Reading].self, forKey: .readings)
        for item in saved where item.valid(at: item.time) && item.time < Double(Int.max) {
            guard readings.last.map({ $0.minute < item.minute }) ?? true else { continue }
            readings.append(item)
        }
    }

    package func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: CodingKeys.self)
        try data.encodeIfPresent(language, forKey: .language)
        if !disks.isEmpty { try data.encode(disks, forKey: .disks) }
        var entries = data.nestedUnkeyedContainer(forKey: .readings)
        for item in readings { try entries.encode(item) }
    }

    package var language: String?
    package init() {}

    /// WidgetKit can request a timeline or a snapshot with the displays off.
    /// In that case reuse the last disk value and leave the memory gap intact.
    mutating func refresh(at date: Date, record: Bool, displayAwake: Bool, kind: WidgetKind = .combined,
                          calendar: Calendar = .current,
                          readDisk: () -> DiskSpace? = DiskSpace.startupVolume,
                          readMemory: () -> Double? = { MemoryReader.read()?.fraction })
        -> (disk: DiskSpace?, change: Int64?, needsSave: Bool) {
        guard displayAwake else {
            let cached = kind == .memory ? nil : disks.last(where: { $0.date <= date })?.space
            return (cached, nil, false)
        }
        var needsSave = false
        if kind != .disk, record, let memory = readMemory() {
            needsSave = self.record(memory, at: date)
        }
        guard kind != .memory, let disk = readDisk() else { return (nil, nil, needsSave) }

        let yesterday = calendar.date(byAdding: .day, value: -1, to: date).flatMap { day in
            disks.last { calendar.isDate($0.date, inSameDayAs: day) && $0.total == disk.total && $0.space != nil }
        }
        if record {
            disks = [yesterday, DiskReading(date: date, available: disk.available, total: disk.total)].compactMap { $0 }
            needsSave = true
        }
        return (disk, yesterday.map { disk.available - $0.available }, needsSave)
    }

    @discardableResult
    package mutating func record(_ value: Double, at date: Date) -> Bool {
        let time = date.timeIntervalSince1970
        let next = Reading(time: time, value: value)
        guard time < Double(Int.max), next.valid(at: time) else { return false }
        // A clock rollback invalidates the future suffix. Expire the front in
        // constant time per removed sample, periodically releasing its storage.
        while let last = readings.last, last.time > time { readings.removeLast() }
        if readings.last?.minute == next.minute { return false }
        while let first = readings.first, first.time <= time - 86_400 { readings.removeFirst() }
        if readings.startIndex >= 128 { readings = Array(readings)[...] }
        readings.append(next)
        return true
    }

    /// WidgetKit can still observe memory when the host is closed. Keep its
    /// file separate so the extension never races the host's atomic writes.
    package func summary(at date: Date, fallback: Self = .init()) -> MemoryDay {
        let now = date.timeIntervalSince1970
        var sums = [Double](repeating: 0, count: 24)
        var counts = [Int](repeating: 0, count: 24)
        var count = 0
        func accumulate(_ reading: Reading) {
            let index = 23 - min(23, Int((now - reading.time) / 3600))
            sums[index] += reading.value
            counts[index] += 1
            count += 1
        }
        // Both streams are time ordered. The host wins matching minutes.
        var local = fallback.readings
        for host in readings where host.valid(at: now) {
            while let item = local.first, item.minute <= host.minute {
                local.removeFirst()
                if item.minute != host.minute && item.valid(at: now) { accumulate(item) }
            }
            accumulate(host)
        }
        for item in local where item.valid(at: now) { accumulate(item) }
        let hours = sums.indices.map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
        let average = count == 0 ? nil : sums.reduce(0, +) / Double(count)
        return MemoryDay(average: average, hours: hours, count: count)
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
