import AppKit
import Testing
@testable import Semono

struct HUDPresentationTests {
    private let style = HUDStyle(columns: [.compute, .temperature, .memory, .network], palette: .classic,
                                 opacity: 0.95, fontName: "DepartureMono-Regular", scale: 1, blocks: false)
    private let sample = Sampler.Sample(
        gpuUsage: 0.08, cpuUsage: 0.32, memoryUsage: 0.68, powerUsage: 8.4,
        downloadSpeed: 3_200_000, uploadSpeed: 68_000, networkType: "WiFi", wifiRSSI: -46,
        compressedBytes: 2_300_000_000, compressedRatio: 0.1, swapBytes: 512_000_000, swapRatio: 0.12,
        diskReadSpeed: 10_200_000, diskWriteSpeed: 328_000, thermalState: 1,
        temperatures: .init("Tp00=42 Tg0d=39 BAT=31"), fans: .init("2 1234 2510")
    )

    @Test func changingOneInputOnlyInvalidatesItsOwnColumn() {
        for column in HUDColumn.allCases {
            var next = sample
            switch column {
            case .compute: next.powerUsage = nil
            case .memory: next.swapRatio = 0.99
            case .storage: next.thermalState = 3
            case .network: next.wifiRSSI = -78
            case .fans: next.fans = .init()
            case .temperature: next.temperatures = .init("Tp00=47 Tg0d=39 BAT=31")
            }
            #expect(HUDColumn.allCases.filter { $0.changed(from: sample, to: next) } == [column])
        }
        var jitter = sample
        jitter.temperatures = .init("Tp00=42.2 Tg0d=39 BAT=31")
        #expect(!HUDColumn.temperature.changed(from: sample, to: jitter))
    }

    @Test func wifiBarsShowStrengthAndPreserveRSSI() {
        var frame = sample
        for (signal, count) in [(-25, 10), (-30, 10), (-46, 8), (-60, 5), (-90, 0), (-99, 0)] {
            frame.wifiRSSI = signal
            let bars = HUDColumn.network.readings(frame, blocks: true)
            let digits = HUDColumn.network.readings(frame, blocks: false)
            #expect(bars[0].segments == count)
            #expect(bars[0].value == String(signal))
            #expect(bars[0].tint == digits[0].tint)
            #expect(digits[0].segments == nil)
            #expect(bars.dropFirst() == digits.dropFirst())
        }
        for missing in [nil, 0] as [Int?] {
            frame.wifiRSSI = missing
            #expect(HUDColumn.network.readings(frame, blocks: true)[0] == HUDReading("WiFi", nil))
        }
        frame.networkType = "Ethernet"
        frame.wifiRSSI = -50
        #expect(HUDColumn.network.readings(frame, blocks: true)[0].segments == nil)
    }

    @Test func colorScalePreservesBandsAndInterpolatesWhenEnabled() {
        for blocks in [false, true] {
            let bands = HUDColumn.compute.readings(sample, blocks: blocks, continuousColors: false)
            let gradient = HUDColumn.compute.readings(sample, blocks: blocks, continuousColors: true)
            #expect(bands[0].tint == .heat(25))
            #expect(gradient[0].tint == .heat(32))
            #expect(bands[0].segments == gradient[0].segments)
            #expect(bands[2] == gradient[2])
        }
        for palette in HUDPalette.allCases {
            let a = ColorScale.hudColor(index: 25, palette: palette)
            let b = ColorScale.hudColor(index: 50, palette: palette)
            let mid = ColorScale.hudColor(index: 32, palette: palette)
            #expect(mid != a && mid != b)
            let expected = NSColor.lerp(a, b, 7.0 / 25)
            #expect(abs(mid.redComponent - expected.redComponent) < 0.00001)
            #expect(abs(mid.greenComponent - expected.greenComponent) < 0.00001)
            #expect(abs(mid.blueComponent - expected.blueComponent) < 0.00001)
            #expect(ColorScale.hudColor(index: -1, palette: palette) == palette.stops.first)
            #expect(ColorScale.hudColor(index: 101, palette: palette) == palette.stops.last)
        }
    }

    @MainActor @Test func systemWeightsResolveToDistinctFaces() {
        let faces = HUDSystemFont.allCases.map { HUDSystemFont.resolve($0.rawValue, size: 11) }
        #expect(Set(faces.map(\.fontName)).count == 4)
        #expect(faces.allSatisfy { $0.isFixedPitch })
    }

    @Test func compactAndStable() {
        #expect(style.size == CGSize(width: 232, height: 43))
        for column in HUDColumn.allCases {
            #expect(column.readings(.init(), blocks: false).count == 3)
            #expect(column.readings(sample, blocks: true).count == 3)
        }
        var next = sample
        next.cpuUsage = 0.321
        next.temperatures = .init("Tp00=42.1 Tg0d=39.1 BAT=31.1")
        #expect(HUDColumn.compute.readings(sample, blocks: false) == HUDColumn.compute.readings(next, blocks: false))
        #expect(HUDColumn.temperature.readings(sample, blocks: false) == HUDColumn.temperature.readings(next, blocks: false))
    }

    @MainActor @Test func opacityChangesOnlyThePanelColors() throws {
        var next = style
        let view = HUDView(style: next)
        view.update(sample)
        let panel = try #require(view.layer)
        let labelImage = panel.contents as AnyObject
        let cell = try #require(panel.sublayers?.first)
        let valueImage = cell.contents as AnyObject
        next.opacity = 0.5
        view.configure(next)
        #expect(panel.backgroundColor?.alpha == 0.5)
        #expect(panel.sublayers?.first === cell)
        #expect(panel.contents as AnyObject === labelImage)
        #expect(cell.contents as AnyObject === valueImage)
    }

    @MainActor @Test func unchangedCellsRetainTheirContents() throws {
        let view = HUDView(style: style)
        view.update(sample)
        let panel = try #require(view.layer)
        let layers = (panel.sublayers ?? []).filter { $0.contents != nil }
        try #require(layers.count == 12)
        let originals = layers.map { $0.contents as AnyObject }
        var next = sample
        next.cpuUsage = 0.54
        view.update(next)
        #expect(layers.indices.filter { layers[$0].contents as AnyObject !== originals[$0] } == [0])
        #expect(panel.cornerRadius == 0)
        #expect(panel.sublayers?.count == 12)
        #expect(layers.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
        view.update(sample)
        #expect(layers[0].contents as AnyObject === originals[0])
        #expect((view.accessibilityValue() as? String)?.contains("CPU 32%") == true)
        #expect(layers.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
    }

    @MainActor @Test func readingCacheIsBoundedAndClearedOnPaletteChanges() throws {
        var config = style
        config.columns = [.compute]
        let view = HUDView(style: config)
        view.update(sample)
        let panel = try #require(view.layer)
        let firstValue = try #require(panel.sublayers?.first)
        let original = firstValue.contents as AnyObject
        let labels = panel.contents as AnyObject
        var next = sample
        for watts in 10...150 {
            next.powerUsage = Double(watts)
            view.update(next)
        }
        next.cpuUsage = 0.95
        view.update(next)
        view.update(sample)
        let stillStatic = panel.contents as AnyObject === labels
        #expect(stillStatic)
        let refreshed = firstValue.contents as AnyObject
        let evicted = refreshed !== original
        #expect(evicted)
        config.palette = .vaporwave
        view.configure(config)
        let themedLayer = try #require(panel.sublayers?.first)
        let themed = themedLayer.contents as AnyObject
        let redrawn = themed !== refreshed && panel.contents as AnyObject !== labels
        #expect(redrawn)
        #expect((view.accessibilityValue() as? String)?.contains("CPU 32%") == true)
    }

    @MainActor @Test func coalescesTemperatureUnlessMonitorNeedsItsOwnCadence() {
        #expect(SamplingCoordinator.temperatureInterval(2, sharedTick: true, monitoring: false) == 4)
        #expect(SamplingCoordinator.temperatureInterval(1, sharedTick: true, monitoring: false) == 3)
        #expect(SamplingCoordinator.temperatureInterval(2, sharedTick: false, monitoring: false) == 3)
        #expect(SamplingCoordinator.temperatureInterval(10, sharedTick: false, monitoring: true) == 3)
    }

    @Test func longReadingsKeepTheirUnits() {
        #expect(MetricFormat.speed(123_000_000) == " 123M")
        #expect(MetricFormat.speed(1_250_000_000).hasSuffix("G"))
        #expect(MetricFormat.speed(1_250_000_000).count == 5)
    }

    @MainActor @Test func renderVariants() throws {
        let dir = ProcessInfo.processInfo.environment["SEMONO_HUD_CAPTURE"]
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Semono/Resources/DepartureMono-Regular.otf")
        CTFontManagerRegisterFontsForURL(source as CFURL, .process, nil)
        for i in 0...11 {
            var config = style
            config.palette = HUDPalette.allCases[i % HUDPalette.allCases.count]
            if i >= 2 { config.columns = HUDColumn.allCases }
            config.blocks = i == 2 || i == 3
            config.continuousColors = i >= 6
            if i >= 8 { config.fontName = HUDSystemFont.allCases[i - 8].rawValue }
            var frame = sample
            if i == 4 {
                frame.cpuUsage = 1
                frame.networkType = "iPhone"
                frame.downloadSpeed = 1_350_000_000
                frame.temperatures = .init("Tp00=103 Tg0d=99 BAT=40")
            }
            if i == 5 { frame = .init() }
            let view = HUDView(style: config)
            view.update(frame)
            let size = config.size
            let context = try #require(CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2),
                                                 bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            let layer = try #require(view.layer)
            layer.render(in: context)
            let image = try #require(context.makeImage())
            #expect(image.width == Int(size.width * 2))
            #expect(layer.contents != nil)
            guard let dir else { continue }
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("hud-\(i).png"))
        }
    }
}

@MainActor
struct GuideExampleTests {
    @Test func exampleValuesMatchTheGuideInBothDisplayStyles() {
        for blocks in [false, true] {
            let sample = GuideHUD.sample
            let rows = HUDColumn.allCases.flatMap { $0.readings(sample, blocks: blocks) }
            #expect(rows.count == 18)
            #expect(!rows.contains { $0.value == "—" })
            #expect(rows.first { $0.label == "CMP" }?.value == "2.3G")
            #expect(rows.first { $0.label == "↓" }?.value.trimmingCharacters(in: .whitespaces) == "1.2M")
            #expect(rows.first { $0.label == "F2" }?.value == "0")
            #expect((rows.first?.segments != nil) == blocks)
        }
    }
}
