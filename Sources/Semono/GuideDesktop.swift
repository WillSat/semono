import SwiftUI

/// Render the real HUD with a fixed sample. Reading the guide never starts a
/// sampler or writes to the user's display preferences.
struct GuideHUD: NSViewRepresentable {
    let columns: [HUDColumn]
    var blocks = SettingsStore.Defaults.useBlockDisplay
    var palette: HUDPalette = .classic
    var opacity = SettingsStore.Defaults.backgroundOpacity
    var fontName = SettingsStore.Defaults.fontName
    var scale: CGFloat = 1.5
    var continuousColors = true

    private var style: HUDStyle {
        HUDStyle(columns: columns, palette: palette, opacity: opacity, fontName: fontName,
                 scale: scale, blocks: blocks, continuousColors: continuousColors)
    }

    func makeNSView(context: Context) -> HUDView {
        let view = HUDView(style: style)
        view.update(Self.sample)
        return view
    }

    func updateNSView(_ view: HUDView, context: Context) {
        view.configure(style)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HUDView, context: Context) -> CGSize? {
        style.size
    }

    static let sample = Sampler.Sample(
        gpuUsage: 0.16, cpuUsage: 0.32, memoryUsage: 0.62, powerUsage: 8.5,
        downloadSpeed: 1_200_000, uploadSpeed: 48_000, networkType: "WiFi", wifiRSSI: -46,
        compressedBytes: 2_300_000_000, compressedRatio: 0.14, swapBytes: 0, swapRatio: 0,
        diskReadSpeed: 83_000_000, diskWriteSpeed: 16_000_000, thermalState: 0,
        temperatures: TemperatureReadings("Tp01=42 Tg01=38 BAT=31"),
        fans: FanReadings("2 1450 0")
    )
}

/// A small desktop illustration with the two parts of the app in context.
struct GuideDesktop: View {
    private static let mark = NSImage(size: NSSize(width: 20, height: 20), flipped: false) { rect in
        SemonoMark.draw(in: rect, color: .white)
        return true
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            landscape
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: "apple.logo")
                    Spacer()
                    Image(nsImage: Self.mark)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.white.opacity(0.28), in: .rect(cornerRadius: 6))
                        .overlay(alignment: .top) {
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 22))
                                .foregroundStyle(.black)
                                .background(Image(systemName: "cursorarrow").font(.system(size: 25)).foregroundStyle(.white))
                                .offset(x: 10, y: 19)
                        }
                    Image(systemName: "battery.75percent")
                    Image(systemName: "wifi")
                    Image(systemName: "switch.2")
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(.black.opacity(0.18))
                Spacer()
            }
            GuideHUD(columns: [.compute, .temperature, .memory, .network])
                .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                .padding(18)
        }
        .frame(height: 198)
        .clipShape(.rect(cornerRadius: 15))
        .accessibilityHidden(true)
    }

    private var landscape: some View {
        Canvas { context, size in
            let width = size.width
            let height = size.height
            let sun = CGPoint(x: width * 0.75, y: 95)
            context.fill(Path(ellipseIn: CGRect(x: sun.x - 27, y: sun.y - 27, width: 54, height: 54)),
                         with: .color(Color(red: 1, green: 0.91, blue: 0.72)))
            // Quantize the ridgelines to the same pixel grid as the HUD lettering.
            for (layer, ink) in [0x7865BA, 0x514D9D, 0x333B79, 0x18264D].enumerated() {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: height))
                let phase = CGFloat(layer) * 1.9
                for x in stride(from: CGFloat(0), through: width + 3, by: 3) {
                    let wave = sin(x / 57 + phase) * 15 + cos(x / 27 + phase) * 6 + sin(x / 9) * 2
                    let y = (108 + CGFloat(layer) * 23 + wave).rounded(.down)
                    ridge.addLine(to: CGPoint(x: x, y: 3 * floor(y / 3)))
                    ridge.addLine(to: CGPoint(x: x + 3, y: 3 * floor(y / 3)))
                }
                ridge.addLine(to: CGPoint(x: width, y: height))
                ridge.closeSubpath()
                context.fill(ridge, with: .color(Color(nsColor: NSColor(hex: UInt32(ink)))))
            }
        }
        .background(LinearGradient(colors: [.indigo, Color(red: 0.63, green: 0.55, blue: 0.94),
                                            Color(red: 1, green: 0.65, blue: 0.52)],
                                   startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.63)))
    }
}
