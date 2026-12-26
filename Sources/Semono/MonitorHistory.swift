import Combine
import Foundation

// Raw IDs are persisted. Append new cases without reordering the existing IDs.
enum MonitorMetric: Int, CaseIterable, Identifiable, Sendable {
    case cpu, gpu, power, memory, cpuTemp, gpuTemp, battery
    case upload, download, read, write, fan1, fan2, compressed, swap
    var id: Self { self }

    var savesHistory: Bool {
        switch self {
        case .upload, .download, .read, .write, .fan1, .fan2: false
        case .cpu, .gpu, .power, .memory, .cpuTemp, .gpuTemp, .battery, .compressed, .swap: true
        }
    }

    static let archived = allCases.filter(\.savesHistory)
}

/// Retain totals so merging a partial bucket after a restart never averages averages.
struct MonitorBucket: Sendable {
    var start: TimeInterval = 0
    var end: TimeInterval = 0
    var minimum = Double.infinity
    var maximum = -Double.infinity
    var sum = 0.0
    var count = 0
    var segment = 0
    var mean: Double { sum / Double(count) }

    mutating func merge(_ other: Self) {
        guard other.count > 0 else { return }
        if count == 0 { self = other; return }
        start = min(start, other.start)
        end = max(end, other.end)
        minimum = min(minimum, other.minimum)
        maximum = max(maximum, other.maximum)
        sum += other.sum
        count += other.count
    }

    mutating func add(_ value: Double, time: TimeInterval, segment: Int) {
        if count == 0 { start = time }
        end = time
        self.segment = segment
        minimum = min(minimum, value)
        maximum = max(maximum, value)
        sum += value
        count += 1
    }
}

struct MonitorRing {
    let step: Int
    private var slots: [MonitorBucket]
    private var latestEnd = -Double.infinity

    init(step: Int, capacity: Int) {
        self.step = step
        slots = Array(repeating: MonitorBucket(), count: capacity)
    }

    mutating func add(_ value: Double, time: TimeInterval, segment: Int) {
        latestEnd = max(latestEnd, time)
        let key = Int(time) / step
        let index = key % slots.count
        if Int(slots[index].start) / step != key {
            slots[index] = MonitorBucket()
        }
        slots[index].add(value, time: time, segment: segment)
    }

    mutating func restore(_ bucket: MonitorBucket) {
        latestEnd = max(latestEnd, bucket.end)
        let key = Int(bucket.start) / step
        let index = key % slots.count
        let existing = Int(slots[index].start) / step
        if existing == key { slots[index].merge(bucket) }
        else if existing < key { slots[index] = bucket }
    }

    func samples(from start: TimeInterval, to end: TimeInterval) -> [MonitorBucket] {
        guard latestEnd >= start else { return [] }
        let last = Int(end) / step
        let first = max(0, Int(start) / step, last - slots.count + 1)
        guard first <= last else { return [] }
        return (first...last).compactMap { key in
            let slot = slots[key % slots.count]
            guard slot.count > 0, Int(slot.start) / step == key, slot.end >= start, slot.end <= end else { return nil }
            return slot
        }
    }
}

final class MonitorSeries {
    private var seconds = MonitorRing(step: 1, capacity: 901)
    private var minutes: MonitorRing?

    func setPersistence(_ enabled: Bool) {
        minutes = enabled ? MonitorRing(step: HistoryTier.day.rawValue, capacity: 145) : nil
        pending = MonitorBucket()
    }
    private(set) var pending = MonitorBucket()

    func takePending() -> MonitorBucket {
        defer { pending = MonitorBucket() }
        return pending
    }

    func restore(_ bucket: MonitorBucket) {
        minutes?.restore(bucket)
    }
    private var segment = 0
    private var deadline = 0.0
    private(set) var current: Double?

    /// A short plot can have several seconds between samples. Snap only
    /// within a segment, never across sleep or a missing reading.
    static func value(at time: TimeInterval, in samples: [MonitorBucket], duration: TimeInterval) -> Double? {
        var low = 0, high = samples.count
        while low < high {
            let mid = (low + high) / 2
            if samples[mid].end < time { low = mid + 1 } else { high = mid }
        }
        if low < samples.count, samples[low].start <= time { return samples[low].mean }
        if duration > 900 {
            for i in [low, low - 1] where samples.indices.contains(i) {
                if Int(samples[i].end) / HistoryTier.day.rawValue == Int(time) / HistoryTier.day.rawValue { return samples[i].mean }
            }
            return nil
        }
        guard low > 0, low < samples.count, samples[low-1].segment == samples[low].segment else { return nil }
        return time - samples[low-1].end < samples[low].start - time ? samples[low-1].mean : samples[low].mean
    }

    func interrupt() {
        current = nil
        deadline = 0
    }

    func record(_ value: Double?, time: TimeInterval, interval: TimeInterval) {
        guard let value, value.isFinite else { interrupt(); return }
        if time > deadline || current == nil { segment += 1 }
        deadline = time + interval * 1.5 + 1
        current = value
        seconds.add(value, time: time, segment: segment)
        guard minutes != nil else { return }
        minutes?.add(value, time: time, segment: segment)
        pending.add(value, time: time, segment: segment)
    }

    func samples(endingAt end: TimeInterval, duration: TimeInterval) -> [MonitorBucket] {
        let ring = duration <= 900 ? seconds : minutes
        return ring?.samples(from: end - min(duration, 86400), to: end) ?? []
    }
}

@MainActor
final class MonitorHistory: ObservableObject {
    private var archive: HistoryArchive?
    private(set) var revision = 0

    var enabled: Bool { archive != nil }
    private var awaitingFirstReading = false

    func setPersistence(_ enabled: Bool, at now: Date = .now, makeArchive: () -> HistoryArchive = { HistoryArchive() }) {
        guard enabled != self.enabled else { return }
        objectWillChange.send()
        revision += 1
        awaitingFirstReading = enabled
        if !enabled {
            flush(at: now)
            archive?.close(wait: false)
            archive = nil
        }
        for key in MonitorMetric.archived { self[key].setPersistence(enabled) }
        guard enabled else { return }
        let archive = makeArchive()
        self.archive = archive
        archive.read(.day, at: now) { [weak self] result in
            Task { @MainActor in
                guard let self, self.archive === archive else { return }
                if case .success(let records) = result {
                    // Negative segments separate a restored run from live samples.
                    var segments = Array(repeating: -1, count: self.series.count)
                    var last = Array(repeating: 0.0, count: self.series.count)
                    for row in records {
                        let index = row.metric.rawValue
                        var b = row.bucket
                        if b.start - last[index] > 10 { segments[index] -= 1 }
                        b.segment = segments[index]
                        last[index] = b.end
                        self[row.metric].restore(b)
                    }
                    self.end = max(self.end, now.timeIntervalSince1970)
                }
                self.objectWillChange.send()
            }
        }
    }

    func flush(wait: Bool = false, at date: Date = .now) {
        guard let archive else { return }
        let batch = MonitorMetric.archived.compactMap { key -> HistoryRecord? in
            let b = self[key].takePending()
            return b.count == 0 ? nil : HistoryRecord(metric: key, bucket: b)
        }
        archive.submit(batch, at: date, wait: wait)
        if !batch.isEmpty {
            revision += 1
            objectWillChange.send()
        }
    }

    func finish() {
        flush()
        if let archive {
            archive.close(wait: true)
        } else {
            // Disabling history queues a final write and releases the archive.
            HistoryArchive.waitForPendingWork()
        }
    }

    func hourly(_ metric: MonitorMetric, since: Date? = nil, at date: Date = .now) async throws -> [MonitorBucket] {
        // Enqueue the read before releasing the main actor. Include the open
        // interval without forcing a write when the history page opens.
        let live = self[metric].pending
        guard metric.savesHistory, let archive else { return [] }
        let token = HistoryReadToken()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                archive.read(.halfYear, metric: metric, since: since, at: date, token: token) { result in
                    continuation.resume(with: result.map { rows in
                        var values = rows.map(\.bucket)
                        if live.count > 0, live.end <= date.timeIntervalSince1970,
                           live.end >= (since ?? .distantPast).timeIntervalSince1970 {
                            if let last = values.last, Int(last.start / 3600) == Int(live.start / 3600) {
                                values[values.count - 1].merge(live)
                            } else { values.append(live) }
                        }
                        return values
                    })
                }
            }
        } onCancel: {
            token.cancel()
        }
    }

    private var series = MonitorMetric.allCases.map { _ in MonitorSeries() }
    private(set) var sensors = TemperatureReadings()
    private(set) var end = 0.0
    private var needsRefresh = true
    subscript(_ metric: MonitorMetric) -> MonitorSeries { series[metric.rawValue] }

    func interrupt() {
        for stream in series { stream.interrupt() }
        sensors = .init()
        needsRefresh = true
    }

    /// Closing the window can leave only some HUD columns active. Never
    /// show the previous session's last value as a current measurement.
    func retainCurrent(for flags: Sampler.Flags) {
        if !flags.collectCPU { self[.cpu].interrupt() }
        if !flags.collectGPU { self[.gpu].interrupt() }
        if !flags.collectPower { self[.power].interrupt() }
        if !flags.collectMemory { self[.memory].interrupt(); self[.compressed].interrupt() }
        if !flags.collectSwap { self[.swap].interrupt() }
        if !flags.collectNetwork { self[.upload].interrupt(); self[.download].interrupt() }
        if !flags.collectStorage { self[.read].interrupt(); self[.write].interrupt() }
        if !flags.collectFans { self[.fan1].interrupt(); self[.fan2].interrupt() }
        if flags.temperature != .all {
            if flags.temperature != .cpu { self[.cpuTemp].interrupt() }
            if flags.temperature != .gpu { self[.gpuTemp].interrupt() }
            if flags.temperature != .battery { self[.battery].interrupt() }
            sensors = .init()
        }
        needsRefresh = true
    }

    func record(_ sample: Sampler.Sample, flags: Sampler.Flags, interval: TimeInterval,
                temperatureInterval: TimeInterval, visible: Bool, date: Date = Date()) {
        let time = date.timeIntervalSince1970
        guard time >= 0, time.isFinite else { return }
        if enabled && (Int(time) / HistoryTier.day.rawValue != Int(end) / HistoryTier.day.rawValue || time < end) {
            flush(at: date)
        }
        if time < end {
            series = MonitorMetric.allCases.map { _ in MonitorSeries() }
            if enabled { for key in MonitorMetric.archived { self[key].setPersistence(true) } }
            interrupt()
        }
        end = time
        if flags.collectCPU { self[.cpu].record(sample.cpuUsage.map { $0 * 100 }, time: time, interval: interval) }
        if flags.collectGPU { self[.gpu].record(sample.gpuUsage.map { $0 * 100 }, time: time, interval: interval) }
        if flags.collectMemory {
            self[.memory].record(sample.memoryUsage.map { $0 * 100 }, time: time, interval: interval)
            self[.compressed].record(sample.compressedBytes.map { Double($0) }, time: time, interval: interval)
        }
        if flags.collectSwap { self[.swap].record(sample.swapBytes.map { Double($0) }, time: time, interval: interval) }
        if flags.collectNetwork {
            self[.upload].record(sample.uploadSpeed, time: time, interval: interval)
            self[.download].record(sample.downloadSpeed, time: time, interval: interval)
        }
        if flags.collectStorage {
            self[.read].record(sample.diskReadSpeed, time: time, interval: interval)
            self[.write].record(sample.diskWriteSpeed, time: time, interval: interval)
        }
        if flags.collectFans {
            self[.fan1].record(sample.fans.firstRPM.map { Double($0) }, time: time, interval: max(2, interval))
            self[.fan2].record(sample.fans.secondRPM.map { Double($0) }, time: time, interval: max(2, interval))
        }
        if flags.collectPower { self[.power].record(sample.powerUsage, time: time, interval: max(1, interval)) }
        if let demand = flags.temperature {
            sensors = sample.temperatures
            for (source, wanted, metric) in [(TemperatureSource.cpu, TemperatureDemand.cpu, MonitorMetric.cpuTemp),
                                            (.gpu, .gpu, .gpuTemp), (.battery, .battery, .battery)] {
                if demand == .all || demand == wanted {
                    self[metric].record(sensors[source], time: time, interval: temperatureInterval)
                }
            }
        }
        if awaitingFirstReading, series.contains(where: { $0.pending.count > 0 }) {
            awaitingFirstReading = false
            revision += 1
            objectWillChange.send()
        }
        // Redraw visible charts on the existing temperature tick.
        if visible && (flags.temperature != nil || needsRefresh) {
            needsRefresh = false
            objectWillChange.send()
        }
    }
}
