import Darwin
import Foundation
import os

/// Every mach_host_self() adds a send right, including repeat calls that
/// return the same port name. Keep ownership local to each system call.
func withHostPort<T>(_ body: (host_t) -> T) -> T {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    return body(host)
}

struct MemoryReader {
    let total: UInt64
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64
    var used: UInt64 { app + wired + compressed }
    var free: UInt64 { total - min(total, used + cached) }
    var fraction: Double { min(1, Double(used) / Double(total)) }

    private static let page = UInt64(sysconf(Int32(_SC_PAGESIZE)))
    private static let physical = ProcessInfo.processInfo.physicalMemory

    static func read() -> Self? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withHostPort { host in
            withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    host_statistics64(host, HOST_VM_INFO64, $0, &count)
                }
            }
        }
        guard result == KERN_SUCCESS, physical > 0 else { return nil }
        let appPages = max(0, Int64(info.internal_page_count) - Int64(info.purgeable_count))
        return Self(
            total: physical,
            app: UInt64(appPages) * page,
            wired: UInt64(info.wire_count) * page,
            compressed: UInt64(info.compressor_page_count) * page,
            cached: (UInt64(info.external_page_count) + UInt64(info.purgeable_count)) * page
        )
    }

    static func swap() -> (total: UInt64, used: UInt64)? {
        var size = 0
        guard sysctlbyname("vm.swapusage", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("vm.swapusage", &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
        return SwapParser.usage(from: buffer, size: size)
    }

    private static let logPressureFailure: Void = {
        Logger(subsystem: "com.semono.app", category: "sampler")
            .error("kern.memorystatus_vm_pressure_level read failed")
    }()

    static func pressure() -> Int? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            _ = logPressureFailure
            return nil
        }
        return MemoryPressure.level(fromRaw: Int(level))
    }
}
