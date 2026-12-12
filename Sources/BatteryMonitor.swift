import AppKit
import IOKit.ps
import notify

/// A snapshot of the power situation, read from IOKit the same way Control Center does.
struct BatteryState: Equatable {
    var hasBattery = false
    var isPresent = true
    var currentCapacity = 0
    var maxCapacity = 100
    var isCharging = false
    var isCharged = false
    /// The Mac is running from a power adapter (or UPS).
    var isOnExternalPower = false
    var isUPS = false
    var lowPowerMode = false
    /// `IOPSGetBatteryWarningLevel()`; Early (2) and Final (3) are "low battery".
    var warningLevel: UInt32 = 1
    /// Minutes; nil while macOS is still calculating.
    var timeToEmpty: Int?
    var timeToFull: Int?
    var healthCondition: String?
    var optimizedChargingEngaged = false

    var fraction: Double {
        guard maxCapacity > 0 else { return 0 }
        return min(max(Double(currentCapacity) / Double(maxCapacity), 0), 1)
    }

    var percent: Int { Int((fraction * 100).rounded()) }

    /// Per IOKit's IOPowerSources.h, macOS shows the battery in red from the Early warning onward
    /// (no more than ~20 minutes of runtime left). The warning level is always None on external power.
    var isLowBattery: Bool { !isOnExternalPower && warningLevel != kIOPSLowBatteryWarningNone.rawValue }

    var isFullyCharged: Bool { isOnExternalPower && !isCharging && (isCharged || percent >= 100) }

    /// The battery has failed and can't be used.
    var hasFailed: Bool { healthCondition == "Permanent Battery Failure" }

    var needsService: Bool {
        guard let c = healthCondition else { return false }
        return c == "Check Battery" || c == "Permanent Battery Failure" || c.localizedCaseInsensitiveContains("service")
    }

    var percentString: String {
        NumberFormatter.localizedString(from: NSNumber(value: Double(percent) / 100), number: .percent)
    }
}

extension GlyphState {
    init(_ s: BatteryState, showPercentage: Bool) {
        self.init()
        level = Double(s.percent) / 100
        if !s.hasBattery || !s.isPresent {
            accessory = .missing
        } else if s.hasFailed {
            accessory = .alert
        } else if s.isOnExternalPower {
            accessory = s.isCharging ? .bolt : .plug
        } else {
            accessory = .none
        }
        // Low Power Mode yellow wins over low-battery red, as in Apple's own BatteryUIKit.
        if s.lowPowerMode {
            tint = .lowPowerMode
        } else if s.isLowBattery {
            tint = .lowBattery
        } else {
            tint = .primary
        }
        if showPercentage && s.hasBattery && s.isPresent && !s.hasFailed {
            percentText = s.percentString
        }
    }
}

/// Watches IOKit power-source notifications, the low-battery warning, and Low Power Mode.
@MainActor
final class BatteryMonitor {
    var onChange: ((BatteryState) -> Void)?
    private(set) var state = BatteryState()

    private var runLoopSource: CFRunLoopSource?
    private var notifyTokens: [Int32] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?

    func start() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue() {
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        for key in ["com.apple.system.powersources.lowbattery",
                    "com.apple.system.powersources.percent",
                    "com.apple.system.powersources.source",
                    "com.apple.system.powermanagement.lowpowermode"] {
            var token: Int32 = 0
            let status = notify_register_dispatch(key, &token, DispatchQueue.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            if status == UInt32(NOTIFY_STATUS_OK) { notifyTokens.append(token) }
        }

        observe(NotificationCenter.default, Notification.Name.NSProcessInfoPowerStateDidChange)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)

        // Safety net (time estimates, missed notifications).
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        refresh()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        observers.append((center, token))
    }

    func refresh() {
        let new = Self.read()
        if new != state {
            state = new
            onChange?(new)
        }
    }

    static func read() -> BatteryState {
        var s = BatteryState()
        s.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        s.warningLevel = IOPSGetBatteryWarningLevel().rawValue

        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return s }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        s.isOnExternalPower = providing == kIOPSACPowerValue || providing == "UPS Power"
        s.isUPS = providing == "UPS Power"

        guard let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return s }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            s.hasBattery = true
            s.isPresent = (d[kIOPSIsPresentKey] as? Bool) ?? true
            s.currentCapacity = (d[kIOPSCurrentCapacityKey] as? Int) ?? 0
            s.maxCapacity = (d[kIOPSMaxCapacityKey] as? Int) ?? 100
            s.isCharging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            s.isCharged = (d[kIOPSIsChargedKey] as? Bool) ?? false
            if let state = d[kIOPSPowerSourceStateKey] as? String {
                s.isOnExternalPower = state == kIOPSACPowerValue
            }
            if let empty = d[kIOPSTimeToEmptyKey] as? Int, empty > 0 { s.timeToEmpty = empty }
            if let full = d[kIOPSTimeToFullChargeKey] as? Int, full > 0 { s.timeToFull = full }
            s.healthCondition = d[kIOPSBatteryHealthConditionKey] as? String
            s.optimizedChargingEngaged = ((d["Optimized Battery Charging Engaged"] as? Int) ?? 0) != 0
            if let lpm = d["LPM Active"] as? Bool, lpm { s.lowPowerMode = true }
            break
        }
        return s
    }
}

extension BatteryState {
    /// A made-up state for previewing the icon without touching the battery, e.g. `--demo low:8`
    /// or `--demo lowpower+charging:30`. Kinds: battery, charging, plugged, low, lowpower, failed, none.
    static func demo(_ spec: String) -> BatteryState? {
        let parts = spec.lowercased().split(separator: ":", maxSplits: 1)
        let kinds = Set((parts.first ?? "").split(separator: "+").map(String.init))
        let known: Set<String> = ["battery", "charging", "plugged", "low", "lowpower", "failed", "none"]
        guard !kinds.isEmpty, kinds.isSubset(of: known) else { return nil }

        var s = BatteryState()
        s.hasBattery = !kinds.contains("none")
        s.currentCapacity = min(max(parts.count > 1 ? Int(parts[1]) ?? 64 : (kinds.contains("low") ? 8 : 64), 0), 100)
        if kinds.contains("charging") {
            s.isOnExternalPower = true
            s.isCharging = s.currentCapacity < 100
            s.timeToFull = 95
        }
        if kinds.contains("plugged") {
            s.isOnExternalPower = true
            s.isCharged = s.currentCapacity >= 100
        }
        if kinds.contains("low") {
            s.warningLevel = kIOPSLowBatteryWarningEarly.rawValue
            s.timeToEmpty = 18
        }
        s.lowPowerMode = kinds.contains("lowpower")
        if kinds.contains("failed") { s.healthCondition = "Permanent Battery Failure" }
        return s
    }
}
