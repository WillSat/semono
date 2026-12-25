import Darwin
import Foundation

/// Every mach_host_self() adds a send right, including repeat calls that
/// return the same port name. Keep ownership local to each system call.
package func withHostPort<T>(_ body: (host_t) -> T) -> T {
    let host = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, host) }
    return body(host)
}

package struct MemoryReader {
    package let total: UInt64
    let app: UInt64
    let wired: UInt64
    package let compressed: UInt64
    var used: UInt64 { app + wired + compressed }
    package var fraction: Double { min(1, Double(used) / Double(total)) }

    private static let page = UInt64(sysconf(Int32(_SC_PAGESIZE)))
    private static let physical = ProcessInfo.processInfo.physicalMemory

    package static func read() -> Self? {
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
            compressed: UInt64(info.compressor_page_count) * page
        )
    }
}
