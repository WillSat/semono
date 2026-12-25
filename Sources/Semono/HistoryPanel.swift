import SwiftUI

private extension MonitorMetric {
    @MainActor func historyTitle(_ locale: LocaleManager) -> String {
        let title = locale.localized(historyName)
        return self == .fan1 || self == .fan2 ? title + " · " + name : title
    }

    var historyName: String {
        switch self {
        case .cpu: "CPU Usage"
        case .gpu: "GPU Usage"
        case .memory: "Memory Usage"
        case .power: "Power Draw"
        case .cpuTemp: "CPU Temperature"
        case .gpuTemp: "GPU Temperature"
        case .battery: "Battery Temperature"
        case .upload: "Network Upload"
        case .download: "Network Download"
        case .read: "Disk Read"
        case .write: "Disk Write"
        case .compressed: "Compressed Memory"
        case .swap: "Swap"
        case .fan1, .fan2: "Fan Speed"
        }
    }
}

enum HistoryCategory: String, CaseIterable, Identifiable {
    case performance = "Performance", memory = "Memory", temperature = "Temperature"
    case network = "Network", disk = "Disk", fans = "Fans"

    var id: Self { self }

    var group: MonitorGroup {
        switch self {
        case .performance: .processors
        case .memory: .memory
        case .temperature: .temperature
        case .network: .network
        case .disk: .disk
        case .fans: .fans
        }
    }

    var metrics: [MonitorMetric] {
        switch self {
        case .performance: group.metrics + MonitorGroup.power.metrics
        case .memory: group.metrics + MonitorGroup.virtualMemory.metrics
        default: group.metrics
        }
    }
}

struct HistoryMetricSelection {
    var category: HistoryCategory = .memory
    private var choices: [HistoryCategory: MonitorMetric] = [:]

    var metric: MonitorMetric {
        get { choices[category] ?? category.metrics[0] }
        set {
            guard category.metrics.contains(newValue) else { return }
            choices[category] = newValue
        }
    }
}

private struct HistoryCategories: View {
    @Binding var selection: HistoryCategory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var hovered: HistoryCategory?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(HistoryCategory.allCases) { category in
                let selected = selection == category
                let title = locale.localized(category.rawValue)
                Button { selection = category } label: {
                    HStack(spacing: 6) {
                        Image(systemName: category.group.symbol)
                        Text(title).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .font(.callout.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .background(Color.primary.opacity(hovered == category ? 0.06 : 0), in: .rect(cornerRadius: 7))
                    .padding(.bottom, 5)
                    .overlay(alignment: .bottom) {
                        if selected { Capsule().fill(Color.accentColor).frame(height: 2) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = category } else if hovered == category { hovered = nil }
                }
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(alignment: .bottom) { Divider() }
    }
}

private struct HistoryNotice: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var locale = LocaleManager.shared
    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t("Save Monitoring History")).font(.headline)
                        Text(t("History is off. Live Monitor keeps the last 15 minutes in memory."))
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle(t("Save Monitoring History"), isOn: $settings.saveMonitorHistory)
                        .labelsHidden().toggleStyle(.switch)
                }
                Divider()
                period("clock", title: "24 hours", detail: "10-minute summaries", tint: .blue)
                Divider().padding(.leading, 48)
                period("calendar", title: "6 months", detail: "Hourly summaries", tint: .indigo)
            }
            .monitorPanel()
            Label {
                Text(t("History stays on this Mac. Turn recording off in Settings → Monitoring & Alerts to keep existing data without saving new readings."))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "lock.shield") }
            .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4)
        }
    }

    private func period(_ icon: String, title: String, detail: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3.weight(.medium))
                .frame(width: 34, height: 34).foregroundStyle(tint)
                .background(tint.opacity(0.12), in: .rect(cornerRadius: 9))
            Text(t(title)).fontWeight(.medium)
            Spacer()
            Text(t(detail)).foregroundStyle(.secondary)
        }
    }
}

struct HistoryPanel: View {
    @ObservedObject var history: MonitorHistory
    let active: Bool
    @ObservedObject private var locale = LocaleManager.shared
    @Binding var selection: HistoryMetricSelection
    @Binding var range: HistoryRange
    let showLive: () -> Void
    @State private var report: HistoryReport?
    @State private var loaded: Request?
    @State private var failed = false
    @State private var reload = 0

    private func t(_ key: String) -> String { locale.localized(key) }

    private struct Request: Equatable {
        let metric: MonitorMetric
        let range: HistoryRange
        let revision: Int
        let active: Bool
        let reload: Int
        let language: String
    }

    var body: some View {
        VStack(spacing: 16) {
            MonitorHeading(page: .history) {
                if history.enabled {
                    Picker(t("Time Range"), selection: $range) {
                        ForEach(HistoryRange.allCases, id: \.self) { Text(t($0.title)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
            }
            if history.enabled {
                dashboard
            } else {
                ScrollView { HistoryNotice() }
            }
        }
    }

    private enum DisplayState { case loading, empty, failure }

    private func status(_ state: DisplayState, metric: MonitorMetric) -> some View {
        VStack(spacing: 12) {
            if state == .loading {
                ProgressView().controlSize(.small).frame(width: 42, height: 42)
            } else {
                Image(systemName: state == .failure ? "externaldrive.badge.exclamationmark" : "chart.xyaxis.line")
                    .font(.title2).frame(width: 42, height: 42)
                    .foregroundStyle(state == .failure ? Color.orange : metric.tint)
                    .background(.quaternary, in: .rect(cornerRadius: 12))
            }
            Text(metric.historyTitle(locale) + " · " + t(range.title)).font(.headline)
            switch state {
            case .loading:
                Text(t("Loading history…"))
            case .empty:
                Text(t("Show this metric in the HUD or open Live Monitor to start collecting readings."))
                Button(t("Live Monitor"), action: showLive)
            case .failure:
                Text(t("Unable to Read"))
                Button(t("Try Again")) { reload += 1 }
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 220)
        .monitorPanel()
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var dashboard: some View {
        let metric = selection.metric
        let request = Request(metric: metric, range: range, revision: history.revision,
                              active: active, reload: reload, language: locale.appLanguage)
        return VStack(spacing: 12) {
            HistoryCategories(selection: $selection.category)
            HStack(spacing: 10) {
                Picker(t(selection.category.rawValue), selection: $selection.metric) {
                    ForEach(selection.category.metrics) { item in
                        Text(item.historyTitle(locale)).tag(item)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                .id(selection.category)
                Spacer()
                let cadence = t(range == .twoDays ? "Hourly trend" : "Daily trend")
                ViewThatFits(in: .horizontal) {
                    Label(cadence, systemImage: "chart.xyaxis.line").fixedSize()
                    Image(systemName: "chart.xyaxis.line").help(cadence).accessibilityLabel(cadence)
                }
                .font(.callout).foregroundStyle(.secondary)
                Button { reload += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .help(t("Refresh")).accessibilityLabel(t("Refresh"))
            }
            if failed && loaded == request {
                status(.failure, metric: metric)
            } else if let report, loaded?.metric == metric, loaded?.range == range {
                if report.total.count > 0 {
                    HistoryDashboard(report: report, metric: metric).id(report.dates.first)
                } else {
                    status(.empty, metric: metric)
                }
            } else {
                status(.loading, metric: metric)
            }
        }
        .onDisappear { report = nil; loaded = nil; failed = false }
        .task(id: request) {
            guard request.active else { return }
            let date = Date()
            do {
                let rows = try await history.hourly(request.metric, since: request.range.start(at: date), at: date)
                try Task.checkCancellation()
                var calendar = Calendar.current
                calendar.locale = Locale(identifier: request.language)
                let snapshot = calendar
                let updated = await Task.detached(priority: .userInitiated) {
                    HistoryReport(rows, range: request.range, now: date, calendar: snapshot)
                }.value
                try Task.checkCancellation()
                loaded = request
                report = updated
                failed = false
            } catch {
                if !Task.isCancelled { loaded = request; report = nil; failed = true }
            }
        }
    }
}

struct HistoryDashboard: View {
    let report: HistoryReport
    let metric: MonitorMetric
    @ObservedObject private var locale = LocaleManager.shared
    @State private var hovered: Int?
    @State private var pinned: Int?

    private func t(_ key: String) -> String { locale.localized(key) }

    private func dateLabel(_ date: Date) -> String {
        let format: Date.FormatStyle = report.hourly ? .dateTime.month().day().hour().minute() : .dateTime.year().month().day()
        return date.formatted(format.locale(Locale(identifier: locale.appLanguage)))
    }

    private func stat(_ label: String, value: Double?, symbol: String, emphasis: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(t(label), systemImage: symbol).font(.callout.weight(.medium))
                .foregroundStyle(emphasis ? metric.tint : Color.secondary)
            Text(value.map(metric.format) ?? "—")
                .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(emphasis ? metric.tint : Color.primary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.leading, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let index = (pinned ?? hovered).flatMap { report.trend.indices.contains($0) ? $0 : nil }
        let selection = index.map { report.trend[$0] } ?? report.total
        let detail = report.hourly ? nil : index
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 14) {
                    HStack {
                        Label(metric.historyTitle(locale), systemImage: "chart.line.uptrend.xyaxis")
                            .font(.headline)
                        Spacer()
                        if let index {
                            Image(systemName: pinned == nil ? "scope" : "pin.fill")
                            Text(dateLabel(report.dates[index])).monospacedDigit()
                            if pinned != nil {
                                Button(t("Reset")) { pinned = nil; hovered = nil }.controlSize(.small)
                            }
                        } else {
                            Text(dateLabel(report.dates[0]) + " – " + dateLabel(report.dates.last!))
                                .foregroundStyle(.secondary)
                        }
                    }.frame(height: 22)
                    HStack {
                        stat("Average", value: selection.count > 0 ? selection.mean : nil, symbol: "waveform.path", emphasis: true)
                        Divider()
                        stat("Minimum", value: selection.count > 0 ? selection.minimum : nil, symbol: "arrow.down")
                        Divider()
                        stat("Maximum", value: selection.count > 0 ? selection.maximum : nil, symbol: "arrow.up")
                    }.frame(height: 56)
                    HistoryPlot(buckets: report.trend, metric: metric, style: .trend,
                                labels: report.axisLabels,
                                selected: index, hover: { hovered = $0 }, pin: { pinned = pinned == $0 ? nil : $0 })
                        .frame(height: 190)
                    HStack(spacing: 6) {
                        Image(systemName: "minus").fontWeight(.heavy).foregroundStyle(metric.tint)
                        Text(t("Average"))
                        Image(systemName: "rectangle.fill").foregroundStyle(metric.tint.opacity(0.3))
                        Text(t("Minimum") + " – " + t("Maximum"))
                        Spacer()
                        Text(t(report.hourly ? "Hover to compare readings. Click to pin." : "Select a day to see its hourly readings."))
                    }.font(.caption).foregroundStyle(.secondary)
                }.monitorPanel()
                HStack(spacing: 14) {
                    HistoryBars(title: detail.map { dateLabel(report.dates[$0]) } ?? t("Average by hour"),
                                symbol: "clock", buckets: detail.map { report.dailyHours[$0] } ?? report.hours,
                                labels: (0..<24).map { String(format: "%02d:00", $0) }, metric: metric)
                    HistoryBars(title: t("Average by weekday"), symbol: "calendar", buckets: report.weekdays,
                                labels: report.weekdayLabels, metric: metric)
                }
                Label(t("Only recorded samples count. Gaps indicate missing readings."), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 18)
            }
        }
    }
}

private struct HistoryBars: View {
    let title: String
    let symbol: String
    let buckets: [MonitorBucket]
    let labels: [String]
    let metric: MonitorMetric
    @State private var hover: Int?
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if let hover {
                    Text(labels[hover] + "  " + (buckets[hover].count == 0 ? "—" : metric.format(buckets[hover].mean)))
                        .font(.callout.monospacedDigit()).foregroundStyle(metric.tint)
                }
            }.lineLimit(1).minimumScaleFactor(0.76).frame(height: 22)
            HistoryPlot(buckets: buckets, metric: metric, style: .bars, labels: labels,
                        selected: hover, hover: { hover = $0 }, pin: nil)
                .frame(height: 134)
        }.monitorPanel()
    }
}

private struct HistoryPlot: View {
    enum Style { case trend, bars }
    let buckets: [MonitorBucket]
    let metric: MonitorMetric
    let style: Style
    let labels: [String]
    let selected: Int?
    let hover: (Int?) -> Void
    let pin: ((Int) -> Void)?

    var body: some View {
        GeometryReader { proxy in
            let plot = CGRect(x: 74, y: 9, width: max(1, proxy.size.width - 90), height: max(1, proxy.size.height - 34))
            let step = plot.width / CGFloat(buckets.count)
            let tint = metric.tint
            let peak = buckets.lazy.filter { $0.count > 0 }.map { style == .trend ? $0.maximum : $0.mean }.max() ?? 0
            let scale = metric.unit == "%" ? 100 : max(1, (peak * 1.08).rounded(.up))
            let indexAt: (CGPoint) -> Int? = { point in
                guard plot.contains(point) else { return nil }
                return min(buckets.count - 1, Int((point.x - plot.minX) / step))
            }
            Canvas { context, size in
                func x(_ i: Int) -> Double { plot.minX + (Double(i) + 0.5) * step }
                func y(_ value: Double) -> Double { plot.maxY - plot.height * value / scale }
                for tick in 0...4 {
                    let value = scale * Double(tick) / 4
                    var line = Path()
                    line.move(to: CGPoint(x: plot.minX, y: y(value)))
                    line.addLine(to: CGPoint(x: plot.maxX, y: y(value)))
                    context.stroke(line, with: .color(.secondary.opacity(0.23)), lineWidth: 0.6)
                    context.draw(Text(metric.format(value)).font(.caption2).foregroundColor(.secondary),
                                 at: CGPoint(x: plot.minX - 7, y: y(value)), anchor: .trailing)
                }
                let ticks = labels.count == 7 ? 7 : 5
                for tick in 0..<ticks {
                    let i = labels.count == 7 ? tick : min(labels.count - 1, tick * labels.count / (ticks - 1))
                    let label = context.resolve(Text(labels[i]).font(.caption2).foregroundColor(.secondary))
                    let halfWidth = label.measure(in: size).width / 2
                    context.draw(label, at: CGPoint(x: min(x(i), size.width - halfWidth), y: plot.maxY + 14))
                }
                var line = Path()
                var marks = Path()
                var dots = Path()
                var connected = false
                for (i, b) in buckets.enumerated() {
                    guard b.count > 0 else { connected = false; continue }
                    let point = CGPoint(x: x(i), y: y(b.mean))
                    if style == .trend {
                        let w = min(15, step * 0.68)
                        marks.addRoundedRect(in: CGRect(x: x(i) - w / 2, y: y(b.maximum), width: w,
                            height: max(1, y(b.minimum) - y(b.maximum))), cornerSize: CGSize(width: 2, height: 2))
                        if connected { line.addLine(to: point) } else { line.move(to: point) }
                        if !connected || step > 10 {
                            dots.addEllipse(in: CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5))
                        }
                        connected = true
                    } else {
                        let w = min(32, step * 0.70)
                        marks.addRoundedRect(in: CGRect(x: x(i) - w / 2, y: min(point.y, plot.maxY - 2),
                            width: w, height: max(2, plot.maxY - point.y)), cornerSize: CGSize(width: 3, height: 3))
                    }
                }
                context.fill(marks, with: .color(tint.opacity(style == .trend ? 0.22 : 0.8)))
                context.stroke(line, with: .color(tint), style: .init(lineWidth: 2, lineJoin: .round))
                context.fill(dots, with: .color(tint))
                if let selected {
                    let b = buckets[selected]
                    let width = style == .trend ? 1 : step
                    context.fill(Path(CGRect(x: x(selected) - width / 2, y: plot.minY, width: width, height: plot.height)),
                                 with: .color(Color.primary.opacity(style == .trend ? 0.55 : 0.1)))
                    if b.count > 0 {
                        let spot = Path(ellipseIn: CGRect(x: x(selected) - 4, y: y(b.mean) - 4, width: 8, height: 8))
                        context.fill(spot, with: .color(tint))
                        context.stroke(spot, with: .color(Color(nsColor: .controlBackgroundColor)), lineWidth: 2)
                    }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case let .active(location) = phase { hover(indexAt(location)) } else { hover(nil) }
            }
            .onTapGesture { point in if let i = indexAt(point) { pin?(i) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(metric.name))
            .accessibilityValue(Text(selected.map { buckets[$0].count > 0 ? labels[$0] + " " + metric.format(buckets[$0].mean) : "—" } ?? ""))
            .accessibilityAdjustableAction { direction in
                let i = selected ?? 0
                hover(min(buckets.count - 1, max(0, i + (direction == .increment ? 1 : -1))))
            }
        }
    }
}
