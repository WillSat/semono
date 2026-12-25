import AppKit
import Combine

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let metrics: SamplingCoordinator
    var onVisibilityChange: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    private var metric: StatusBarMetric = .icon

    init(metrics: SamplingCoordinator) {
        self.metrics = metrics
    }

    private var statusItem: NSStatusItem?
    private(set) var menubarView: MenubarContentView?
    private var cancellables = Set<AnyCancellable>()
    private let monitorItem = NSMenuItem()
    private let lidItem = NSMenuItem()
    let lidReminders = LidReminders()
    private var changingLidSleep = false
    private var lidDisplayObserver: LidDisplayObserver?
    /// Checkable "Show HUD" item, kept in sync with the persisted setting.
    private var hudMenuItem: NSMenuItem?
    private var infoMenuItem: NSMenuItem?
    private var toolsMenuItem: NSMenuItem?
    private var guideMenuItem: NSMenuItem?
    private var updateMenuItem: NSMenuItem?
    private var settingsMenuItem: NSMenuItem?
    private var aboutMenuItem: NSMenuItem?
    private var quitMenuItem: NSMenuItem?
    /// The menu bar can disappear while the process keeps running (full-screen
    /// Spaces). A light visibility probe is what lets sampling stop then, and
    /// start again when the bar is revealed.
    private var statusBarVisibilityTimer: Timer?
    private var visibilitySettle: Task<Void, Never>?
    private var lastStatusBarVisible: Bool?
    /// Minimum status bar item width so the readout stays comfortably clickable.
    private static let statusBarMinWidth: CGFloat = 28

    func start() {
        metric = SamplingDemand.current().statusBarMetric
        setupStatusBar()
        metrics.$snapshot.sink { [weak self] snapshot in
            self?.updateStatusBarTitle(snapshot)
        }.store(in: &cancellables)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.visibilityEvent() }
            .store(in: &cancellables)
        if let window = menubarView?.window {
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.visibilityEvent() }
                .store(in: &cancellables)
        }
    }

    func stop() {
        lidReminders.stop()
        lidDisplayObserver = nil
        visibilitySettle?.cancel()
        statusBarVisibilityTimer?.invalidate()
        statusBarVisibilityTimer = nil
        cancellables.removeAll()
        onVisibilityChange = nil
    }

    func settingsDidChange() {
        updateMenuHelp()
        if lidDisplayObserver != nil { refreshLidItem() }
        refreshHUDMenuState()
        UpdateChecker.shared.settingsChanged()
        let next = SamplingDemand.current().statusBarMetric
        if metric != next {
            metric = next
            updateStatusBarTitle()
        }
    }

    // MARK: - Status Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        let view = MenubarContentView()

        let menu = NSMenu()
        // On macOS 26 an .on item reserves a gutter across the whole menu
        // even with showsStateColumn disabled. Show the checkmark on the right.
        menu.showsStateColumn = false
        // The update item is enabled/disabled explicitly; auto-validation can
        // otherwise disable programmatic actions whose targets are this
        // controller.
        menu.autoenablesItems = false
        menu.delegate = self
        menu.appearance = MenubarContentView.systemMenuAppearance()

        monitorItem.target = self
        monitorItem.action = #selector(openMonitor)
        menu.addItem(monitorItem)
        menu.addItem(.separator())

        let hudItem = NSMenuItem(
            title: LocaleManager.shared.localized("Show HUD"),
            action: #selector(toggleHUD),
            keyEquivalent: ""
        )
        hudItem.target = self
        menu.addItem(hudItem)
        hudMenuItem = hudItem
        lidItem.target = self
        lidItem.action = #selector(toggleLidSleep)
        menu.addItem(lidItem)
        refreshLidItem()

        menu.addItem(NSMenuItem.separator())

        let infoItem = NSMenuItem(
            title: menuTitle("Device Information"),
            action: #selector(openDeviceInfo),
            keyEquivalent: "i"
        )
        infoItem.target = self
        menu.addItem(infoItem)
        infoMenuItem = infoItem

        let toolsItem = NSMenuItem(
            title: menuTitle("Screen Corners"),
            action: #selector(openTools),
            keyEquivalent: ""
        )
        toolsItem.target = self
        menu.addItem(toolsItem)
        toolsMenuItem = toolsItem

        menu.addItem(NSMenuItem.separator())

        let updateItem = NSMenuItem(
            title: LocaleManager.shared.localized("Check for Updates…"),
            action: #selector(performUpdateAction),
            keyEquivalent: ""
        )
        updateItem.target = self
        updateMenuItem = updateItem

        let settingsItem = NSMenuItem(
            title: menuTitle("Settings..."),
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)
        settingsMenuItem = settingsItem

        let guideItem = NSMenuItem(
            title: menuTitle("User Guide"),
            action: #selector(openGuide),
            keyEquivalent: ""
        )
        guideItem.target = self
        menu.addItem(guideItem)
        menu.addItem(updateItem)
        guideMenuItem = guideItem

        let aboutItem = NSMenuItem(
            title: menuTitle("About Semono"),
            action: #selector(openAbout),
            keyEquivalent: ""
        )
        aboutItem.target = self
        menu.addItem(aboutItem)
        aboutMenuItem = aboutItem

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: LocaleManager.shared.localized("Quit Semono"),
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
        quitMenuItem = quitItem
        refreshMenuTitles()
        applyMenuImages()
        view.menu = menu

        // Configure the readout before the view is inserted: icon-only mode is
        // paused, so there may be no later metric change to make the menu bar
        // take a fresh snapshot of the view.
        menubarView = view
        updateMenuHelp()
        updateStatusBarTitle()
        statusItem?.view = view
        observeUpdateChecker()
        UpdateChecker.shared.start()

        // Icon-only mode is paused, so an update of the readout never comes.
        // A couple of late invalidations let the item settle into the menu bar
        // before the system takes its snapshot.
        for delay in [0.3, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak view] in
                view?.needsDisplay = true
            }
        }
    }

    private func updateStatusBarTitle(_ snapshot: Sampler.Sample? = nil, forceLayout: Bool = false) {
        guard let view = menubarView else { return }
        let readout = metric.readout(from: snapshot ?? metrics.snapshot)
        guard forceLayout || view.readout != readout else { return }
        view.readout = readout
        guard !view.isChecking else { return }
        let width = max(Self.statusBarMinWidth, view.fittingWidth)
        if statusItem?.length != width {
            statusItem?.length = width
        }
    }

    private func observeUpdateChecker() {
        let checker = UpdateChecker.shared
        updateCheckerStateChanged(checker.state)
        checker.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] state in self?.updateCheckerStateChanged(state) }
            .store(in: &cancellables)
    }

    private func updateCheckerStateChanged(_ state: UpdateChecker.State) {
        let checking = UpdateChecker.shared.isChecking
        menubarView?.isChecking = checking
        if checking {
            statusItem?.length = 24
        } else {
            updateStatusBarTitle(forceLayout: true)
        }
        refreshUpdateMenuState()
    }

    private func refreshUpdateMenuState() {
        guard let item = updateMenuItem else { return }
        let locale = LocaleManager.shared
        let checker = UpdateChecker.shared
        if checker.isChecking {
            item.title = locale.localized("Checking for Updates…")
            item.isEnabled = false
            item.action = nil
        } else if checker.hasUpdate {
            item.title = locale.localized("Go to Update")
            item.isEnabled = true
            item.action = #selector(performUpdateAction)
        } else {
            item.title = locale.localized("Check for Updates…")
            item.isEnabled = true
            item.action = #selector(performUpdateAction)
        }
        item.image = menuIcon(
            checker.hasUpdate ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath",
            description: item.title
        )
    }

    /// AppKit menu titles are not SwiftUI-localized, so a language change is
    /// reflected the next time the menu opens.
    private func refreshMenuTitles() {
        let locale = LocaleManager.shared
        monitorItem.title = menuTitle("Data Monitor & Statistics")
        hudMenuItem?.title = locale.localized("Show HUD")
        infoMenuItem?.title = menuTitle("Device Information")
        toolsMenuItem?.title = menuTitle("Screen Corners")
        guideMenuItem?.title = menuTitle("User Guide")
        settingsMenuItem?.title = menuTitle("Settings...")
        aboutMenuItem?.title = menuTitle("About Semono")
        quitMenuItem?.title = locale.localized("Quit Semono")
        refreshHUDMenuState()
        refreshUpdateMenuState()
    }

    /// A window-opening menu item gets one Unicode ellipsis, regardless of
    /// whether the localization already contains ASCII dots or a Unicode
    /// ellipsis. Toggles and Quit deliberately stay unfinished.
    private func menuTitle(_ key: String) -> String {
        var title = LocaleManager.shared.localized(key)
        while title.hasSuffix(".") || title.hasSuffix("…") {
            title.removeLast()
        }
        return title + "…"
    }

    private func applyMenuImages() {
        let locale = LocaleManager.shared
        hudMenuItem?.image = menuIcon("eye", description: locale.localized("Show HUD"))
        lidItem.image = menuIcon("laptopcomputer", description: lidItem.title)
        monitorItem.image = menuIcon("chart.xyaxis.line", description: monitorItem.title)
        infoMenuItem?.image = menuIcon("desktopcomputer", description: locale.localized("Device Information"))
        toolsMenuItem?.image = menuIcon("rectangle.roundedbottom", description: locale.localized("Screen Corners"))
        guideMenuItem?.image = menuIcon("book", description: locale.localized("User Guide"))
        settingsMenuItem?.image = menuIcon("gearshape", description: menuTitle("Settings..."))
        quitMenuItem?.image = menuIcon("rectangle.portrait.and.arrow.right", description: locale.localized("Quit Semono"))
        aboutMenuItem?.image = menuIcon("info.circle", description: locale.localized("About Semono"))
        // The update item's icon is installed by refreshUpdateMenuState().
    }

    /// Keep a fixed-size mask so AppKit can apply the menu's normal,
    /// highlighted and disabled foreground colors at draw time.
    private func menuIcon(_ systemName: String, description: String) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: systemName, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular)) else { return nil }

        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
            let size = symbol.size
            guard size.width > 0, size.height > 0 else { return false }
            let scale = min(1, rect.width / size.width, rect.height / size.height)
            let width = size.width * scale
            let height = size.height * scale
            symbol.draw(in: NSRect(
                x: rect.midX - width / 2, y: rect.midY - height / 2,
                width: width, height: height
            ))
            NSColor.black.setFill()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }

    private func refreshHUDMenuState() {
        guard let item = hudMenuItem else { return }
        setToggleState(item, isOn: SettingsStore.shared.showHUD)
    }

    private func setToggleState(_ item: NSMenuItem, isOn: Bool) {
        guard item.representedObject as? Bool != isOn else { return }
        item.representedObject = isOn
        item.setAccessibilityValue(isOn)
        item.badge = isOn ? NSMenuItemBadge(string: "✓") : nil
    }

    /// True while the status item can actually be seen. NSStatusItem.isVisible
    /// does not account for a full-screen Space hiding the menu bar, so the
    /// item window's visibility/occlusion state and the window server's menu
    /// bar window are consulted as well.
    private func isStatusBarVisible() -> Bool {
        guard let item = statusItem else { return false }
        let window = item.view?.window
        return StatusBarVisibility.isVisible(
            itemVisible: item.isVisible,
            windowExists: window != nil,
            windowVisible: window?.isVisible ?? true,
            windowOcclusionVisible: window?.occlusionState.contains(.visible) ?? true,
            menuBarOnScreen: MenuBarProbe.isOnScreen()
        )
    }

    /// When the HUD already requests the menu metric, visibility cannot
    /// affect the work done. Skip both the timer and the window list scan.
    func visibilityForSampling(needsProbe: Bool) -> Bool {
        guard needsProbe else {
            statusBarVisibilityTimer?.invalidate()
            statusBarVisibilityTimer = nil
            visibilitySettle?.cancel()
            visibilitySettle = nil
            lastStatusBarVisible = nil
            return true
        }
        if statusBarVisibilityTimer == nil {
            lastStatusBarVisible = isStatusBarVisible()
            let timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.probeVisibility() }
            }
            timer.tolerance = 1
            statusBarVisibilityTimer = timer
        }
        return lastStatusBarVisible ?? true
    }

    /// Space changes may arrive before the menu bar finishes sliding.
    /// Probe immediately and once after the transition. The repeating timer
    /// only covers auto-hide transitions for which AppKit sends no event.
    private func visibilityEvent() {
        guard statusBarVisibilityTimer != nil else { return }
        probeVisibility()
        visibilitySettle?.cancel()
        visibilitySettle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.probeVisibility()
        }
    }

    private func probeVisibility() {
        guard statusBarVisibilityTimer != nil else { return }
        let visible = isStatusBarVisible()
        guard visible != lastStatusBarVisible else { return }
        lastStatusBarVisible = visible
        onVisibilityChange?()
    }

    // MARK: - Lid sleep

    private func updateMenuHelp() {
        let help = LocaleManager.shared.localized("Click or right-click the Semono icon or reading to open the same menu.")
        guard menubarView?.toolTip != help else { return }
        menubarView?.toolTip = help
        menubarView?.setAccessibilityHelp(help)
    }

    private func refreshLidItem() {
        let locale = LocaleManager.shared
        let state = LidSleep.state
        lidItem.title = locale.localized("Keep Awake with Lid Closed")
        setToggleState(lidItem, isOn: state == .on)
        lidItem.isEnabled = state != .unavailable && !changingLidSleep
        if changingLidSleep {
            lidItem.subtitle = locale.localized("Waiting for authorization…")
        } else {
            switch state {
            case .unavailable: lidItem.subtitle = locale.localized("Lid control unavailable")
            case .off: lidItem.subtitle = nil
            case .on: lidItem.subtitle = locale.localized("Stays on after quitting Semono")
            }
        }
        lidReminders.configure(enabled: state == .on) { [weak self] in
            guard let self, !changingLidSleep, LidSleep.state == .on else { return }
            changeLidSleep(false)
        }
        if state == .on {
            if lidDisplayObserver == nil { lidDisplayObserver = LidDisplayObserver() }
        } else {
            lidDisplayObserver = nil
        }
    }

    @objc private func toggleLidSleep() {
        guard !changingLidSleep else { return }
        guard let checked = lidItem.representedObject as? Bool,
              let enable = LidSleep.state.toggleTarget(checked: checked) else {
            refreshLidItem()
            return
        }
        changeLidSleep(enable)
    }

    func confirmTermination() -> NSApplication.TerminateReply {
        guard !changingLidSleep else { return .terminateCancel }
        guard LidSleep.state == .on else { return .terminateNow }
        let locale = LocaleManager.shared
        let alert = NSAlert()
        alert.messageText = locale.localized("System sleep is still disabled.")
        alert.informativeText = locale.localized("This system setting uses more battery. Keep the vents clear and turn it off before putting your MacBook in a bag.")
        alert.addButton(withTitle: locale.localized("Restore Sleep & Quit"))
        alert.addButton(withTitle: locale.localized("Quit Without Restoring"))
        alert.addButton(withTitle: locale.localized("Cancel")).keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            guard LidSleep.state == .on else { return .terminateNow }
            changeLidSleep(false, quitting: true)
            return .terminateLater
        case .alertSecondButtonReturn: return .terminateNow
        default: return .terminateCancel
        }
    }

    private func changeLidSleep(_ enable: Bool, quitting: Bool = false) {
        changingLidSleep = true
        refreshLidItem()
        let locale = LocaleManager.shared
        let prompt = enable
            ? locale.localized("Semono will disable system sleep even with the lid open or after you quit. Keep your Mac ventilated and turn this off before packing it away.")
            : locale.localized("Allow your Mac to sleep normally again.")
        Task {
            let result = await LidSleep.setEnabled(enable, prompt: prompt)
            changingLidSleep = false
            refreshLidItem()
            if quitting { NSApp.reply(toApplicationShouldTerminate: result == .changed) }
            if result == .failed {
                NSApp.activate()
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = locale.localized("Could not confirm the sleep setting.")
                alert.informativeText = locale.localized("Check the menu and try again with administrator privileges.")
                alert.addButton(withTitle: locale.localized("OK"))
                alert.runModal()
            }
        }
    }

    // MARK: - HUD Toggle

    @objc private func toggleHUD() {
        SettingsStore.shared.showHUD.toggle()
        refreshHUDMenuState()
    }

    // MARK: - Window Opening

    @objc private func openMonitor() {
        NSApp.activate()
        WindowRouter.openMonitor?()
    }

    @objc private func openDeviceInfo() {
        NSApp.activate()
        WindowRouter.openDeviceInfo?()
    }

    @objc private func openSettings() {
        NSApp.activate()
        onOpenSettings?()
        WindowRouter.openSettings?()
    }

    @objc private func openTools() {
        NSApp.activate()
        WindowRouter.openTools?()
    }

    @objc private func openGuide() {
        NSApp.activate()
        WindowRouter.openGuide?()
    }

    @objc private func openAbout() {
        NSApp.activate()
        WindowRouter.openAbout?()
    }

    func menuWillOpen(_ menu: NSMenu) {
        // The status menu otherwise inherits the menu bar's vibrant appearance,
        // which can be dark even when the app windows and system menus are
        // light. Follow the app's effective appearance instead.
        menu.appearance = MenubarContentView.systemMenuAppearance()
        refreshLidItem()
        // Refresh the update entry at the last moment so a check that finished
        // while the menu was closed is reflected immediately.
        refreshMenuTitles()
        applyMenuImages()
    }

    @objc private func performUpdateAction() {
        if UpdateChecker.shared.hasUpdate {
            UpdateChecker.shared.openRelease()
        } else {
            UpdateChecker.shared.checkForUpdates(manual: true)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

}
