import AppKit

enum HUDSystemFont: String, CaseIterable {
    case regular = "system-mono-regular"
    case medium = "system-mono-medium"
    case semibold = "system-mono-semibold"
    case bold = "system-mono-bold"

    var weight: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }

    var label: String { "SF Mono " + String(describing: self).capitalized }

    static let preferred = "PTMono-Bold"
    static let departure = "DepartureMono-Regular"

    private static let registration: Void = {
        guard NSFont(name: departure, size: 11) == nil,
              let url = SemonoResources.url("DepartureMono-Regular", "otf") else { return }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    static func choice(_ name: String, size: CGFloat = 11,
                       lookup: (String, CGFloat) -> NSFont? = { NSFont(name: $0, size: $1) })
        -> (font: NSFont, label: String) {
        if let system = Self(rawValue: name) {
            return (.monospacedSystemFont(ofSize: size, weight: system.weight), system.label)
        }
        if name == departure { _ = registration }
        let title = name == preferred ? "PT Mono Bold" : name == departure ? "Departure Mono" : name
        if let face = lookup(name, size) {
            return (face, name == preferred || name == departure ? title : face.displayName ?? name)
        }
        let fallback: Self = name == preferred ? .bold : .medium
        return (.monospacedSystemFont(ofSize: size, weight: fallback.weight), "\(title) → \(fallback.label)")
    }

    static func resolve(_ name: String, size: CGFloat) -> NSFont {
        choice(name, size: size).font
    }
}

/// Only visible precision belongs in the comparison key. Sensor noise below
/// that precision must not invalidate a layer, even if the raw sample changed.
struct HUDReading: Equatable {
    enum Tint: Hashable {
        case ink, muted, missing, heat(Int)
    }
    let label: String
    let value: String
    let tint: Tint
    let segments: Int?

    init(_ label: String, _ value: String?, tint: Tint = .ink, segments: Int? = nil) {
        self.label = label
        self.value = value ?? "—"
        self.tint = value == nil ? .missing : tint
        self.segments = segments
    }
}

enum HUDColumn: CaseIterable {
    case compute, temperature, fans, memory, storage, network

    var railWidth: CGFloat { self == .memory ? 22 : 18 }

    // Compare only inputs used by this column, before allocating formatted strings.
    func changed(from a: Sampler.Sample, to b: Sampler.Sample) -> Bool {
        switch self {
        case .compute:
            (a.cpuUsage, a.gpuUsage, a.powerUsage) != (b.cpuUsage, b.gpuUsage, b.powerUsage)
        case .temperature:
            TemperatureSource.allCases.contains { a.temperatures[$0]?.rounded() != b.temperatures[$0]?.rounded() }
        case .fans:
            a.fans != b.fans
        case .memory:
            (a.memoryUsage, a.compressedBytes, a.compressedRatio, a.swapBytes, a.swapRatio) !=
            (b.memoryUsage, b.compressedBytes, b.compressedRatio, b.swapBytes, b.swapRatio)
        case .storage:
            (a.diskReadSpeed, a.diskWriteSpeed, a.thermalState) != (b.diskReadSpeed, b.diskWriteSpeed, b.thermalState)
        case .network:
            (a.networkType, a.wifiRSSI, a.uploadSpeed, a.downloadSpeed) !=
            (b.networkType, b.wifiRSSI, b.uploadSpeed, b.downloadSpeed)
        }
    }

    func readings(_ sample: Sampler.Sample, blocks: Bool, continuousColors: Bool = true) -> [HUDReading] {
        func heat(_ fraction: Double) -> HUDReading.Tint {
            if continuousColors {
                return .heat(MetricFormat.percent(fraction))
            }
            return switch fraction {
            case ..<0.20: .heat(0)
            case ..<0.45: .heat(25)
            case ..<0.70: .heat(50)
            case ..<0.90: .heat(75)
            default: .heat(100)
            }
        }
        func percent(_ label: String, _ usage: Double?) -> HUDReading {
            guard let usage else { return HUDReading(label, nil) }
            let number = MetricFormat.percent(usage)
            let segments = blocks ? (number + 9) / 10 : nil
            return HUDReading(label, "\(number)%", tint: heat(Double(number) / 100), segments: segments)
        }
        func bytes(_ label: String, _ value: UInt64?, _ ratio: Double?) -> HUDReading {
            HUDReading(label, value.map(MetricFormat.memorySize), tint: heat(ratio ?? 0))
        }
        switch self {
        case .compute:
            return [
                percent("CPU", sample.cpuUsage),
                percent("GPU", sample.gpuUsage),
                HUDReading("PWR", sample.powerUsage.map(MetricFormat.power))
            ]
        case .temperature:
            return TemperatureSource.allCases.map { source in
                let degrees = sample.temperatures[source]?.rounded()
                let fraction = ((degrees ?? 20) - 20) / (source == .battery ? 35 : 80)
                return HUDReading(source.rawValue, degrees.map { "\(Int($0))°" }, tint: heat(fraction))
            }
        case .fans:
            return [
                HUDReading("FAN", sample.fans.count.map(String.init)),
                HUDReading("F1", sample.fans.firstRPM.map(String.init)),
                HUDReading("F2", sample.fans.secondRPM.map(String.init))
            ]
        case .memory:
            return [
                percent("MEM", sample.memoryUsage),
                bytes("CMP", sample.compressedBytes, sample.compressedRatio),
                bytes("SWAP", sample.swapBytes, sample.swapRatio)
            ]
        case .storage:
            let level = sample.thermalState
            return [
                HUDReading("DR", sample.diskReadSpeed.map(MetricFormat.speed)),
                HUDReading("DW", sample.diskWriteSpeed.map(MetricFormat.speed)),
                HUDReading("THM", level.map(String.init), tint: heat(Double(level ?? 0) / 3),
                           segments: level.map { [0, 3, 7, 10][min(3, max(0, $0))] })
            ]
        case .network:
            let link: HUDReading
            if sample.networkType == "WiFi" {
                // RSSI heat measures loss. A stronger signal fills more bars.
                if let signal = sample.wifiRSSI, signal < 0 {
                    let loss = ColorScale.normalizedRSSI(signal)
                    let strength = MetricFormat.percent(1 - loss)
                    link = HUDReading("WiFi", String(signal), tint: heat(loss),
                                      segments: blocks ? (strength + 9) / 10 : nil)
                } else {
                    link = HUDReading("WiFi", nil)
                }
            } else {
                link = HUDReading("", sample.networkType, tint: .muted)
            }
            return [
                link,
                HUDReading("↑", sample.uploadSpeed.map(MetricFormat.speed)),
                HUDReading("↓", sample.downloadSpeed.map(MetricFormat.speed))
            ]
        }
    }
}

struct HUDStyle: Equatable {
    var columns: [HUDColumn]
    var palette: HUDPalette
    var opacity: Double
    var fontName: String
    var scale: CGFloat
    var blocks: Bool
    var continuousColors = true

    @MainActor static func current() -> Self {
        let s = SettingsStore.shared
        var columns: [HUDColumn] = []
        if s.showComputeColumn { columns.append(.compute) }
        if s.showTemperatureColumn { columns.append(.temperature) }
        if s.showFanColumn { columns.append(.fans) }
        if s.showMemoryColumn { columns.append(.memory) }
        if s.showStorageColumn { columns.append(.storage) }
        if s.showNetworkColumn { columns.append(.network) }
        return Self(columns: columns, palette: s.hudPalette,
                    opacity: s.backgroundOpacity, fontName: s.fontName,
                    scale: max(0.5, min(2, 1 + s.fontScale / 10)), blocks: s.useBlockDisplay,
                    continuousColors: s.useContinuousColors)
    }

    // Independent of the actual strings, including missing readings and Wi-Fi changes.
    func width(_ column: HUDColumn) -> CGFloat {
        let points: CGFloat = switch column {
        case .compute, .fans: 56
        case .temperature: 54
        case .memory, .storage: 62
        case .network: 56
        }
        return (points * scale).rounded()
    }

    var rowHeight: CGFloat { (13 * scale).rounded() }
    var inset: CGFloat { (2 * scale).rounded() }
    var size: CGSize {
        CGSize(width: max(1, columns.reduce(0) { $0 + width($1) } + 2 * inset),
               height: rowHeight * 3 + inset * 2)
    }
}
