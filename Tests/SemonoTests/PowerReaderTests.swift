import Testing
@testable import stats_helper

struct PowerReaderTests {
    @Test func smcDoesNotRequireBatteryAndSharesOneSecondCache() {
        var reader = PowerReader()
        var reads = 0
        func sample(_ now: UInt64) -> String {
            reader.payload(now: now, systemWatts: {
                reads += 1
                return 4.1238
            }, batteryMilliwatts: {
                Issue.record("Battery should not be queried for a valid PSTR")
                return nil
            })
        }
        #expect(sample(0) == "4124")
        #expect(sample(999_999_999) == "4124")
        #expect(reads == 1)
        #expect(sample(1_000_000_000) == "4124")
        #expect(reads == 2)
    }

    @Test func unavailableAndInvalidReadingsFallBackWithoutChangingUnits() {
        var reader = PowerReader()
        let invalid: [Float?] = [nil, .nan, .infinity, -1, 0, .greatestFiniteMagnitude]
        for (index, watts) in invalid.enumerated() {
            let value = reader.payload(now: UInt64(index) * 1_000_000_000,
                                       systemWatts: { watts }, batteryMilliwatts: { 4071 })
            #expect(value == "4071")
        }
        #expect(reader.payload(now: 6_000_000_000, systemWatts: { nil }, batteryMilliwatts: { nil }) == "na")
        #expect(reader.payload(now: 7_000_000_000, systemWatts: { nil }, batteryMilliwatts: { 0 }) == "na")
        #expect(reader.payload(now: 8_000_000_000, systemWatts: { 7.5 }, batteryMilliwatts: { nil }) == "7500")
    }
}
