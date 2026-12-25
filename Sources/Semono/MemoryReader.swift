import Darwin
import WidgetSupport

extension MemoryReader {
    static func swap() -> (total: UInt64, used: UInt64)? {
        var size = 0
        guard sysctlbyname("vm.swapusage", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("vm.swapusage", &buffer, &size, nil, 0) == 0, size > 0 else { return nil }
        return SwapParser.usage(from: buffer, size: size)
    }
}
