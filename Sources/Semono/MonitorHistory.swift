import Combine
import Foundation

enum MonitorMetric: Int, CaseIterable, Identifiable {
    case cpu, gpu, power, memory, cpuTemp, gpuTemp, battery
    case upload, download, read, write, fan1, fan2, compressed, swap
    var id: Self { self }
}

/// Keep one second of detail per slot for short charts, one minute per slot
/// for long charts. Totals and counts preserve the sample mean across buckets.
struct MonitorBucket {
    var start: TimeInterval = 0
    var end: TimeInterval = 0
    var minimum = Double.infinity
    var maximum = -Double.infinity
    var sum = 0.0
    var count = 0
    var segment = 0
    var mean: Double { sum / Double(count) }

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

    init(step: Int, capacity: Int) {
        self.step = step
        slots = Array(repeating: MonitorBucket(), count: capacity)
    }

    mutating func add(_ value: Double, time: TimeInterval, segment: Int) {
        let key = Int(time) / step
        let index = key % slots.count
        if Int(slots[index].start) / step != key {
            slots[index] = MonitorBucket()
        }
        slots[index].add(value, time: time, segment: segment)
    }

    func samples(from start: TimeInterval, to end: TimeInterval) -> [MonitorBucket] {
        let last = Int(end) / step
        let first = max(0, Int(start) / step, last - slots.count + 1)
        guard first <= last else { return [] }
        return (first...last).compactMap { key in
            let slot = slots[key % slots.count]
            guard slot.count > 0, slot.start >= start, slot.end <= end else { return nil }
            return slot
        }
    }
}

final class MonitorSeries {
    private var seconds = MonitorRing(step: 1, capacity: 901)
    private var minutes = MonitorRing(step: 60, capacity: 1441)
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
                if Int(samples[i].end / 60) == Int(time / 60) { return samples[i].mean }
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
        minutes.add(value, time: time, segment: segment)
    }

    func samples(endingAt end: TimeInterval, duration: TimeInterval) -> [MonitorBucket] {
        let ring = duration <= 900 ? seconds : minutes
        return ring.samples(from: end - min(duration, 86400), to: end)
    }
}

@MainActor
final class MonitorHistory: ObservableObject {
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
        if time < end {
            series = MonitorMetric.allCases.map { _ in MonitorSeries() }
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
        // A fast HUD can sample at 10 Hz. Only invalidate the visible charts
        // on the shared temperature tick, even for repeated identical values.
        if visible && (flags.temperature != nil || needsRefresh) {
            needsRefresh = false
            objectWillChange.send()
        }
    }
}
