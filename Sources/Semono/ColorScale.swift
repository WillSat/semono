import AppKit

enum HUDPalette: String, CaseIterable, Sendable {
    case classic, vaporwave, whiteRed, blueYellow

    var titleKey: String {
        switch self {
        case .classic: "Classic"
        case .vaporwave: "Vaporwave"
        case .whiteRed: "White → Red"
        case .blueYellow: "Blue → Yellow"
        }
    }

    var stops: [NSColor] {
        let hex: [UInt32] = switch self {
        case .classic: [0x6FCBFF, 0x64E4C0, 0xF4D576, 0xFF9A62, 0xFF6F81]
        case .vaporwave: [0xA779FF, 0xFF21AD]
        case .whiteRed: [0xFFFFFF, 0xFF0000]
        case .blueYellow: [0x479AFF, 0x7DE0EE, 0xFFE340]
        }
        return hex.map(NSColor.init(hex:))
    }
}

enum ColorScale {
    // Precompute one color per percentage point, shared by digits and bars.
    private static let tables = Dictionary(uniqueKeysWithValues: HUDPalette.allCases.map { palette in
        let stops = palette.stops
        let colors = (0...100).map { index -> NSColor in
            let position = index * (stops.count - 1)
            let lower = position / 100
            let remainder = position % 100
            guard remainder != 0 else { return stops[lower] }
            return NSColor.lerp(stops[lower], stops[lower + 1], CGFloat(remainder) / 100)
        }
        return (palette, colors)
    })

    static func hudColor(index: Int, palette: HUDPalette) -> NSColor {
        tables[palette]![min(100, max(index, 0))]
    }

    /// 0..1 strength for an RSSI value. RSSI is negative dBm where -30 is
    /// excellent and -90 is unusable; 0 means "unavailable" and maps to 0.
    static func normalizedRSSI(_ rssi: Int) -> Double {
        Double(max(30, min(90, abs(rssi))) - 30) / 60.0
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: 1.0)
    }

    static func lerp(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        let u = max(0, min(1, t))
        let r = a.redComponent   + (b.redComponent   - a.redComponent)   * u
        let g = a.greenComponent + (b.greenComponent - a.greenComponent) * u
        let bl = a.blueComponent + (b.blueComponent  - a.blueComponent)  * u
        return NSColor(red: r, green: g, blue: bl, alpha: 1.0)
    }
}
