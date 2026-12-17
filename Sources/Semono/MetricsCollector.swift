import Foundation
import Darwin
import Dispatch

// MARK: - Sampling scope

/// What the sampling loop is allowed to read.
///
/// This is the intersection of the two visible surfaces: the HUD columns are
/// only worth reading while the HUD is displayed, and the menu bar metric only
/// while the status item itself is on screen. When neither is visible the
/// scope is `.none`. The coordinator adds demand from the open temperature tool.
enum SamplingScope: Equatable {
    /// HUD and menu bar are both on screen.
    case full
    /// HUD is visible, but the menu bar (and with it the status item) is not.
    case hudOnly
    /// HUD is hidden, but the menu bar is visible.
    case statusBarOnly
    /// Neither the HUD nor menu bar is visible.
    case none

    var showsHUD: Bool {
        self == .full || self == .hudOnly
    }

    var showsStatusBar: Bool {
        self == .full || self == .statusBarOnly
    }

    /// The user-visible surfaces are the inputs; the scope is the result.
    static func resolve(hudVisible: Bool, statusBarVisible: Bool) -> SamplingScope {
        switch (hudVisible, statusBarVisible) {
        case (true, true): .full
        case (true, false): .hudOnly
        case (false, true): .statusBarOnly
        case (false, false): .none
        }
    }
}

/// What the UI currently asks to see, independent of whether the HUD is asleep.
/// Resolved when settings or surface visibility changes.
struct SamplingDemand: Equatable {
    var computeColumn = true
    var temperatureColumn = true
    var fanColumn = false
    var memoryColumn = true
    var storageColumn = true
    var networkColumn = true
    var statusBarMetric: StatusBarMetric = .cpu

    @MainActor
    static func current() -> SamplingDemand {
        let s = SettingsStore.shared
        return SamplingDemand(
            computeColumn: s.showComputeColumn,
            temperatureColumn: s.showTemperatureColumn,
            fanColumn: s.showFanColumn,
            memoryColumn: s.showMemoryColumn,
            storageColumn: s.showStorageColumn,
            networkColumn: s.showNetworkColumn,
            statusBarMetric: StatusBarMetric(rawValue: s.statusBarMetric) ?? .cpu
        )
    }
}

// MARK: - Sampler

/// Collects one metrics snapshot off the main actor. All heavy work (IOKit
/// walks, CoreWLAN, helper subprocesses, mach/sysctl calls) runs on the
/// cooperative pool; the main actor only receives the finished `Sample`.
struct Sampler: Sendable {
    struct Flags: Sendable, Equatable {
        var collectGPU: Bool
        var collectCPU: Bool
        var collectMemory: Bool
        var collectSwap: Bool
        var collectPower: Bool
        var collectStorage: Bool
        var collectNetwork: Bool
        var collectThermal: Bool
        var collectFans: Bool

        var temperature: TemperatureDemand?
        var needsHelper: Bool { collectFans || temperature != nil || helperCommand != nil }

        var helperCommand: String? {
            switch (collectGPU, collectPower, collectStorage) {
            case (true, true, true): "all"
            case (true, true, false): "gpu+power"
            case (true, false, true): "gpu+disk"
            case (false, true, true): "power+disk"
            case (true, false, false): "gpu"
            case (false, true, false): "power"
            case (false, false, true): "disk"
            case (false, false, false): nil
            }
        }

        static let none = forTick(scope: .none, demand: SamplingDemand())

        var hasFastReadings: Bool {
            collectGPU || collectCPU || collectMemory || collectSwap || collectStorage || collectNetwork || collectThermal
        }

        /// Newly enabled groups can be sampled without moving the next shared tick.
        func subtracting(_ other: Flags) -> Flags {
            Flags(collectGPU: collectGPU && !other.collectGPU,
                  collectCPU: collectCPU && !other.collectCPU,
                  collectMemory: collectMemory && !other.collectMemory,
                  collectSwap: collectSwap && !other.collectSwap,
                  collectPower: collectPower && !other.collectPower,
                  collectStorage: collectStorage && !other.collectStorage,
                  collectNetwork: collectNetwork && !other.collectNetwork,
                  collectThermal: collectThermal && !other.collectThermal,
                  collectFans: collectFans && !other.collectFans,
                  temperature: temperature == other.temperature ? nil : temperature)
        }

        var isEmpty: Bool {
            !hasFastReadings && !collectPower && !collectFans && temperature == nil
        }

        /// One tick's work. Every flag is justified by something actually on
        /// screen: HUD columns only while the HUD is displayed, and exactly the
        /// status bar metric while the status item is visible. A hidden menu
        /// bar contributes nothing, even if its metric is configured.
        static func forTick(scope: SamplingScope, demand: SamplingDemand) -> Flags {
            let columns = scope.showsHUD
            let bar: StatusBarMetric = scope.showsStatusBar ? demand.statusBarMetric : .icon
            return Flags(
                collectGPU: (columns && demand.computeColumn) || bar == .gpu,
                collectCPU: (columns && demand.computeColumn) || bar == .cpu,
                collectMemory: (columns && demand.memoryColumn) || bar == .memory || bar == .compressed,
                collectSwap: columns && demand.memoryColumn,
                collectPower: (columns && demand.computeColumn) || bar == .pwr,
                collectStorage: columns && demand.storageColumn,
                collectNetwork: (columns && demand.networkColumn) || bar == .network,
                collectThermal: columns && demand.storageColumn,
                collectFans: columns && demand.fanColumn,
                temperature: columns && demand.temperatureColumn ? .all : TemperatureDemand(metric: bar)
            )
        }
    }

    struct Sample: Sendable, Equatable {
        var gpuUsage: Double?
        var cpuUsage: Double?
        var memoryUsage: Double?
        var powerUsage: Double?
        var downloadSpeed: Double?
        var uploadSpeed: Double?
        var networkType: String?
        var wifiRSSI: Int?
        var compressedBytes: UInt64?
        var compressedRatio: Double?
        var swapBytes: UInt64?
        var swapRatio: Double?
        var diskReadSpeed: Double?
        var diskWriteSpeed: Double?
        var thermalState: Int?
        var temperatures = TemperatureReadings()
        var fans = FanReadings()

        /// Copy even nil results for attempted reads. Only skipped readings
        /// retain their previous values.
        mutating func merge(_ sample: Sample, for flags: Flags) {
            if flags.collectCPU { cpuUsage = sample.cpuUsage }
            if flags.collectGPU { gpuUsage = sample.gpuUsage }
            if flags.collectPower { powerUsage = sample.powerUsage }
            if flags.collectFans { fans = sample.fans }
            if flags.collectThermal { thermalState = sample.thermalState }
            if flags.temperature != nil { temperatures = sample.temperatures }
            if flags.collectMemory {
                memoryUsage = sample.memoryUsage
                compressedBytes = sample.compressedBytes
                compressedRatio = sample.compressedRatio
            }
            if flags.collectSwap {
                swapBytes = sample.swapBytes
                swapRatio = sample.swapRatio
            }
            if flags.collectStorage {
                diskReadSpeed = sample.diskReadSpeed
                diskWriteSpeed = sample.diskWriteSpeed
            }
            if flags.collectNetwork {
                networkType = sample.networkType
                wifiRSSI = sample.wifiRSSI
                downloadSpeed = sample.downloadSpeed
                uploadSpeed = sample.uploadSpeed
            }
        }
    }

    // Slow-moving readings are cached and refreshed on longer intervals. All
    // instants are monotonic nanoseconds, never wall-clock Date values.
    private static let connCacheInterval: UInt64 = 15_000_000_000
    private static let swapCacheInterval: UInt64 = 10_000_000_000

    private var prevCPULoad: CPULoad?
    private var prevNetRx: UInt64 = 0
    private var prevNetTx: UInt64 = 0
    private var prevNetTime: UInt64 = 0
    private var prevNetInterface: String?
    private var hasPrevNet: Bool = false
    private var prevDiskReadBytes: UInt64 = 0
    private var prevDiskWriteBytes: UInt64 = 0
    private var prevDiskTime: UInt64 = 0
    private var hasPrevDisk: Bool = false
    private var connCacheTime: UInt64 = 0
    private var cachedConnType: String?
    private var cachedRSSI: Int?
    private var cachedInterfaceName: String?
    private var swapCacheTime: UInt64 = 0
    private var cachedSwap: (UInt64?, Double?) = (nil, nil)

    /// Discard only interrupted measurements. A continuously visible CPU
    /// or network readout should not flash a dash when another column changes.
    mutating func retainBaselines(for flags: Flags) {
        if !flags.collectCPU { prevCPULoad = nil }
        if !flags.collectStorage { hasPrevDisk = false }
        if !flags.collectNetwork { invalidateConnectionCache() }
        if !flags.collectSwap { swapCacheTime = 0 }
    }

    /// Forces the next network sample to re-resolve the primary interface
    /// before reading counters. Called while the sampler is otherwise idle
    /// between ticks; no need to reset CPU/disk baselines.
    mutating func invalidateConnectionCache() {
        connCacheTime = 0
        cachedConnType = nil
        cachedRSSI = nil
        cachedInterfaceName = nil
        hasPrevNet = false
        prevNetInterface = nil
    }

    @concurrent mutating func sampleOnce(flags: Flags) async -> Sample {
        var s = Sample()
        let now = Self.monotonicNow()

        if let command = flags.helperCommand {
            switch command {
            case "gpu": s.gpuUsage = await Self.readGPU()
            case "power": s.powerUsage = await Self.readPower()
            case "disk":
                let bytes = await Self.readDiskBytes()
                (s.diskReadSpeed, s.diskWriteSpeed) = readDisk(bytes, now: Self.monotonicNow())
            default:
                let (gpu, power, disk) = await Self.readCombined(command)
                if flags.collectGPU { s.gpuUsage = gpu }
                if flags.collectPower { s.powerUsage = power }
                if flags.collectStorage {
                    (s.diskReadSpeed, s.diskWriteSpeed) = readDisk(disk, now: Self.monotonicNow())
                }
            }
        }
        guard !Task.isCancelled else { return Sample() }
        if let temperature = flags.temperature {
            s.temperatures = TemperatureReadings(await StatsHelper.shared.query(temperature.rawValue))
            guard !Task.isCancelled else { return Sample() }
        }
        if flags.collectFans {
            s.fans = FanReadings(await StatsHelper.shared.query("fans"))
            guard !Task.isCancelled else { return Sample() }
        }
        if flags.collectCPU { s.cpuUsage = readCPU() }
        // Both readouts come from the same host_statistics64 snapshot.
        if flags.collectMemory, let memory = MemoryReader.read() {
            s.memoryUsage = memory.fraction
            s.compressedBytes = memory.compressed
            s.compressedRatio = Double(memory.compressed) / Double(memory.total)
        }
        if flags.collectSwap {
            if Self.intervalElapsed(now: now, since: swapCacheTime, interval: Self.swapCacheInterval) {
                if let swap = MemoryReader.swap() {
                    let ratio = swap.total > 0 ? min(1, Double(swap.used) / Double(swap.total)) : 0
                    cachedSwap = (swap.used, ratio)
                } else {
                    cachedSwap = (nil, nil)
                }
                swapCacheTime = now
            }
            (s.swapBytes, s.swapRatio) = cachedSwap
        }

        if flags.collectThermal {
            s.thermalState = Self.readThermalState()
        }

        if flags.collectNetwork {
            // Resolve the interface before reading counters. The old order
            // read the default "en0" baseline first and only then discovered
            // the real primary interface, so the second tick diffed counters
            // across two different interfaces.
            if !hasPrevNet && cachedInterfaceName != nil
                || Self.intervalElapsed(now: now, since: connCacheTime, interval: Self.connCacheInterval)
            {
                let info = HardwareConnection.read()
                cachedConnType = info.type
                cachedRSSI = info.rssi
                cachedInterfaceName = info.interface
                connCacheTime = now
            }
            (s.downloadSpeed, s.uploadSpeed) = readNetwork(now: Self.monotonicNow())
            s.networkType = cachedConnType
            s.wifiRSSI = cachedRSSI
        }

        return s
    }

    // MARK: - CPU

    private mutating func readCPU() -> Double? {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t!
        var numCpuInfo: mach_msg_type_number_t = 0

        let result = withHostPort { host in
            host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCpuInfo)
        }
        guard result == KERN_SUCCESS, cpuInfo != nil else {
            prevCPULoad = nil
            return nil
        }

        let cpuCount = Int(numCPUs)
        // The kernel promises cpuCount * kCPUStateMax entries; if a future
        // build ever returns fewer, bail before indexing past the buffer.
        guard Int(numCpuInfo) >= cpuCount * Int(Self.kCPUStateMax) else {
            Self.releaseCpuInfo(cpuInfo, count: numCpuInfo)
            prevCPULoad = nil
            return nil
        }
        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        for i in 0..<cpuCount {
            let base = Int(Self.kCPUStateMax) * i
            user += UInt64(UInt32(bitPattern: cpuInfo[Int(base + Int(Self.kCPUStateUser))]))
            system += UInt64(UInt32(bitPattern: cpuInfo[Int(base + Int(Self.kCPUStateSystem))]))
            idle += UInt64(UInt32(bitPattern: cpuInfo[Int(base + Int(Self.kCPUStateIdle))]))
            nice += UInt64(UInt32(bitPattern: cpuInfo[Int(base + Int(Self.kCPUStateNice))]))
        }

        Self.releaseCpuInfo(cpuInfo, count: numCpuInfo)

        let current = CPULoad(user: user, system: system, nice: nice, idle: idle)
        let aggregate = CPUUsage.fraction(previous: prevCPULoad, current: current)
        prevCPULoad = current
        return aggregate
    }

    // MARK: - Thermal

    private static func readThermalState() -> Int {
        Int(ProcessInfo.processInfo.thermalState.rawValue)
    }

    // MARK: - GPU

    private static func readGPU() async -> Double? {
        let raw = await StatsHelper.shared.query("gpu")
        guard let percent = HelperProtocol.double(raw) else { return nil }
        return min(1.0, max(0, percent / 100.0))
    }

    /// All combined requests share a four-field response and one round trip.
    private static func readCombined(_ command: String) async -> (gpu: Double?, power: Double?, disk: (UInt64, UInt64)?) {
        let raw = await StatsHelper.shared.query(command)
        guard let fields = HelperProtocol.fields(raw, count: 4) else {
            return (nil, nil, nil)
        }
        let gpu = HelperProtocol.double(fields[0]).map { min(1.0, max(0, $0 / 100.0)) }
        let power = HelperProtocol.double(fields[1]).map { max(0, $0 / 1000.0) }
        guard let read = HelperProtocol.uint64(fields[2]),
              let write = HelperProtocol.uint64(fields[3]) else { return (gpu, power, nil) }
        return (gpu, power, (read, write))
    }

    // MARK: - Power

    private static func readPower() async -> Double? {
        // The helper reports milliwatts (AppleSmartBattery SystemLoad), or
        // `na` on machines without a battery / telemetry key.
        let raw = await StatsHelper.shared.query("power")
        return HelperProtocol.double(raw).map { max(0, $0 / 1000.0) }
    }

    // MARK: - Disk

    private mutating func readDisk(_ bytes: (UInt64, UInt64)?, now: UInt64) -> (Double?, Double?) {
        guard let (r, w) = bytes else {
            // Sampling failed (helper down): drop the baseline so the next
            // reading re-baselines instead of reporting a rate that includes
            // the downtime.
            hasPrevDisk = false
            return (nil, nil)
        }

        guard hasPrevDisk else {
            prevDiskReadBytes = r; prevDiskWriteBytes = w; prevDiskTime = now
            hasPrevDisk = true
            return (nil, nil)
        }

        guard let dt = RateMath.seconds(from: prevDiskTime, to: now),
              let readSpeed = RateMath.bytesPerSecond(previous: prevDiskReadBytes, current: r, seconds: dt),
              let writeSpeed = RateMath.bytesPerSecond(previous: prevDiskWriteBytes, current: w, seconds: dt)
        else {
            hasPrevDisk = false
            return (nil, nil)
        }

        prevDiskReadBytes = r; prevDiskWriteBytes = w; prevDiskTime = now
        return (readSpeed, writeSpeed)
    }

    private static func readDiskBytes() async -> (UInt64, UInt64)? {
        let raw = await StatsHelper.shared.query("disk")
        guard let fields = HelperProtocol.fields(raw, count: 2),
              let r = HelperProtocol.uint64(fields[0]),
              let w = HelperProtocol.uint64(fields[1])
        else { return nil }
        return (r, w)
    }

    // MARK: - Network Bytes

    private mutating func readNetwork(now: UInt64) -> (Double?, Double?) {
        guard let interface = cachedInterfaceName,
              let counters = NetworkCounters.read(interfaceName: interface)
        else {
            // Sampling failed or there is no primary service: drop the
            // baseline so a later reading cannot span the outage.
            hasPrevNet = false
            prevNetInterface = nil
            return (nil, nil)
        }

        guard hasPrevNet, prevNetInterface == interface else {
            prevNetRx = counters.receivedBytes
            prevNetTx = counters.sentBytes
            prevNetTime = now
            prevNetInterface = interface
            hasPrevNet = true
            return (nil, nil)
        }

        guard let dt = RateMath.seconds(from: prevNetTime, to: now),
              let down = RateMath.bytesPerSecond(previous: prevNetRx, current: counters.receivedBytes, seconds: dt),
              let up = RateMath.bytesPerSecond(previous: prevNetTx, current: counters.sentBytes, seconds: dt)
        else {
            // A counter regression means the interface was reset or replaced;
            // the next tick establishes a fresh baseline.
            hasPrevNet = false
            prevNetInterface = nil
            return (nil, nil)
        }

        prevNetRx = counters.receivedBytes; prevNetTx = counters.sentBytes; prevNetTime = now
        return (down, up)
    }

    // MARK: - Shared helpers

    private static func monotonicNow() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    private static func intervalElapsed(now: UInt64, since: UInt64, interval: UInt64) -> Bool {
        guard since != 0, now >= since else { return since == 0 }
        return now - since >= interval
    }

    private static func releaseCpuInfo(_ info: processor_info_array_t, count: mach_msg_type_number_t) {
        let size = vm_size_t(MemoryLayout<integer_t>.stride * Int(count))
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
    }

    private static let kCPUStateMax    = Int32(4)
    private static let kCPUStateUser   = Int32(0)
    private static let kCPUStateSystem = Int32(1)
    private static let kCPUStateIdle   = Int32(2)
    private static let kCPUStateNice   = Int32(3)
}

private typealias processor_info_array_t = UnsafeMutablePointer<integer_t>
