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
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("internaldrive.fill", text("Disk available"), diskColor)
            Spacer(minLength: 2)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(entry.disk.map { size($0.available) } ?? "—")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                if let disk = entry.disk {
                    Text("/ " + size(disk.total))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            GeometryReader { proxy in
                Capsule().fill(.primary.opacity(0.13))
                if let disk = entry.disk {
                    Capsule().fill(diskColor)
                        .frame(width: proxy.size.width * Double(disk.available) / Double(disk.total))
                        .widgetAccentable()
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
            Spacer(minLength: 8)
            Divider()
            Spacer(minLength: 8)
            heading("memorychip.fill", text("24h avg. memory"), memoryColor)
            Spacer(minLength: 3)
            HStack(alignment: .center, spacing: 9) {
                value(percent).fixedSize()
                GeometryReader { proxy in
                    let gap: CGFloat = 1
                    let width = max(1, (proxy.size.width - 23 * gap) / 24)
                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(entry.memory.hours.indices, id: \.self) { i in
                            let hour = entry.memory.hours[i]
                            Capsule().fill(hour == nil ? Color.primary.opacity(0.16) : memoryColor)
                                .frame(width: width, height: max(2, proxy.size.height * (hour ?? 0)))
                        }
                    }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .frame(height: 28)
                .widgetAccentable()
                .accessibilityHidden(true)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.66)
        .monospacedDigit()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func heading(_ symbol: String, _ label: String, _ tint: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(tint).widgetAccentable().accessibilityHidden(true)
            Text(label).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .semibold, design: .rounded))
    }

    private func value(_ string: String) -> some View {
        Text(string).font(.system(size: 25, weight: .semibold, design: .rounded)).layoutPriority(1)
    }
}
