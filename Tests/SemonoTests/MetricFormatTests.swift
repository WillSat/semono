import Testing
@testable import Semono

struct MetricFormatTests {
    @Test func memorySizePadsToFour() {
        #expect(MetricFormat.memorySize(0) == "  0B")
        #expect(MetricFormat.memorySize(999) == "999B")
        #expect(MetricFormat.memorySize(1_000) == "  1K")
        #expect(MetricFormat.memorySize(2_000_000) == "  2M")
        #expect(MetricFormat.memorySize(999_999) == "  1M")
        #expect(MetricFormat.memorySize(999_999_999) == "1.0G")
        #expect(MetricFormat.memorySize(2_300_000_000) == "2.3G")
        #expect(MetricFormat.memorySize(10_000_000_000) == " 10G")
    }

    @Test func hudSpeedPadsToFive() {
        #expect(MetricFormat.speed(-1) == "   0B")
        #expect(MetricFormat.speed(999) == " 999B")
        #expect(MetricFormat.speed(12_000) == "  12K")
    }
}

struct ColorScaleTests {
    @Test func normalizedRSSIBounds() {
        #expect(ColorScale.normalizedRSSI(0) == 0)
        #expect(ColorScale.normalizedRSSI(-30) == 0)
        #expect(ColorScale.normalizedRSSI(-60) == 0.5)
        #expect(ColorScale.normalizedRSSI(-90) == 1.0)
        #expect(ColorScale.normalizedRSSI(-100) == 1.0)
    }
}
