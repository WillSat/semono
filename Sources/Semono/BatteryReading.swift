import Foundation
import IOKit

struct BatteryReading: Sendable {
    let level: Double?
    let health: Double?
    let cycles: Int?
    let watts: Double?
    let minutes: Int?
    let state: String
    let charging: Bool

    init(_ fields: [String: Any]) {
        let data = fields["BatteryData"] as? [String: Any]
        func number(_ key: String) -> Int? {
            ((fields[key] ?? data?[key]) as? NSNumber)?.intValue
        }
        func ratio(_ value: Int?, _ total: Int?) -> Double? {
            guard let value, let total, total > 0, value >= 0 else { return nil }
            return min(1, Double(value) / Double(total))
        }
        level = ratio(number("CurrentCapacity"), number("MaxCapacity"))
        let capacity = [number("NominalChargeCapacity"), number("AppleRawMaxCapacity")]
            .compactMap { $0 }.first { $0 > 0 }
        health = ratio(capacity, number("DesignCapacity"))
        cycles = number("CycleCount").flatMap { $0 >= 0 ? $0 : nil }
        // Some drivers expose a negative current as an unsigned two's-complement value.
        if let mv = number("Voltage"), (1...100_000).contains(mv),
           let raw = number("InstantAmperage") ?? number("Amperage"),
           (-100_000...100_000).contains(Int32(truncatingIfNeeded: raw)) {
            watts = Double(mv) * Double(Int32(truncatingIfNeeded: raw)) / 1_000_000
        } else {
            watts = nil
        }
        charging = fields["IsCharging"] as? Bool == true
        let full = fields["FullyCharged"] as? Bool == true
        let plugged = fields["ExternalConnected"] as? Bool
        if charging { state = "Charging" }
        else if plugged == true { state = full ? "Fully Charged" : "On AC Power" }
        else { state = plugged == false ? "Discharging" : "—" }
        // Some drivers expose the unknown-time sentinel alongside a valid fallback.
        if charging || plugged == false {
            let average = number(charging ? "AvgTimeToFull" : "AvgTimeToEmpty")
            minutes = [average, number("TimeRemaining")].compactMap { $0 }.first { (1..<65535).contains($0) }
        } else {
            minutes = nil
        }
    }

    static func read() -> Self? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let fields = properties?.takeRetainedValue() as? [String: Any],
              fields["BatteryInstalled"] as? Bool != false else { return nil }
        return Self(fields)
    }
}
