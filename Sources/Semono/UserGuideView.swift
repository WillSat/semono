import SwiftUI

private enum GuideTopic: String, CaseIterable, Identifiable {
    case start = "Quick Start"
    case lid = "Lid Sleep"
    case readings = "Reading the HUD"
    case settings = "Customize Semono"
    case tools = "Tools & Devices"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .start: "cursorarrow.click.2"
        case .lid: "laptopcomputer"
        case .readings: "chart.bar.xaxis"
        case .settings: "slider.horizontal.3"
        case .tools: "wrench.and.screwdriver"
        }
    }
}

struct UserGuideView: View {
    @ObservedObject private var locale = LocaleManager.shared
    @State private var topic: GuideTopic = .start
    @State private var blocks = false

    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        NavigationSplitView {
            List(GuideTopic.allCases, selection: $topic) { item in
                Label(t(item.rawValue), systemImage: item.symbol)
                    .padding(.vertical, 5)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 182, ideal: 200, max: 250)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(t(topic == .lid ? "Keep Awake with Lid Closed" : topic.rawValue))
                        .font(.system(size: 27, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    switch topic {
                    case .start: start
                    case .lid: lid
                    case .readings: readings
                    case .settings: settings
                    case .tools: tools
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
            .id(topic)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationSplitViewStyle(.balanced)
        .navigationTitle(t("User Guide"))
        .frame(minWidth: 740, minHeight: 580)
        .background(WindowRegistration(window: .guide))
    }

    @ViewBuilder private var start: some View {
        GuideDesktop()
        paragraph("Semono lives in the menu bar. The floating HUD shows what your Mac is doing, even when you switch apps.")
        VStack(spacing: 16) {
            row("cursorarrow.click", "Menu Bar", "Click or right-click the Semono icon or reading to open the same menu.")
            Divider()
            row("laptopcomputer", "Keep Awake with Lid Closed", "Keep working with the display off", destination: .lid)
            Divider()
            row("rectangle.grid.1x2", "Reading the HUD", "Try the sample readings and see what each column means.", destination: .readings)
        }
    }

    @ViewBuilder private var lid: some View {
        paragraph("Keep an agent, download or playlist running when you close your MacBook. Leave Semono open so it can turn off the built-in display when no other screen is connected.")
        VStack(alignment: .leading, spacing: 20) {
            row("1.circle.fill", "Menu Bar", "Click the Semono icon or reading in the menu bar. Choose Keep Awake with Lid Closed and approve the administrator prompt.")
            row("2.circle.fill", "Check the switch", "Open the menu again. A checkmark means sleep is disabled on battery and external power, even with the lid open.")
            row("3.circle.fill", "Restore sleep", "Choose the same item and authorize the change. When the checkmark disappears, your normal sleep settings apply again.")
        }
        row("bell", "Lid Reminder", "Also remind me when unplugging or quitting with sleep disabled.")
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(t("Stays on after quitting Semono")).font(.headline)
                paragraph("This system setting uses more battery. Keep the vents clear and turn it off before putting your MacBook in a bag.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.09), in: .rect(cornerRadius: 12))
        DisclosureGroup(t("Restore sleep without Semono")) {
            VStack(alignment: .leading, spacing: 8) {
                paragraph("Run this command in Terminal and enter your administrator password when prompted.")
                Text(verbatim: "sudo pmset -a disablesleep 0")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var readings: some View {
        paragraph("These examples use fixed values. A dash means a reading is unavailable or still needs a second sample.")
        Toggle(t("Block Display"), isOn: $blocks)
            .toggleStyle(.switch)
            .controlSize(.small)
        VStack(alignment: .leading, spacing: 7) {
            ForEach(HUDColumn.allCases, id: \.self) { column in
                if column != .compute { Divider() }
                HStack(spacing: 18) {
                    GuideHUD(columns: [column], blocks: blocks)
                        .clipShape(.rect(cornerRadius: 5))
                        .frame(width: 96)
                    paragraph(column.guideText)
                }
            }
        }
    }

    @ViewBuilder private var settings: some View {
        settingsButton
        VStack(spacing: 16) {
            ForEach(SettingsSection.allCases) { section in
                if section != .hud { Divider() }
                row(section.icon, section.titleKey, section.guideText)
            }
        }
    }

    private var settingsButton: some View {
        Button {
            SettingsStore.shared.syncLoginItemState()
            WindowRouter.openSettings?()
        } label: {
            Label(t("Semono Settings"), systemImage: "gearshape")
        }
        .controlSize(.large)
    }

    @ViewBuilder private var tools: some View {
        Button {
            WindowRouter.openMonitor?()
        } label: {
            Label(t("Data Monitor & Statistics"), systemImage: "chart.xyaxis.line")
        }
        .controlSize(.large)
        paragraph("Compare eight charts on one timeline from one minute to 24 hours. Hover to inspect a time, then click to pin it while scrolling.")
        paragraph("Sort the top five processes by CPU or memory. On MacBooks, open Battery for charge, power, runtime and health.")
        paragraph("History uses available readings from this session. Gaps indicate missing samples.")
        Divider()
        Button {
            WindowRouter.openTools?()
        } label: {
            Label(t("Screen Corners"), systemImage: "rectangle.roundedbottom")
        }
        .controlSize(.large)
        paragraph("Round the lower corners of the built-in display. Choose Advanced to adjust the radius and curvature. The corners fade when the pointer approaches.")
        Divider()
        Button {
            WindowRouter.openDeviceInfo?()
        } label: {
            Label(t("Device Information"), systemImage: "desktopcomputer")
        }
        .controlSize(.large)
        paragraph("Choose a category and search its report for hardware or software details. Refresh the category after a device changes.")
    }

    private func paragraph(_ key: String) -> some View {
        Text(t(key))
            .font(.system(size: 14))
            .lineSpacing(3)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func row(_ symbol: String, _ title: String, _ detail: String,
                                  destination: GuideTopic? = nil) -> some View {
        let content = HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 28, height: 24)
            VStack(alignment: .leading, spacing: 5) {
                Text(t(title)).font(.system(size: 15, weight: .semibold))
                paragraph(detail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if destination != nil {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
                    .frame(maxHeight: .infinity)
            }
        }
        .contentShape(Rectangle())
        if let destination {
            Button { topic = destination } label: { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}

private extension HUDColumn {
    var guideText: String {
        switch self {
        case .compute: "CPU and GPU show utilization. PWR is power draw in watts."
        case .temperature: "CPU and GPU show average sensor temperatures in °C. BAT is the battery temperature."
        case .fans: "FAN counts fans. F1 and F2 show revolutions per minute. A stopped fan reads 0."
        case .memory: "MEM includes compressed memory. CMP 2.3G means compressed data occupies 2.3 GB of RAM. SWAP is space used on disk."
        case .storage: "DR and DW show disk reads and writes per second. THM is thermal pressure from 0 (normal) to 3 (critical)."
        case .network: "Wi-Fi signal is in dBm. A value closer to zero is stronger. ↑ is upload and ↓ is download. 1.2M means 1.2 MB/s."
        }
    }
}

private extension SettingsSection {
    var guideText: String {
        switch self {
        case .hud: "Choose one or more displays or follow the pointer. Set the corner, margins and refresh interval."
        case .appearance: "Change the theme, opacity, font and size. Use blocks for percentages or blend colors as readings change."
        case .columns: "Start with the four default columns. Add Fans or Storage, or hide columns to make the HUD narrower."
        case .menuBar: "Pin one reading or choose Icon Only. Hide the HUD and close the monitors to pause sampling in Icon Only mode."
        case .general: "Manage startup, alerts, lid reminders, language and updates, or restore defaults."
        }
    }
}
