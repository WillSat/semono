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
    let kind: WidgetKind
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    private var standalone: Bool { kind != .combined }

    private var diskColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .mint : Color(red: 0, green: 0.48, blue: 0.43)
    }

    private var memoryColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .cyan : Color(red: 0.12, green: 0.35, blue: 0.75)
    }

    private var batteryColor: Color {
        guard mode == .fullColor else { return .primary }
        return scheme == .dark ? .green : Color(red: 0.08, green: 0.59, blue: 0.28)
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
        .font(.system(size: standalone ? 12 : 11, weight: .medium, design: .rounded))
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        Group {
            switch kind {
            case .disk:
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
            case .battery:
                VStack(alignment: .leading, spacing: 0) {
                    heading("chart.bar.fill", text("Battery · 24h drain"), batteryColor)
                    Spacer(minLength: 4)
                    if let day = entry.battery {
                        if let drain = day.hourlyDrain {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(drain.formatted(.percent.precision(.fractionLength(1))))
                                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                                Text(text("/ hour"))
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                            Spacer(minLength: 4)
                        }
                        chart(day.hours, color: batteryColor, battery: day)
                    }
                }
            case .memory:
                VStack(alignment: .leading, spacing: 0) {
                    memoryHeading
                    Spacer(minLength: 4)
                    memoryValue
                    Spacer(minLength: 4)
                    chart(entry.memory.hours, color: memoryColor)
                }
            case .combined:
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
                        chart(entry.memory.hours, color: memoryColor)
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
        heading("internaldrive.fill", text("Disk · Available"), diskColor)
    }

    private var memoryHeading: some View {
        heading("memorychip.fill", text("Memory · 24h avg."), memoryColor)
    }

    private var diskValue: some View {
        // Scale both parts together so the unit stays visible on small desktops.
        let available = Text(entry.disk.map { size($0.available) } ?? "—")
            .font(.system(size: standalone || entry.diskChange == nil ? 24 : 22,
                          weight: .semibold, design: .rounded))
        let total = Text(entry.disk.map { " / " + size($0.total) } ?? "")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
        return Text("\(available)\(total)")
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
        .frame(height: standalone ? 8 : 6)
        .accessibilityHidden(true)
    }

    private var memoryValue: some View {
        Text(percent).font(.system(size: standalone ? 30 : 25, weight: .semibold, design: .rounded))
    }

    private func chart(_ hours: [Double?], color: Color, battery: BatteryDay? = nil) -> some View {
        let sessions = battery.map { Array($0.chargingHours.rangeView) } ?? []
        let markerHeight: CGFloat = sessions.isEmpty ? 0 : 14
        return GeometryReader { proxy in
            let gap: CGFloat = standalone ? 2 : 1
            let width = max(1, (proxy.size.width - 23 * gap) / 24)
            let height = proxy.size.height - markerHeight
            ZStack(alignment: .topLeading) {
                ForEach(sessions, id: \.self) { range in
                    let span = CGFloat(range.count) * (width + gap) - gap
                    let x = CGFloat(range.lowerBound) * (width + gap)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(batteryColor.opacity(0.13))
                        .frame(width: span + gap, height: height + 5)
                        .offset(x: x - gap / 2)
                    chargeMarker(width: span)
                        .position(x: min(proxy.size.width - 4, max(4, x + span / 2)), y: height + 7)
                }
                HStack(alignment: .bottom, spacing: gap) {
                    ForEach(hours.indices, id: \.self) { i in
                        if let hour = hours[i] {
                            Capsule().fill(color)
                                .frame(width: width, height: max(2, height * hour))
                        } else {
                            Circle().fill(.primary.opacity(battery == nil ? 0.2 : 0))
                                .frame(width: width, height: width)
                        }
                    }
                }
                .frame(height: height, alignment: .bottom)
            }
        }
        .frame(height: battery == nil ? (standalone ? 44 : 28) : 56)
        .widgetAccentable()
        .accessibilityHidden(true)
    }

    private func chargeMarker(width: CGFloat) -> some View {
        HStack(spacing: 1) {
            if width >= 12 { Capsule().frame(height: 2.5) }
            Image(systemName: "bolt.fill").font(.system(size: 10, weight: .bold)).fixedSize()
            if width >= 12 { Capsule().frame(height: 2.5) }
        }
        .foregroundStyle(batteryColor)
        .frame(width: max(8, width))
    }

    private func heading(_ symbol: String, _ label: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .frame(width: 16)
                .foregroundStyle(tint).widgetAccentable().accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
    }
}
