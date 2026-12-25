import Foundation
import Darwin

struct ProcessReading: Sendable, Identifiable {
    let id: Int32
    let started: UInt64
    let name: String
    let footprint: UInt64
    let cpuTicks: UInt64
    let timestamp: UInt64
    var cpu: Double?

    // rusage CPU time and mach_absolute_time share the same timebase.
    // One fully occupied core is 100%. Never compare across PID reuse.
    func usage(since old: ProcessReading?) -> Double? {
        guard let old, id == old.id, started == old.started,
              timestamp > old.timestamp, cpuTicks >= old.cpuTicks else { return nil }
        return Double(cpuTicks - old.cpuTicks) / Double(timestamp - old.timestamp) * 100
    }

    static func snapshot(previous: [Int32: Self]) -> [Int32: Self] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        var pids = [Int32](repeating: 0, count: Int(count) + 128)
        let bytes = Int32(pids.count * MemoryLayout<Int32>.stride)
        let actual = proc_listallpids(&pids, bytes)
        guard actual > 0 else { return [:] }
        var readings: [Int32: Self] = [:]
        var buffer = [CChar](repeating: 0, count: 256)
        for pid in pids.prefix(Int(actual)) where pid > 0 {
            var info = rusage_info_v2()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard result == 0 else { continue }
            let timestamp = mach_absolute_time()
            let length = proc_name(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            var row = Self(id: pid, started: info.ri_proc_start_abstime,
                           name: String(decoding: buffer.prefix(Int(length)).map(UInt8.init(bitPattern:)), as: UTF8.self),
                           footprint: info.ri_phys_footprint,
                           cpuTicks: info.ri_user_time + info.ri_system_time, timestamp: timestamp)
            row.cpu = row.usage(since: previous[pid])
            readings[pid] = row
        }
        return readings
    }

    static func top(_ readings: [Int32: Self], byMemory: Bool) -> [Self] {
        let valid = readings.values.filter { byMemory || $0.cpu != nil }
        return Array(valid.sorted {
            let a = byMemory ? Double($0.footprint) : $0.cpu ?? 0
            let b = byMemory ? Double($1.footprint) : $1.cpu ?? 0
            return a == b ? $0.id < $1.id : a > b
        }.prefix(5))
    }
}
