import AppKit
import Darwin
import Foundation

struct MemoryProcess: Sendable {
    let pid: Int32
    let bytes: UInt64
}

struct MemoryCategory: Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case app
        case wired
        case compressed
        case cached
        case free

        var titleKey: String {
            switch self {
            case .app: "App Memory"
            case .wired: "Wired"
            case .compressed: "Compressed"
            case .cached: "Cached Files"
            case .free: "Free"
            }
        }
    }

    let kind: Kind
    let bytes: UInt64
    var id: String { kind.rawValue }
}

struct MemoryMonitorSnapshot: Sendable {
    let totalBytes: UInt64
    let appBytes: UInt64
    let wiredBytes: UInt64
    let compressedBytes: UInt64
    let cachedBytes: UInt64
    let freeBytes: UInt64
    let swapUsedBytes: UInt64?
    let swapTotalBytes: UInt64?
    let pressureLevel: Int?
    let processes: [MemoryProcess]
    let timestamp: Date

    var usedBytes: UInt64 { appBytes + wiredBytes + compressedBytes }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(usedBytes) / Double(totalBytes))
    }

    var swapFraction: Double {
        guard let used = swapUsedBytes, let total = swapTotalBytes, total > 0 else { return 0 }
        return min(1, Double(used) / Double(total))
    }

    var categories: [MemoryCategory] {
        [
            MemoryCategory(kind: .app, bytes: appBytes),
            MemoryCategory(kind: .wired, bytes: wiredBytes),
            MemoryCategory(kind: .compressed, bytes: compressedBytes),
            MemoryCategory(kind: .cached, bytes: cachedBytes),
            MemoryCategory(kind: .free, bytes: freeBytes),
        ]
    }
}

struct MemoryAppUsage: Identifiable {
    let id: Int32
    let name: String
    let icon: NSImage?
    let bytes: UInt64
    let percentOfTotal: Double
}

enum MemoryMonitorSampler {
    static func sample(appPIDs: [Int32]) -> MemoryMonitorSnapshot? {
        guard let memory = MemoryReader.read() else { return nil }
        let swap = MemoryReader.swap()
        return MemoryMonitorSnapshot(
            totalBytes: memory.total,
            appBytes: memory.app,
            wiredBytes: memory.wired,
            compressedBytes: memory.compressed,
            cachedBytes: memory.cached,
            freeBytes: memory.free,
            swapUsedBytes: swap?.used,
            swapTotalBytes: swap.flatMap { $0.total > 0 ? $0.total : nil },
            pressureLevel: MemoryReader.pressure(),
            processes: topApps(pids: appPIDs),
            timestamp: Date()
        )
    }

    /// Filter to GUI applications before ranking. A busy host can easily
    /// have dozens of background services ahead of the first application.
    static func topApps(
        pids: [Int32],
        footprint: (Int32) -> UInt64? = physicalFootprint,
        rss: (Int32) -> UInt64? = residentBytes
    ) -> [MemoryProcess] {
        let apps = pids.compactMap { pid -> MemoryProcess? in
            guard pid > 0, let bytes = footprint(pid) ?? rss(pid), bytes > 0 else { return nil }
            return MemoryProcess(pid: pid, bytes: bytes)
        }
        return Array(apps.sorted {
            $0.bytes == $1.bytes ? $0.pid < $1.pid : $0.bytes > $1.bytes
        }.prefix(10))
    }

    private static func residentBytes(pid: Int32) -> UInt64? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return info.pti_resident_size
    }

    private static func physicalFootprint(pid: Int32) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            let raw = UnsafeMutableRawPointer(infoPtr)
                .assumingMemoryBound(to: rusage_info_t?.self)
            return proc_pid_rusage(pid, RUSAGE_INFO_V4, raw)
        }
        guard result == 0, info.ri_phys_footprint > 0 else { return nil }
        return info.ri_phys_footprint
    }
}

@MainActor
final class MemoryMonitorStore: ObservableObject {
    @Published private(set) var snapshot: MemoryMonitorSnapshot?
    @Published private(set) var apps: [MemoryAppUsage] = []
    private var refreshTask: Task<Void, Never>?

    private var timer: Timer?
    private var interval: TimeInterval = 3
    private var isRunning = false
    private var suspended = false

    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        suspended = value
        if value {
            cancelRefresh()
        } else if isRunning {
            start(interval: interval)
        }
    }

    func start(interval: TimeInterval) {
        self.interval = max(1, interval)
        isRunning = true
        guard !suspended else { return }
        refresh()
        scheduleTimer()
    }

    func stop() {
        isRunning = false
        cancelRefresh()
    }

    private func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        timer?.invalidate()
        timer = nil
    }

    func updateInterval(_ interval: TimeInterval) {
        self.interval = max(1, interval)
        guard isRunning, !suspended else { return }
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let timer = Timer(fire: Date(timeIntervalSinceNow: interval), interval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = min(0.5, interval * 0.1)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard isRunning, !suspended, refreshTask == nil else { return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let pids = apps.map(\.processIdentifier)
        refreshTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                MemoryMonitorSampler.sample(appPIDs: pids)
            }.value
            guard !Task.isCancelled, let self else { return }
            defer { refreshTask = nil }
            guard let snapshot else { return }
            self.snapshot = snapshot
            self.apps = snapshot.processes.compactMap { process in
                guard let app = apps.first(where: { $0.processIdentifier == process.pid }),
                      !app.isTerminated else { return nil }
                return MemoryAppUsage(
                    id: process.pid,
                    name: app.localizedName ?? app.executableURL?.lastPathComponent ?? String(process.pid),
                    icon: app.icon,
                    bytes: process.bytes,
                    percentOfTotal: Double(process.bytes) / Double(snapshot.totalBytes)
                )
            }
        }
    }
}
