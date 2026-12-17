import Testing
@testable import Semono

struct MetricFormatTests {
    @Test @MainActor func everyIntegerPercentageSurvivesTheDeviceRoundTrip() {
        for number in 0...100 {
            let value = Double(number) / 100
            let frame = Sampler.Sample(gpuUsage: value, cpuUsage: value, memoryUsage: value)
            let expected = "\(number)%"
            #expect(HUDColumn.compute.readings(frame, blocks: false)[1].value == expected)
            #expect(HUDColumn.memory.readings(frame, blocks: false)[0].value == expected)
            for metric in [StatusBarMetric.cpu, .gpu, .memory] {
                #expect(metric.readout(from: frame).bottom == expected)
            }
        }
        #expect(MetricFormat.percent(0.296) == 30)
        #expect(MetricFormat.percent(-1) == 0)
        #expect(MetricFormat.percent(1.25) == 100)
        #expect(HelperProtocol.double("nan") == nil)
        #expect(HelperProtocol.double("inf") == nil)
    }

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
