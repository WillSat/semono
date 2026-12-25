import SwiftUI

struct MonitorView: View {
    let coordinator: SamplingCoordinator
    @ObservedObject var history: MonitorHistory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var minutes = 1
    @State private var expanded = false
    @State private var suspended = false
    @State private var visible = false

    private func t(_ key: String) -> String { locale.localized(key) }

    @State private var tab = "Trends"
    @State private var cursor = ChartCursor()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("", selection: $tab) {
                    ForEach(["Trends", "Processes", "Battery"], id: \.self) { key in
                        Text(t(key)).tag(key)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if tab == "Trends" {
                    Picker(t("Time Range"), selection: $minutes) {
                        ForEach([1, 5, 15, 60, 360, 720, 1440], id: \.self) { value in
                            Text(value < 60 ? "\(value) \(t("min"))" : "\(value / 60) \(t("hr"))")
                                .tag(value)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 490)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            Divider()
            switch tab {
            case "Processes": ProcessPanel(active: visible && !suspended)
            case "Battery": BatteryPanel(active: visible && !suspended, history: history)
            default: trends
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 900, minHeight: 640)
        .navigationTitle(t("Data Monitor & Statistics"))
        .background(WindowRegistration(window: .monitor))
        .background(MonitorVisibility { visible = $0 })
        .onReceive(coordinator.$suspended) { suspended = $0 }
        .onChange(of: visible) { _, value in coordinator.setMonitorVisible(value) }
        .onChange(of: minutes) { cursor.reset() }
        .onChange(of: tab) { cursor.reset() }
        .onDisappear { visible = false; coordinator.setMonitorVisible(false) }
    }

    private var trends: some View {
        VStack(spacing: 0) {
            TimelineStatus(cursor: cursor, end: history.end, duration: Double(minutes * 60))
                .padding(.horizontal, 22).padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        panel("Temperature Trend", "thermometer.medium", [.cpuTemp, .gpuTemp, .battery])
                        panel("Processor Usage", "cpu", [.cpu, .gpu])
                    }
                    HStack(alignment: .top, spacing: 14) {
                        panel("Power Draw", "bolt.fill", [.power])
                        panel("Memory Usage", "memorychip", [.memory])
                    }
                    HStack(alignment: .top, spacing: 14) {
                        panel("Network", "network", [.download, .upload])
                        panel("Disk Activity", "internaldrive", [.read, .write])
                    }
                    HStack(alignment: .top, spacing: 14) {
                        panel("Compressed Memory & Swap", "memorychip", [.compressed, .swap])
                        panel("Fan Speed", "fan", [.fan1, .fan2])
                    }
                    sensorDetails
                    Label(t("History uses available readings from this session. Gaps indicate missing samples."), systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(20)
            }
        }
    }

    private func panel(_ title: String, _ symbol: String, _ metrics: [MonitorMetric]) -> some View {
        let end = history.end
        let duration = Double(minutes * 60)
        let rows = metrics.map { metric in
            MonitorRow(metric: metric, current: history[metric].current,
                       samples: history[metric].samples(endingAt: end, duration: duration))
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(t(title), systemImage: symbol).font(.headline)
                Spacer()
                if metrics.first == .fan1 { Text("RPM").font(.caption).foregroundStyle(.secondary) }
            }
            TrendPlot(rows: rows, start: end - duration, end: end)
                .overlay { PlotCursor(cursor: cursor, rows: rows, end: end, duration: duration) }
                .frame(height: 134)
                .overlay {
                    if rows.allSatisfy({ $0.samples.isEmpty }) {
                        Text(t("No sensor data")).foregroundStyle(.secondary).allowsHitTesting(false)
                    }
                }
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 7) {
                GridRow {
                    Color.clear.frame(height: 1)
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
                            Text(t(row.metric.name)).lineLimit(1)
                        }
                        .gridColumnAlignment(.leading)
                        CursorValue(cursor: cursor, row: row, end: end, duration: duration)
                        Text(row.display(row.minimum))
                        Text(row.display(row.average))
                        Text(row.display(row.maximum))
                    }
                    .font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.78)
                    .frame(height: 16)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(minHeight: metrics.count > 1 ? 85 : nil, alignment: .top)
        }
        .monitorPanel()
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

private extension MonitorMetric {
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
        case .cpu, .cpuTemp: .orange
        case .gpu, .gpuTemp: .indigo
        case .battery: .teal
        case .memory: .blue
        case .power: .green
        case .download, .read, .fan1, .compressed: .blue
        case .upload, .write, .fan2, .swap: .pink
        }
    }

    var isRate: Bool { [.upload, .download, .read, .write].contains(self) }
    var isBytes: Bool { isRate || self == .compressed || self == .swap }

    func format(_ value: Double) -> String {
        if isBytes {
            let index = [1e12, 1e9, 1e6, 1e3].filter { value >= $0 }.count
            let scaled = value / pow(1000, Double(index))
            let unit = ["B", "KB", "MB", "GB", "TB"][index]
            return scaled.formatted(.number.precision(.fractionLength(0...1))) + " " + unit + (isRate ? "/s" : "")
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
        minimum = samples.lazy.map(\.minimum).min()
        maximum = samples.lazy.map(\.maximum).max()
        let count = samples.reduce(0) { $0 + $1.count }
        average = count > 0 ? samples.reduce(0) { $0 + $1.sum } / Double(count) : nil
    }

    func display(_ value: Double?) -> String {
        guard let value else { return "—" }
        return metric.format(value)
    }
}

/// Batch line segments into paths, without a SwiftUI view per sample. A faint
/// min/max stroke preserves brief spikes in the minute-resolution overview.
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
            Label(locale.localized("Hover to compare readings. Click to pin."), systemImage: "cursorarrow")
                .foregroundStyle(.secondary)
            Spacer()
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
        .font(.callout).frame(height: 22)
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

    var body: some View {
        let time = cursor.time(end: end, duration: duration)
        let value = time.flatMap { MonitorSeries.value(at: $0, in: row.samples, duration: duration) }
        Text(row.display(time == nil ? row.current : value)).fontWeight(.semibold)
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
