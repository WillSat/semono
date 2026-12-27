import Foundation
import SQLite3

package enum WidgetMemoryArchive {
    package static let marker = "widget-history-enabled"

    // A sandboxed extension's applicationSupportDirectory is inside its container.
    static func summary(at date: Date) -> MemoryDay? {
        var user = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16384)
        let home = buffer.withUnsafeMutableBufferPointer { bytes -> String? in
            guard getpwuid_r(getuid(), &user, bytes.baseAddress!, bytes.count, &result) == 0,
                  result != nil, let path = user.pw_dir else { return nil }
            return String(cString: path)
        }
        guard let home else { return nil }
        let folder = URL(fileURLWithPath: home).appending(path: "Library/Application Support/com.semono.app")
        guard FileManager.default.fileExists(atPath: folder.appending(path: marker).path) else { return nil }
        return summary(at: date, path: folder.appending(path: "history-v1.sqlite").path)
    }

    static func summary(at date: Date, path: String) -> MemoryDay? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        // MonitorMetric.memory = 3. Use only the day tier, in percentage points.
        let sql = """
            SELECT last, total, n FROM samples
            WHERE step=600 AND stamp BETWEEN ? AND ? AND metric=3
              AND last > ? AND last <= ? ORDER BY stamp
            """
        var query: OpaquePointer?
        defer { sqlite3_finalize(query) }
        let end = date.timeIntervalSince1970
        let start = end - 86400
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK,
              sqlite3_bind_double(query, 1, floor(start / 600) * 600) == SQLITE_OK,
              sqlite3_bind_double(query, 2, end) == SQLITE_OK,
              sqlite3_bind_double(query, 3, start) == SQLITE_OK,
              sqlite3_bind_double(query, 4, end) == SQLITE_OK else { return nil }
        var totals = [Double](repeating: 0, count: 24)
        var counts = [Int](repeating: 0, count: 24)
        // Like the host, include a partial cutoff bucket if its last reading is in range.
        while true {
            switch sqlite3_step(query) {
            case SQLITE_ROW:
                let last = sqlite3_column_double(query, 0)
                let total = sqlite3_column_double(query, 1)
                let n = Int(sqlite3_column_int64(query, 2))
                guard last > start, last <= end, (1...Int(Int32.max)).contains(n),
                      sqlite3_column_type(query, 1) != SQLITE_NULL,
                      (0...Double(n) * 100).contains(total) else { continue }
                let hour = 23 - min(23, Int((end - last) / 3600))
                totals[hour] += total / 100
                counts[hour] += n
            case SQLITE_DONE:
                let count = counts.reduce(0, +)
                guard count > 0 else { return nil }
                let hours = counts.indices.map { counts[$0] == 0 ? nil : totals[$0] / Double(counts[$0]) }
                return MemoryDay(average: totals.reduce(0, +) / Double(count), hours: hours, count: count)
            default: return nil
            }
        }
    }
}

package enum WidgetKind: String, CaseIterable, Sendable {
    // Preserve the original small widget's identity and history.
    case combined = "Semono.StorageMemory"
    case disk = "Semono.Disk"
    case memory = "Semono.Memory"
    case battery = "Semono.Battery"
}

package enum WidgetRefresh {
    package static func interval(lowPower: Bool) -> TimeInterval {
        lowPower ? 30 * 60 : 10 * 60
    }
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

struct BatteryLevel: Sendable {
    let fraction: Double
    let charging: Bool

    init?(current: Int, maximum: Int, charging: Bool) {
        guard maximum > 0, (0...maximum).contains(current) else { return nil }
        fraction = Double(current) / Double(maximum)
        self.charging = charging
    }
}

struct BatteryReading: Sendable {
    let date: Date
    let level: BatteryLevel
}

struct BatteryDay: Sendable {
    let hours: [Double?]
    let chargingHours: IndexSet
    let hourlyDrain: Double?

    /// Derive each timeline entry solely from the system rows available now.
    static func systemReadings(_ readings: [BatteryReading], at date: Date) -> Self? {
        let cutoff = date.addingTimeInterval(-86_400)
        var hourly = [BatteryReading?](repeating: nil, count: 24)
        var chargingHours = IndexSet()
        var drop = 0.0
        var duration: TimeInterval = 0
        var previous: BatteryReading?
        for sample in readings.sorted(by: { $0.date < $1.date }) where sample.date > cutoff && sample.date <= date {
            // Weight by elapsed time, including flat readings. Don't bridge a
            // charging transition, an unexplained gain or a gap over one hour.
            if let previous, !previous.level.charging, !sample.level.charging {
                let elapsed = sample.date.timeIntervalSince(previous.date)
                let loss = previous.level.fraction - sample.level.fraction
                if elapsed > 0, elapsed <= 3600, loss >= 0 {
                    drop += loss
                    duration += elapsed
                }
            }
            previous = sample
            let index = 23 - min(23, Int(date.timeIntervalSince(sample.date) / 3600))
            if sample.level.charging { chargingHours.insert(index) }
            hourly[index] = sample
        }
        guard hourly.contains(where: { $0 != nil }) else { return nil }
        return Self(hours: hourly.map { $0?.level.fraction }, chargingHours: chargingHours,
                    hourlyDrain: duration > 0 ? drop * 3600 / duration : nil)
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
    /// In that case reuse saved values and leave gaps intact.
    mutating func refresh(at date: Date, record: Bool, displayAwake: Bool, kind: WidgetKind = .combined,
                          calendar: Calendar = .current,
                          readDisk: () -> DiskSpace? = DiskSpace.startupVolume,
                          readMemory: () -> Double? = { MemoryReader.read()?.fraction })
        -> (disk: DiskSpace?, change: Int64?, needsSave: Bool) {
        guard kind != .battery else { return (nil, nil, false) }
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
