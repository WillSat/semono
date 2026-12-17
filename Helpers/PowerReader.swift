import Dispatch

/// Both helper commands return milliwatts. Read the battery registry only
/// when the SMC has no usable system-power reading for this sample.
struct PowerReader {
    private var cached: (time: UInt64, payload: String)?

    mutating func payload(now: UInt64 = DispatchTime.now().uptimeNanoseconds,
                          systemWatts: () -> Float?, batteryMilliwatts: () -> Double?) -> String {
        if let cached, now >= cached.time, now - cached.time < 1_000_000_000 {
            return cached.payload
        }
        let value = systemWatts().flatMap { Self.validMilliwatts(Double($0) * 1000) }
            ?? batteryMilliwatts().flatMap(Self.validMilliwatts)
        let payload = value.map { String($0) } ?? "na"
        cached = (now, payload)
        return payload
    }

    private static func validMilliwatts(_ value: Double) -> Int? {
        // A running Mac cannot be drawing zero watts. Reject uninitialized
        // sensors, nonfinite values and out-of-range counters before conversion.
        guard (1...1_000_000).contains(value) else { return nil }
        return Int(value.rounded())
    }
}
