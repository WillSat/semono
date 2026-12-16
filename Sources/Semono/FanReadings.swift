/// A stopped fan is 0 RPM. A missing fan or unavailable reading is nil.
struct FanReadings: Sendable, Equatable {
    let count: Int?
    let firstRPM: Int?
    let secondRPM: Int?

    init(_ payload: String = "") {
        guard let fields = HelperProtocol.fields(payload, count: 3),
              let number = UInt8(fields[0]) else {
            count = nil
            firstRPM = nil
            secondRPM = nil
            return
        }
        count = Int(number)
        firstRPM = number >= 1 ? UInt16(fields[1]).map(Int.init) : nil
        secondRPM = number >= 2 ? UInt16(fields[2]).map(Int.init) : nil
    }
}
