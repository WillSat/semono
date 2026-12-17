import Darwin
import Foundation
import IOKit

/// Used serially by the request loop. Discover supported sensors once per SMC
/// connection. Only the two read operations are used on this private interface.
final class SensorReader {
    private var connection: io_connect_t = 0
    private enum Encoding {
        case float, fixedPoint, unsignedByte, unsupported

        var size: UInt8 {
            switch self {
            case .float: 4
            case .fixedPoint: 2
            case .unsignedByte: 1
            case .unsupported: 0
            }
        }
    }

    private var encodings: [String: Encoding] = [:]
    private var fanCount: Int?
    private lazy var keys = Self.sensorKeys()

    deinit { disconnect() }

    func temperaturePayload(for command: String) -> String {
        var fields: [String] = []
        var requested: [String] = []
        if command == "temp" || command == "temp-cpu" { requested += keys.cpu }
        if command == "temp" || command == "temp-gpu" { requested += keys.gpu }
        if !requested.isEmpty, connect() {
            var failed = false
            for key in requested {
                guard connection != 0 else { break }
                guard encoding(for: key) == .float else { continue }
                guard let value = readValue(key, as: .float) else {
                    failed = true
                    continue
                }
                if value > 0 && value < 130 { fields.append("\(key)=\(value)") }
            }
            if failed && fields.isEmpty { disconnect() }
        }
        if command == "temp" || command == "temp-bat", let value = battery() {
            fields.append("BAT=\(value)")
        }
        return fields.isEmpty ? "na" : fields.joined(separator: " ")
    }

    /// PSTR reports system power in watts on supported Apple Silicon Macs.
    /// Probe the key instead of assuming support from the model or OS version.
    func systemWatts() -> Float? {
        guard connect(), encoding(for: "PSTR") == .float else { return nil }
        return readValue("PSTR", as: .float)
    }

    /// Fan discovery is opt-in and cached for this connection. AppleSMC keys
    /// are undocumented. Never infer that missing telemetry means zero RPM.
    func fanPayload() -> String {
        guard connect() else { return "na na na" }
        if fanCount == nil, encoding(for: "FNum") == .unsignedByte,
           let number = readValue("FNum", as: .unsignedByte) {
            fanCount = Int(number)
        }
        guard let count = fanCount else { return "na na na" }

        func rpm(_ index: Int) -> String {
            guard index < count, connection != 0 else { return "na" }
            let key = "F\(index)Ac"
            let type = encoding(for: key)
            guard type == .float || type == .fixedPoint,
                  let value = readValue(key, as: type),
                  value >= 0, value <= Float(UInt16.max) else { return "na" }
            return String(Int(value.rounded()))
        }
        return "\(count) \(rpm(0)) \(rpm(1))"
    }

    private func connect() -> Bool {
        if connection != 0 { return true }
        let service = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        return IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS
    }

    private func disconnect() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        encodings.removeAll()
        fanCount = nil
    }

    private func encoding(for key: String) -> Encoding {
        if let known = encodings[key] { return known }
        guard let reply = call(key, operation: .readInfo) else { return .unsupported }
        let type: Encoding = reply.withUnsafeBytes { bytes in
            let size = bytes.loadUnaligned(fromByteOffset: 28, as: UInt32.self)
            let format = bytes.loadUnaligned(fromByteOffset: 32, as: UInt32.self)
            switch (size, format) {
            case (4, 0x666c7420): return .float        // 'flt '
            case (2, 0x66706532): return .fixedPoint   // 'fpe2'
            case (1, 0x75693820): return .unsignedByte // 'ui8 '
            default: return .unsupported
            }
        }
        encodings[key] = type
        return type
    }

    private func readValue(_ key: String, as type: Encoding) -> Float? {
        guard type != .unsupported,
              let reply = call(key, operation: .readValue, size: type.size) else { return nil }
        switch type {
        case .float: return reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 48, as: Float.self) }
        case .fixedPoint: return Float(UInt16(reply[48]) << 8 | UInt16(reply[49])) / 4
        case .unsignedByte: return Float(reply[48])
        case .unsupported: return nil
        }
    }

    private enum Operation: UInt8 { case readInfo = 9, readValue = 5 }

    // AppleSMC selector 2 uses an 80-byte SMCKeyData packet. Use explicit
    // offsets to keep Swift struct layout and padding out of the ABI.
    private func call(_ key: String, operation: Operation, size dataSize: UInt8 = 0) -> [UInt8]? {
        guard key.utf8.count == 4 else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        input.replaceSubrange(0..<4, with: key.utf8.reversed())
        input[42] = operation.rawValue
        input[28] = dataSize
        var output = [UInt8](repeating: 0, count: 80)
        var size = output.count
        let result = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, source.count, destination.baseAddress, &size)
            }
        }
        guard result == KERN_SUCCESS, size == output.count else {
            disconnect()
            return nil
        }
        guard output[40] == 0 else {
            if operation == .readInfo { encodings[key] = .unsupported }
            return nil
        }
        return output
    }

    private func battery() -> Double? {
        for name in ["AppleSmartBatteryPack", "AppleSmartBattery"] {
            let service = IOServiceGetMatchingService(0, IOServiceMatching(name))
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            let data = property("BatteryData") as? [String: Any]
            for raw in [data?["Temperature"], property("Temperature")] {
                if let number = raw as? NSNumber {
                    let value = number.doubleValue / 100
                    if value > 0 && value < 130 { return value }
                }
            }
        }
        return nil
    }

    // Key names vary by generation. Never substitute unrelated PMU or
    // enclosure readings for an unavailable CPU or GPU sensor.
    private static func sensorKeys() -> (cpu: [String], gpu: [String]) {
        var brand = [CChar](repeating: 0, count: 128)
        var size = brand.count
        guard sysctlbyname("machdep.cpu.brand_string", &brand, &size, nil, 0) == 0 else { return ([], []) }
        let model = String(decoding: brand.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        let cpu: String
        let gpu: String
        switch model.split(separator: " ").dropFirst().first {
        case "M1":
            cpu = "Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b Tp09 Tp0T"
            gpu = "Tg05 Tg0D Tg0L Tg0T"
        case "M2":
            cpu = "Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j Tp1h Tp1t Tp1p Tp1l"
            gpu = "Tg0f Tg0j"
        case "M3":
            cpu = "Tp04 Tp05 Tp06 Tp0C Tp0D Tp0E Tp0K Tp0L Tp0M Tp0a Tp0b Tp0c Tp0g Tp0h Tp0i"
            gpu = "Tg04 Tg05 Tg0C Tg0D Tg0K Tg0L"
        case "M4":
            cpu = "Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e Te05 Te0S Te09 Te0H"
            gpu = "Tg0G Tg0H Tg1U Tg1k Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k"
        case "M5":
            cpu = "Tp00 Tp04 Tp08 Tp0C Tp0O Tp0R Tp0U"
            gpu = "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g"
        default:
            return ([], [])
        }
        return (cpu.components(separatedBy: " "), gpu.components(separatedBy: " "))
    }
}
