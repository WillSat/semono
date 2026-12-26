import SwiftUI

enum MonitorPage: String, CaseIterable, Identifiable {
    case live = "Live Monitor"
    case history = "Historical Statistics"

    var id: Self { self }
    var icon: String { self == .live ? "waveform.path.ecg" : "chart.bar.xaxis" }
    var tint: Color { self == .live ? .blue : .indigo }
}

struct MonitorHeading<Controls: View>: View {
    let page: MonitorPage
    @ViewBuilder let controls: () -> Controls
    @ObservedObject private var locale = LocaleManager.shared

    private var title: some View {
        HStack(spacing: 12) {
            Image(systemName: page.icon)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(page.tint)
                .frame(width: 44, height: 44)
                .background(page.tint.opacity(0.13), in: .rect(cornerRadius: 12))
            Text(locale.localized(page.rawValue)).font(.system(size: 25, weight: .semibold))
                .fixedSize().accessibilityAddTraits(.isHeader)
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { title; Spacer(minLength: 0); controls().fixedSize() }
            VStack(alignment: .leading, spacing: 12) { title; controls() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MonitorView: View {
    let coordinator: SamplingCoordinator
    @ObservedObject var history: MonitorHistory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var selection: MonitorPage? = .live
    @State private var suspended = false
    @State private var visible = false
    @State private var minutes = 1
    @State private var group = MonitorGroup.processors
    @State private var historySelection = HistoryMetricSelection()
    @State private var historyRange = HistoryRange.month

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(MonitorPage.allCases) { page in
                    HStack(spacing: 9) {
                        Image(systemName: page.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(page.tint)
                            .frame(width: 20, height: 20)
                            .background(page.tint.opacity(0.13), in: .rect(cornerRadius: 5))
                        Text(locale.localized(page.rawValue)).lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 3)
                    .tag(page)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 204, max: 260)
        } detail: {
            Group {
                if selection == .history {
                    HistoryPanel(history: history, active: visible && !suspended,
                                 selection: $historySelection, range: $historyRange) {
                        group = MonitorGroup.allCases.first { $0.metrics.contains(historySelection.metric) } ?? .processors
                        minutes = min(minutes, 15)
                        selection = .live
                    }
                } else {
                    LiveMonitorPanel(history: history, minutes: $minutes, group: $group)
                }
            }
            .padding(.horizontal, 22).padding(.top, 18)
            .frame(maxWidth: 1180, maxHeight: .infinity, alignment: .topLeading)
            .frame(maxWidth: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(locale.localized("Data Monitor & Statistics"))
        .frame(minWidth: 930, minHeight: 640)
        .background(WindowRegistration(window: .monitor))
        .background(MonitorVisibility { visible = $0 })
        .onReceive(coordinator.$suspended) { suspended = $0 }
        .onChange(of: visible && selection != .history) { _, value in coordinator.setMonitorVisible(value) }
        .onChange(of: selection) { old, page in if page == nil { selection = old ?? .live } }
        .onChange(of: history.enabled) { if !history.enabled && minutes > 15 { minutes = 15 } }
        .onDisappear { visible = false; coordinator.setMonitorVisible(false) }
    }
}

enum MonitorGroup: String, CaseIterable, Identifiable {
    case processors = "Processor Usage", memory = "Memory Usage", temperature = "Temperature Trend"
    case power = "Power Draw", network = "Network", disk = "Disk Activity"
    case virtualMemory = "Compressed Memory & Swap", fans = "Fan Speed"

    var id: Self { self }
    var metrics: [MonitorMetric] {
        switch self {
        case .processors: [.cpu, .gpu]
        case .memory: [.memory]
        case .temperature: [.cpuTemp, .gpuTemp, .battery]
        case .power: [.power]
        case .network: [.download, .upload]
        case .disk: [.read, .write]
        case .virtualMemory: [.compressed, .swap]
        case .fans: [.fan1, .fan2]
        }
    }

    var symbol: String {
        switch self {
        case .processors: "cpu"
        case .memory: "memorychip"
        case .temperature: "thermometer.medium"
        case .power: "bolt.fill"
        case .network: "arrow.up.arrow.down"
        case .disk: "internaldrive"
        case .virtualMemory: "square.stack.3d.up"
        case .fans: "fan"
        }
    }
}

struct LiveMonitorPanel: View {
    @ObservedObject var history: MonitorHistory
    @Binding var minutes: Int
    @Binding var group: MonitorGroup
    @ObservedObject private var locale = LocaleManager.shared
    @State private var expanded = false
    @State private var cursor = ChartCursor()

    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        let duration = Double(minutes * 60)
        let liveOnly = !group.metrics.contains(where: \.savesHistory)
        let end = history.end
        let rows = MonitorMetric.allCases.map { metric in
            MonitorRow(metric: metric, current: history[metric].current,
                       samples: history[metric].samples(endingAt: end, duration: duration))
        }
        VStack(spacing: 16) {
            MonitorHeading(page: .live) {
                Picker(t("Time Range"), selection: $minutes) {
                    ForEach(history.enabled && !liveOnly ? [1, 5, 15, 60, 360, 720, 1440] : [1, 5, 15], id: \.self) { value in
                        Text(value < 60 ? "\(value) \(t("min"))" : "\(value / 60) \(t("hr"))").tag(value)
                    }
                }.pickerStyle(.segmented).labelsHidden()
            }
            ScrollView {
                VStack(spacing: 14) {
                    focus(group.metrics.map { rows[$0.rawValue] }, end: end, duration: duration)
                    Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                        ForEach(0..<2, id: \.self) { section in
                            GridRow {
                                ForEach(MonitorGroup.allCases.dropFirst(section * 4).prefix(4)) { item in
                                    let series = item.metrics.map { rows[$0.rawValue] }
                                    Button {
                                        if !item.metrics.contains(where: \.savesHistory) { minutes = min(minutes, 15) }
                                        group = item
                                    } label: {
                                        MetricTile(title: t(item.rawValue), symbol: item.symbol, rows: series,
                                                   selected: item == group, cursor: cursor, end: end, duration: duration)
                                    }
                                    .buttonStyle(.plain)
                                    .help(([t(item.rawValue)] + item.metrics.map { t($0.name) }).joined(separator: " · "))
                                    .accessibilityAddTraits(item == group ? .isSelected : [])
                                }
                            }
                        }
                    }
                    sensorDetails
                    Label(liveOnly ? "\(t("Live Monitor")) · 15 \(t("min"))" :
                            t(history.enabled ? "Longer charts use 10-minute summaries. Gaps indicate missing readings." : "Live Monitor keeps 15 minutes in memory. Enable Historical Statistics to save longer trends."), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.bottom, 20)
            }
        }
        .onChange(of: minutes) { cursor.reset() }
    }

    private func focus(_ rows: [MonitorRow], end: Double, duration: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(t(group.rawValue), systemImage: group.symbol)
                    .font(.headline).foregroundStyle(.primary).layoutPriority(1)
                Spacer(minLength: 4)
                TimelineStatus(cursor: cursor, end: end, duration: duration)
            }
            TrendPlot(rows: rows, start: end - duration, end: end)
                .overlay { PlotCursor(cursor: cursor, rows: rows, end: end, duration: duration) }
                .frame(height: 158)
                .overlay {
                    if rows.allSatisfy({ $0.samples.isEmpty }) {
                        Text(t("No sensor data")).foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
            Divider()
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 5) {
                GridRow {
                    Text(group == .fans ? "RPM" : "").font(.caption).foregroundStyle(.secondary)
                    CursorHeading(cursor: cursor)
                    ForEach(["Minimum", "Average", "Maximum"], id: \.self) { key in
                        Text(t(key)).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                ForEach(rows) { row in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(row.metric.tint).frame(width: 8, height: 8)
                            Text(t(row.metric.name))
                        }.gridColumnAlignment(.leading)
                        CursorValue(cursor: cursor, row: row, end: end, duration: duration)
                        Text(row.display(row.minimum))
                        Text(row.display(row.average))
                        Text(row.display(row.maximum))
                    }
                    .font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
                    .accessibilityElement(children: .combine)
                }
            }.frame(height: 80, alignment: .top)
        }.monitorPanel()
    }

    private var sensorDetails: some View {
        let current = history.sensors
        return DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(TemperatureSource.allCases) { source in
                    let sensors = current.sensors[source] ?? []
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        Text(label(source)).font(.headline)
                            .frame(width: 80, alignment: .leading)
                        if sensors.isEmpty {
                            Text("—").foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 10)], spacing: 8) {
                                ForEach(sensors) { sensor in
                                    HStack {
                                        Text(sensor.id).foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(formatted(sensor.celsius))°").fontWeight(.medium)
                                    }
                                    .font(.system(.callout, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(MonitorMetric.temperature(source).tint.opacity(0.09), in: .rect(cornerRadius: 7))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 12)
        } label: {
            HStack {
                Text(t("Sensor Details")).font(.headline)
                Spacer()
                Text(t("CPU and GPU show sensor averages. A dash means no reading is available."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .monitorPanel()
    }

    private func label(_ source: TemperatureSource) -> String {
        source == .battery ? t("Battery") : source.rawValue
    }

    private func formatted(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "—"
    }

}

private struct MetricTile: View {
    let title: String
    let symbol: String
    let rows: [MonitorRow]
    let selected: Bool
    let cursor: ChartCursor
    let end: Double
    let duration: Double
    @State private var hovering = false

    var body: some View {
        let tint = rows.first?.metric.tint ?? .accentColor
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).lineLimit(1).minimumScaleFactor(0.82)
                Spacer(minLength: 0)
            }.font(.callout.weight(.semibold))
            Sparkline(rows: rows, end: end, duration: duration)
                .frame(height: 29)
            HStack(spacing: 6) {
                ForEach(rows) { row in
                    HStack(spacing: 3) {
                        if rows.count > 1 { Circle().fill(row.metric.tint).frame(width: 6, height: 6) }
                        CursorValue(cursor: cursor, row: row, end: end, duration: duration, compact: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: rows.count > 1 ? 12 : 15, weight: .medium, design: .rounded).monospacedDigit())
            .lineLimit(1).minimumScaleFactor(0.7).frame(height: 18)
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(selected ? 0.06 : 0), in: .rect(cornerRadius: 13))
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(selected ? tint : Color(nsColor: .separatorColor).opacity(hovering ? 1 : 0.45),
                              lineWidth: selected ? 1.6 : 0.75)
        }
        .contentShape(.rect(cornerRadius: 13))
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

/// Share the focused plot's domain. Break the path at missing samples and
/// retain isolated readings even when there is no line to draw yet.
private struct Sparkline: View {
    let rows: [MonitorRow]
    let end: TimeInterval
    let duration: TimeInterval
    var body: some View {
        let scale = TrendPlot.bounds(rows)
        Canvas { context, size in
            let baseline = CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)
            context.fill(Path(baseline), with: .color(.secondary.opacity(0.13)))
            for row in rows {
                var line = Path()
                var dots = Path()
                var previous: Int?
                for sample in row.samples {
                    let x = 2 + (size.width - 4) * (1 - (end - sample.end) / duration)
                    let y = 2 + (size.height - 4) * (scale.upperBound - sample.mean) / (scale.upperBound - scale.lowerBound)
                    let point = CGPoint(x: x, y: y)
                    if previous == sample.segment { line.addLine(to: point) }
                    else {
                        line.move(to: point)
                        dots.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    }
                    previous = sample.segment
                }
                if let last = line.currentPoint {
                    dots.addEllipse(in: CGRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4))
                }
                context.stroke(line, with: .color(row.metric.tint), style: .init(lineWidth: 1.4, lineJoin: .round))
                context.fill(dots, with: .color(row.metric.tint))
            }
        }.accessibilityHidden(true)
    }
}

extension View {
    func monitorPanel() -> some View {
        padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.42), lineWidth: 0.75)
            }
    }
}

extension MonitorMetric {
    static func temperature(_ source: TemperatureSource) -> Self {
        switch source {
        case .cpu: .cpuTemp
        case .gpu: .gpuTemp
        case .battery: .battery
        }
    }

    var name: String {
        switch self {
        case .cpu, .cpuTemp: "CPU"
        case .gpu, .gpuTemp: "GPU"
        case .battery: "Battery"
        case .memory: "MEM"
        case .power: "PWR"
        case .fan1: "F1"
        case .fan2: "F2"
        case .upload: "↑ UP"
        case .download: "↓ DN"
        case .read: "DR"
        case .write: "DW"
        case .compressed: "CMP"
        case .swap: "SWAP"
        }
    }

    var tint: Color {
        switch self {
        case .cpu: .blue
        case .cpuTemp: .orange
        case .gpu: .purple
        case .gpuTemp: .red
        case .battery: .teal
        case .memory: .indigo
        case .power: .green
        case .download: .teal
        case .read: .cyan
        case .fan1: .mint
        case .compressed: .purple
        case .upload, .write, .fan2, .swap: .pink
        }
    }

    var isRate: Bool { [.upload, .download, .read, .write].contains(self) }
    var isBytes: Bool { isRate || self == .compressed || self == .swap }

    func format(_ value: Double) -> String { format(value, compact: false) }

    func format(_ value: Double, compact: Bool) -> String {
        if compact, self == .cpuTemp || self == .gpuTemp || self == .battery {
            return value.formatted(.number.precision(.fractionLength(0))) + "°"
        }
        if isBytes {
            let index = [1e12, 1e9, 1e6, 1e3].filter { value >= $0 }.count
            let scaled = value / pow(1000, Double(index))
            let unit = ["B", "KB", "MB", "GB", "TB"][index]
            let decimals = compact && scaled >= 100 ? 0 : 1
            let number = scaled.formatted(.number.precision(.fractionLength(0...decimals)))
            return number + (compact ? "" : " ") + unit + (isRate ? "/s" : "")
        }
        if self == .fan1 || self == .fan2 { return value.formatted(.number.precision(.fractionLength(0))) }
        return value.formatted(.number.precision(.fractionLength(1))) + unit
    }

    var unit: String {
        switch self {
        case .power: " W"
        case .cpuTemp, .gpuTemp, .battery: "°C"
        case .fan1, .fan2: ""
        default: "%"
        }
    }
}

private struct MonitorRow: Identifiable {
    let metric: MonitorMetric
    let current: Double?
    let samples: [MonitorBucket]
    var id: MonitorMetric { metric }
    let minimum: Double?
    let maximum: Double?
    let average: Double?

    init(metric: MonitorMetric, current: Double?, samples: [MonitorBucket]) {
        self.metric = metric
        self.current = current
        self.samples = samples
        let total = samples.reduce(into: MonitorBucket()) { $0.merge($1) }
        minimum = total.count > 0 ? total.minimum : nil
        maximum = total.count > 0 ? total.maximum : nil
        average = total.count > 0 ? total.mean : nil
    }

    func display(_ value: Double?, compact: Bool = false) -> String {
        guard let value else { return "—" }
        return metric.format(value, compact: compact)
    }
}

/// Batch line segments into paths, without a SwiftUI view per sample. A faint
/// min/max stroke preserves brief spikes in the 10-minute overview.
private struct TrendPlot: View {
    let rows: [MonitorRow]
    let start: TimeInterval
    let end: TimeInterval

    static func rect(_ size: CGSize) -> CGRect {
        CGRect(x: 68, y: 8, width: max(1, size.width - 76), height: max(1, size.height - 31))
    }

    static func bounds(_ rows: [MonitorRow]) -> ClosedRange<Double> {
        let peak = rows.compactMap(\.maximum).max() ?? 0
        switch rows.first?.metric {
        case .cpuTemp:
            let low = floor(((rows.compactMap(\.minimum).min() ?? 25) - 2) / 5) * 5
            return low...(low + max(20, ceil((peak + 2 - low) / 20) * 20))
        case .fan1, .fan2: return 0...max(1000, ceil(peak / 1000) * 1000)
        case .upload, .download, .read, .write, .compressed, .swap:
            let step = pow(10, floor(log10(max(1, peak))) - 1)
            return 0...max(4, ceil(peak * 1.05 / (4 * step)) * 4 * step)
        case .power: return 0...max(4, ceil(peak * 1.1 / 4) * 4)
        default: return 0...100
        }
    }

    var body: some View {
        let scale = Self.bounds(rows)
        let unit = rows.first?.metric.unit ?? ""
        let span = end - start
        Canvas { context, size in
            let plot = Self.rect(size)
            func x(_ time: Double) -> CGFloat { plot.minX + (time - start) / span * plot.width }
            func y(_ value: Double) -> CGFloat {
                plot.maxY - (value - scale.lowerBound) / (scale.upperBound - scale.lowerBound) * plot.height
            }
            for i in 0...4 {
                let n = scale.lowerBound + Double(i) * (scale.upperBound - scale.lowerBound) / 4
                var path = Path()
                path.move(to: .init(x: plot.minX, y: y(n)))
                path.addLine(to: .init(x: plot.maxX, y: y(n)))
                context.stroke(path, with: .color(.secondary.opacity(0.35)), lineWidth: 0.5)
                let label = rows.first?.metric
                let text = Text(label?.isBytes == true ? label?.format(n) ?? "" :
                    n.formatted(.number.precision(.fractionLength(0...1))) + unit)
                context.draw(text.font(.caption2).foregroundColor(.secondary),
                             at: .init(x: plot.minX - 6, y: y(n)), anchor: .trailing)
            }
            for i in 0..<4 where end > 0 {
                let time = start + (Double(i) + 0.5) / 4 * span
                var path = Path()
                path.move(to: .init(x: x(time), y: plot.minY))
                path.addLine(to: .init(x: x(time), y: plot.maxY))
                context.stroke(path, with: .color(.secondary.opacity(0.35)), style: .init(lineWidth: 0.5, dash: [3, 4]))
                let format = span <= 900 ? Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute().second()
                                         : Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute()
                let text = Text(Date(timeIntervalSince1970: time), format: format)
                context.draw(text.font(.caption2).foregroundColor(.secondary),
                             at: .init(x: x(time), y: plot.maxY + 12))
            }
            for row in rows {
                var line = Path()
                var peaks = Path()
                var dots = Path()
                var previous: Int?
                for bucket in row.samples {
                    let point = CGPoint(x: x(bucket.end), y: y(bucket.mean))
                    if previous != bucket.segment {
                        line.move(to: point)
                        dots.addEllipse(in: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
                    } else {
                        line.addLine(to: point)
                    }
                    if bucket.minimum < bucket.maximum {
                        peaks.move(to: .init(x: point.x, y: y(bucket.minimum)))
                        peaks.addLine(to: .init(x: point.x, y: y(bucket.maximum)))
                    }
                    previous = bucket.segment
                }
                if let point = line.currentPoint {
                    dots.addEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                }
                context.stroke(peaks, with: .color(row.metric.tint.opacity(0.35)), lineWidth: 1)
                context.stroke(line, with: .color(row.metric.tint), style: .init(lineWidth: 1.8, lineJoin: .round))
                context.fill(dots, with: .color(row.metric.tint))
            }
        }
    }
}

private struct MonitorVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Observer, context: Context) { view.changed = changed }

    final class Observer: NSView {
        var changed: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            refresh()
        }

        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                changed?(window?.occlusionState.contains(.visible) == true)
            }
        }
    }
}

// Only the overlay and the selected column observe pointer movement. The
// underlying plots keep their cached paths until history itself changes.
@Observable private final class ChartCursor {
    var fraction: Double?
    var pinned: TimeInterval?

    func time(end: Double, duration: Double) -> Double? {
        pinned ?? fraction.map { end - duration * (1 - $0) }
    }

    func reset() {
        pinned = nil
        fraction = nil
    }
}

private struct TimelineStatus: View {
    let cursor: ChartCursor
    let end: Double
    let duration: Double
    @ObservedObject private var locale = LocaleManager.shared

    var body: some View {
        let time = cursor.time(end: end, duration: duration)
        HStack {
            if cursor.pinned == nil && cursor.fraction == nil {
                Text(locale.localized("Hover to compare readings. Click to pin."))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if cursor.pinned != nil {
                Button(locale.localized("Live")) { cursor.reset() }.controlSize(.small)
            }
            if end > 0 {
                Label {
                    Text(Date(timeIntervalSince1970: time ?? end),
                         format: .dateTime.month().day().hour().minute().second()).monospacedDigit()
                } icon: {
                    Image(systemName: cursor.pinned != nil ? "pin.fill" : time == nil ? "waveform.path.ecg" : "scope")
                }.foregroundStyle(time == nil ? Color.secondary : Color.accentColor)
            }
        }
        .font(.callout).frame(height: 22).fixedSize(horizontal: false, vertical: true)
        .onChange(of: end) {
            if let pin = cursor.pinned, pin < end - duration || pin > end { cursor.reset() }
        }
    }
}

private struct CursorHeading: View {
    let cursor: ChartCursor
    @ObservedObject private var locale = LocaleManager.shared
    var body: some View {
        let inspecting = cursor.pinned != nil || cursor.fraction != nil
        Text(locale.localized(inspecting ? "Selected" : "Current")).font(.caption)
            .foregroundStyle(inspecting ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct CursorValue: View {
    let cursor: ChartCursor
    let row: MonitorRow
    let end: Double
    let duration: Double
    var compact = false

    var body: some View {
        let time = cursor.time(end: end, duration: duration)
        let value = time.flatMap { MonitorSeries.value(at: $0, in: row.samples, duration: duration) }
        Text(row.display(time == nil ? row.current : value, compact: compact)).fontWeight(.semibold)
            .foregroundStyle(time == nil ? Color.primary : Color.accentColor)
    }
}

private struct PlotCursor: View {
    let cursor: ChartCursor
    let rows: [MonitorRow]
    let end: Double
    let duration: Double

    var body: some View {
        GeometryReader { geometry in
            let plot = TrendPlot.rect(geometry.size)
            let time = cursor.time(end: end, duration: duration)
            ZStack {
                Color.clear
                if let time {
                    let x = plot.maxX - (end - time) / duration * plot.width
                    Rectangle().fill(Color.accentColor.opacity(0.75))
                        .frame(width: 1, height: plot.height).position(x: x, y: plot.midY)
                    let bounds = TrendPlot.bounds(rows)
                    ForEach(rows) { row in
                        if let v = MonitorSeries.value(at: time, in: row.samples, duration: duration) {
                            let y = (v - bounds.lowerBound) / (bounds.upperBound - bounds.lowerBound)
                            Circle().fill(row.metric.tint).stroke(.background, lineWidth: 1.5)
                                .frame(width: 8, height: 8).position(x: x, y: plot.maxY - plot.height * y)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                guard end > 0, cursor.pinned == nil else { return }
                if case let .active(point) = phase {
                    cursor.fraction = min(1, max(0, (point.x - plot.minX) / plot.width))
                } else { cursor.fraction = nil }
            }
            .onTapGesture { point in
                guard end > 0 else { return }
                let f = min(1, max(0, (point.x - plot.minX) / plot.width))
                cursor.fraction = f
                cursor.pinned = cursor.pinned == nil ? end - duration * (1 - f) : nil
            }
        }
    }
}
