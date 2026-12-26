import SwiftUI
import WidgetKit

struct WidgetBackground: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if scheme == .dark {
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.16, blue: 0.21), Color(red: 0.065, green: 0.075, blue: 0.115)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        } else {
            Color.white
        }
    }
}

struct StorageCard: View {
    let entry: StorageEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    private var wide: Bool { family == .systemMedium }

    private var diskColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .mint : Color(red: 0, green: 0.48, blue: 0.43)
    }

    private var memoryColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .cyan : Color(red: 0.12, green: 0.35, blue: 0.75)
    }

    private func text(_ key: String) -> String {
        let bundle = entry.language.flatMap { Bundle.main.path(forResource: $0, ofType: "lproj") }
            .flatMap(Bundle.init(path:)) ?? .main
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    private func size(_ bytes: Int64) -> String {
        let unit: (divisor: Double, name: String)
        switch bytes {
        case 1_000_000_000_000...: unit = (1e12, "TB")
        case 1_000_000_000...: unit = (1e9, "GB")
        default: unit = (1e6, "MB")
        }
        let number = Double(bytes) / unit.divisor
        let label = number.formatted(.number.precision(.fractionLength(0...(number < 10 ? 1 : 0))))
        return "\(label) \(unit.name)"
    }

    private var percent: String {
        entry.memory.average?.formatted(.percent.precision(.fractionLength(0))) ?? "—"
    }

    private func diskChange(_ bytes: Int64) -> some View {
        let amount = bytes != 0 && abs(bytes) < 1_000_000 ? "<1 MB" : size(abs(bytes))
        let direction = bytes > 0 ? "↑ " : (bytes < 0 ? "↓ " : "")
        return HStack(spacing: 4) {
            Text(text("vs. yesterday")).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(direction + amount).foregroundStyle(diskColor).layoutPriority(1)
        }
        .font(.system(size: wide ? 12 : 11, weight: .medium, design: .rounded))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        Group {
            if wide {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        diskHeading
                        Spacer(minLength: 4)
                        diskValue
                        Spacer(minLength: 4)
                        VStack(spacing: 10) {
                            diskBar
                            if let change = entry.diskChange { diskChange(change) }
                        }
                        .frame(height: 44)
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        memoryHeading
                        Spacer(minLength: 4)
                        memoryValue
                        Spacer(minLength: 4)
                        memoryChart
                    }
                }
            } else {
                let gap: CGFloat = entry.diskChange == nil ? 8 : 4
                VStack(alignment: .leading, spacing: 0) {
                    diskHeading
                    Spacer(minLength: 2)
                    diskValue
                    Spacer(minLength: 4)
                    diskBar
                    if let change = entry.diskChange {
                        Spacer(minLength: 3)
                        diskChange(change)
                    }
                    Spacer(minLength: gap)
                    Divider()
                    Spacer(minLength: gap)
                    memoryHeading
                    Spacer(minLength: 3)
                    HStack(spacing: 9) {
                        memoryValue.fixedSize()
                        memoryChart
                    }
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.66)
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var diskHeading: some View {
        heading("internaldrive.fill", text("Disk available"), diskColor)
    }

    private var memoryHeading: some View {
        heading("memorychip.fill", text("24h avg. memory"), memoryColor)
    }

    private var diskValue: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(entry.disk.map { size($0.available) } ?? "—")
                .font(.system(size: wide ? 30 : (entry.diskChange == nil ? 24 : 22),
                              weight: .semibold, design: .rounded))
            if let disk = entry.disk {
                Text("/ " + size(disk.total))
                    .font(.system(size: wide ? 12 : 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var diskBar: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.13))
            if let disk = entry.disk {
                Capsule().fill(diskColor)
                    .frame(width: proxy.size.width * Double(disk.available) / Double(disk.total))
                    .widgetAccentable()
            }
        }
        .frame(height: wide ? 8 : 6)
        .accessibilityHidden(true)
    }

    private var memoryValue: some View {
        Text(percent).font(.system(size: wide ? 30 : 25, weight: .semibold, design: .rounded))
    }

    private var memoryChart: some View {
        GeometryReader { proxy in
            let gap: CGFloat = wide ? 2 : 1
            let width = max(1, (proxy.size.width - 23 * gap) / 24)
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(entry.memory.hours.indices, id: \.self) { i in
                    if let hour = entry.memory.hours[i] {
                        Capsule().fill(memoryColor)
                            .frame(width: width, height: max(2, proxy.size.height * hour))
                    } else {
                        Circle().fill(.primary.opacity(0.2))
                            .frame(width: width, height: width)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: wide ? 44 : 28)
        .widgetAccentable()
        .accessibilityHidden(true)
    }

    private func heading(_ symbol: String, _ label: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(tint).widgetAccentable().accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
        }
        .font(.system(size: wide ? 13 : 12, weight: .semibold, design: .rounded))
    }
}
