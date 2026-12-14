import AppKit
import ServiceManagement

enum Prefs {
    static let showPercentageKey = "ShowPercentage"

    static var showPercentage: Bool {
        get { UserDefaults.standard.object(forKey: showPercentageKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showPercentageKey) }
    }
}

/// Owns the status item: keeps the icon in sync with the battery and builds the battery menu.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let monitor = BatteryMonitor()
    private let energy = EnergyUsageSampler()
    private let overlay = FillOverlayView()
    private let menu = NSMenu()
    private var glyph = GlyphState()
    private var menuIsOpen = false

    /// `--demo <state>` shows a made-up battery state instead of the real one (see README).
    private let demo: BatteryState? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo"), i + 1 < args.count else { return nil }
        return BatteryState.demo(args[i + 1])
    }()

    /// `--demo-apps` lists a few open apps under Using Significant Energy (see README).
    private let demoApps = CommandLine.arguments.contains("--demo-apps")

    private var state: BatteryState { demo ?? monitor.state }

    override init() {
        super.init()
        statusItem.autosaveName = "ClassicBattery"
        if let button = statusItem.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Battery")
            overlay.button = button
            overlay.frame = button.bounds
            overlay.autoresizingMask = [.width, .height]
            button.addSubview(overlay)
        }
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        monitor.onChange = { [weak self] _ in self?.render() }
        monitor.start()
        energy.onChange = { [weak self] in
            guard let self, self.menuIsOpen else { return }
            self.rebuildMenu()
        }
        energy.start()
        render()

        // `--open-menu [seconds]`: open the menu after launch and keep it open, 4 s by default (for screenshots).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--open-menu") {
            let seconds = i + 1 < args.count ? Double(args[i + 1]) ?? 4 : 4
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self?.menu.cancelTracking() }
                self?.statusItem.button?.performClick(nil)
            }
        }
    }

    // MARK: Icon

    private func render() {
        let state = self.state
        let glyph = GlyphState(state, showPercentage: Prefs.showPercentage)
        guard let button = statusItem.button else { return }
        if glyph != self.glyph || button.image == nil {
            self.glyph = glyph
            let made = BatteryGlyphRenderer.makeStatusImage(for: glyph)
            button.image = made.image
            overlay.glyph = glyph
            overlay.glyphLayout = made.layout
            overlay.needsDisplay = true
        }
        button.setAccessibilityValue(accessibilityValue(for: state))
    }

    /// Mirrors Control Center's VoiceOver strings.
    private func accessibilityValue(for s: BatteryState) -> String {
        guard s.hasBattery else { return "No Batteries" }
        let pct = s.percentString
        if s.isOnExternalPower {
            if s.isCharging { return "\(pct), charging" }
            if !s.isFullyCharged && (s.optimizedChargingEngaged || s.percent < 100) { return "\(pct), charging on hold" }
            return "\(pct), power connected"
        }
        return pct
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        monitor.refresh()
        rebuildMenu()
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        energy.refresh()   // like Control Center, ask again on open; the rows update if it changed
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
    }

    private func rebuildMenu() {
        let s = state
        menu.removeAllItems()

        // Header: "Battery" ........ "64%"
        let header = NSMenuItem()
        header.view = MenuHeaderView(title: "Battery", value: s.hasBattery ? s.percentString : "")
        header.isEnabled = false   // so the arrow keys skip it: it draws no highlight
        menu.addItem(header)

        if !s.hasBattery {
            menu.addItem(disabled("No Batteries"))
        } else {
            menu.addItem(disabled(s.isUPS ? "Power Source: UPS" : (s.isOnExternalPower ? "Power Source: Power Adapter" : "Power Source: Battery")))
            if let status = chargeStatusLine(s) { menu.addItem(disabled(status)) }
            if s.needsService { menu.addItem(disabled("Service Recommended")) }
        }

        // Energy Mode: Control Center's round Low Power toggle.
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Energy Mode"))
        // No `state` on the item: an item that is on makes the menu indent every standard item for a
        // checkmark, even with showsStateColumn off. The toggle shows the state, and tells VoiceOver.
        menu.addItem(row("Low Power", .toggle(symbol: "battery.25percent", isOn: s.lowPowerMode), action: #selector(toggleLowPowerMode(_:))))

        // Using Significant Energy, each app with its icon.
        menu.addItem(.separator())
        let apps = demoApps ? EnergyUsageSampler.demoEntries() : energy.significantApps()
        if apps.isEmpty {
            menu.addItem(disabled("No Apps Using Significant Energy"))
        } else {
            menu.addItem(.sectionHeader(title: "Using Significant Energy"))
            for entry in apps {
                let item = row(entry.name, .icon(entry.icon), action: #selector(activateApp(_:)))
                item.representedObject = entry.app
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        menu.addItem(action("Battery Settings…", #selector(openBatterySettings)))

        // This app's own options, out of the way of the classic layout.
        menu.addItem(.separator())
        let appItem = NSMenuItem(title: "Classic Battery", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let pct = action("Show Percentage", #selector(toggleShowPercentage(_:)))
        pct.state = Prefs.showPercentage ? .on : .off
        sub.addItem(pct)
        let login = action("Open at Login", #selector(toggleOpenAtLogin(_:)))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        sub.addItem(login)
        sub.addItem(.separator())
        sub.addItem(action("Hide the macOS 27 Battery Icon…", #selector(openMenuBarSettings)))
        if LowPowerMode.ruleInstalled {
            sub.addItem(action("Remove Low Power Mode Permission…", #selector(removeLowPowerModePermission)))
        }
        sub.addItem(.separator())
        sub.addItem(action("Quit Classic Battery", #selector(quit), key: "q"))
        appItem.submenu = sub
        menu.addItem(appItem)
    }

    private func chargeStatusLine(_ s: BatteryState) -> String? {
        guard s.isOnExternalPower else { return nil }
        if s.isCharging {
            guard let minutes = s.timeToFull else { return nil }   // still calculating
            if minutes > 600 { return "More than 10 hours until fully charged" }
            return "\(minutes / 60):\(String(format: "%02d", minutes % 60)) until fully charged"
        }
        if s.isFullyCharged { return "Fully Charged" }
        if s.optimizedChargingEngaged || s.percent >= 80 { return "Charging On Hold" }
        return "Battery Is Not Charging"
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        return item
    }

    /// An item drawn by `MenuRowView`. The title is still set, for type-select and VoiceOver.
    private func row(_ title: String, _ leading: MenuRowView.Leading, action selector: Selector) -> NSMenuItem {
        let item = action(title, selector)
        item.view = MenuRowView(title: title, leading: leading)
        return item
    }

    // MARK: Actions

    @objc private func toggleShowPercentage(_ sender: NSMenuItem) {
        Prefs.showPercentage.toggle()
        render()
    }

    @objc private func toggleOpenAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't change Open at Login"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Low Power Mode can only be changed by root; see `LowPowerMode` for how the password prompt is avoided.
    @objc private func toggleLowPowerMode(_ sender: NSMenuItem) {
        let s = monitor.state
        Task { @MainActor in
            await LowPowerMode.set(!s.lowPowerMode, onExternalPower: s.isOnExternalPower)
            monitor.refresh()
        }
    }

    @objc private func removeLowPowerModePermission() {
        Task { @MainActor in await LowPowerMode.removeRule() }
    }

    @objc private func activateApp(_ sender: NSMenuItem) {
        (sender.representedObject as? NSRunningApplication)?.activate()
    }

    @objc private func openBatterySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }

    @objc private func openMenuBarSettings() {
        let alert = NSAlert()
        alert.messageText = "Hide the macOS 27 battery icon"
        alert.informativeText = "In the settings window that opens, find Battery and turn off “Show in Menu Bar”. Classic Battery replaces it, including its menu.\n\nTip: hold ⌘ and drag the classic battery icon to where the old one sat."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension")!)
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
