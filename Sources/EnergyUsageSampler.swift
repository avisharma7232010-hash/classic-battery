import AppKit
import Darwin

/// The battery menu's "Using Significant Energy" list.
///
/// Control Center gets its list from `systemstats_get_top_coalitions` in libsystemstats: the top 5
/// apps by Energy Impact (the measure in Activity Monitor's Energy tab, with helpers counted
/// toward their app) over the last 120 s, keeping those that averaged at least 500 a second.
/// This asks for the same list with the same numbers, so the two menus agree.
///
/// The function is private, so it's looked up at run time. If a later macOS removes it, this falls
/// back to an estimate: apps that averaged at least 15 % of a CPU core over the last two minutes.
@MainActor
final class EnergyUsageSampler {
    struct Entry {
        let name: String
        let icon: NSImage
        /// Nil when the app has quit since: macOS still lists it for the rest of the window.
        let app: NSRunningApplication?
    }

    /// One app in systemstats' answer: its bundle ID, and the app responsible for it if different.
    private struct Coalition: Equatable {
        let bundleID: String
        let responsibleBundleID: String
        let displayName: String
    }

    // Control Center's arguments.
    private static let reportSeconds = 120
    private static let maxApps: Int32 = 5
    private static let minimumImpactPerSecond = 500.0

    private typealias TopCoalitionsFn = @convention(c) (UInt64, Int32, Double) -> Unmanaged<NSDictionary>?
    private static let topCoalitions: TopCoalitionsFn? = {
        guard let lib = dlopen("/usr/lib/libsystemstats.dylib", RTLD_NOW),
              let sym = dlsym(lib, "systemstats_get_top_coalitions") else { return nil }
        return unsafeBitCast(sym, to: TopCoalitionsFn.self)
    }()

    private let queue = DispatchQueue(label: "ClassicBattery.energy", qos: .utility)
    private var coalitions: [Coalition] = []
    private var querying = false
    private var timer: Timer?
    private let fallback = CPUSampler()

    func start() {
        guard Self.topCoalitions != nil else {
            fallback.start()
            return
        }
        refresh()
        // Keeps the list fresh for when the menu opens; `refresh` is called again then.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Runs on the main thread when the list changes, so an open menu can update.
    var onChange: (() -> Void)?

    /// Asks systemstats again. The call takes ~50 ms, so it runs off the main thread.
    func refresh() {
        guard let fn = Self.topCoalitions, !querying else { return }
        querying = true
        let seconds = Self.reportSeconds, count = Self.maxApps
        let minimumImpact = Double(seconds) * Self.minimumImpactPerSecond   // 60,000 over the 120 s
        queue.async {
            let list = autoreleasepool {
                Self.parse(fn(UInt64(seconds), count, minimumImpact)?.takeUnretainedValue())
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.querying = false
                    guard list != self.coalitions else { return }
                    self.coalitions = list
                    self.onChange?()
                }
            }
        }
    }

    /// Apps over the threshold, heaviest first.
    func significantApps() -> [Entry] {
        guard Self.topCoalitions != nil else { return fallback.significantApps(limit: Int(Self.maxApps)) }
        return coalitions.compactMap { c in
            // Like Control Center, skip what isn't an app (WindowServer, daemons).
            for id in [c.bundleID, c.responsibleBundleID] where !id.isEmpty {
                if let entry = Self.entry(bundleID: id, displayName: c.displayName) { return entry }
            }
            return nil
        }
    }

    /// `--demo-apps`: the first few open apps, to see the list without waiting for real usage.
    static func demoEntries(limit: Int = 3) -> [Entry] {
        let me = getpid()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .prefix(limit)
            .map { entry(for: $0) }
    }

    fileprivate static func entry(for app: NSRunningApplication) -> Entry {
        let name = app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App"
        return Entry(name: name, icon: app.icon ?? NSImage(), app: app)
    }

    private static func entry(bundleID: String, displayName: String) -> Entry? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        if let app = running.first(where: { $0.activationPolicy == .regular }) ?? running.first, app.bundleURL?.pathExtension == "app" {
            let entry = entry(for: app)
            return displayName.isEmpty ? entry : Entry(name: displayName, icon: entry.icon, app: app)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let bundle = Bundle(url: url)   // `object(forInfoDictionaryKey:)` gives the localized name
        let bundleName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? bundle?.object(forInfoDictionaryKey: "CFBundleName")) as? String
        let name = displayName.isEmpty ? bundleName ?? url.deletingPathExtension().lastPathComponent : displayName
        return Entry(name: name, icon: NSWorkspace.shared.icon(forFile: url.path), app: nil)
    }

    nonisolated private static func parse(_ dict: NSDictionary?) -> [Coalition] {
        guard let ids = dict?["bundle_identifiers"] as? [String] else { return [] }
        let responsible = dict?["responsible_bundle_identifiers"] as? [String] ?? []
        let names = dict?["display_names"] as? [String] ?? []
        return ids.indices.map { i in
            Coalition(bundleID: ids[i],
                      responsibleBundleID: i < responsible.count ? responsible[i] : "",
                      displayName: i < names.count ? names[i] : "")
        }
    }
}

/// The fallback estimate: samples each process's CPU time every 15 s, attributes helpers to the
/// app that owns them, and reports apps that averaged at least 15 % of a CPU core over 2 minutes.
@MainActor
private final class CPUSampler {
    private struct Process {
        var startTime: UInt64
        var cpuTicks: UInt64
        var owner: String?
    }

    private let interval: TimeInterval = 15
    private let window: TimeInterval = 120
    private let threshold = 0.15

    private var processes: [pid_t: Process] = [:]
    private var samples: [(date: Date, usage: [String: Double])] = []
    private var lastSample: Date?
    private var timer: Timer?

    private static let ticksToSeconds: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1_000_000_000
    }()

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsiblePID: ResponsibleFn? = {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(sym, to: ResponsibleFn.self)
    }()

    func start() {
        sample()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func significantApps(limit: Int) -> [EnergyUsageSampler.Entry] {
        guard !samples.isEmpty else { return [] }
        var total: [String: Double] = [:]
        for s in samples { for (key, value) in s.usage { total[key, default: 0] += value } }
        let n = Double(samples.count)
        let me = getpid()
        var result: [(app: NSRunningApplication, cpu: Double)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
            guard let key = app.bundleURL?.lastPathComponent, let sum = total[key] else { continue }
            let average = sum / n
            if average >= threshold { result.append((app, average)) }
        }
        return result.sorted { $0.cpu > $1.cpu }.prefix(limit).map { EnergyUsageSampler.entry(for: $0.app) }
    }

    private func sample() {
        let now = Date()
        let elapsed = lastSample.map { now.timeIntervalSince($0) } ?? 0
        lastSample = now

        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBytes { Int(proc_listallpids($0.baseAddress, Int32($0.count))) }
        guard count > 0 else { return }

        var usage: [String: Double] = [:]
        var alive = Set<pid_t>()
        for pid in pids.prefix(min(count, capacity)) where pid > 0 {
            var info = rusage_info_v2()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            guard status == 0 else { continue }
            alive.insert(pid)
            let ticks = info.ri_user_time &+ info.ri_system_time
            if var known = processes[pid], known.startTime == info.ri_proc_start_abstime {
                if elapsed > 0, let owner = known.owner, ticks >= known.cpuTicks {
                    usage[owner, default: 0] += Double(ticks - known.cpuTicks) * Self.ticksToSeconds / elapsed
                }
                known.cpuTicks = ticks
                processes[pid] = known
            } else {
                processes[pid] = Process(startTime: info.ri_proc_start_abstime, cpuTicks: ticks, owner: Self.owningApp(of: pid))
            }
        }
        processes = processes.filter { alive.contains($0.key) }

        if elapsed > 0 { samples.append((now, usage)) }
        samples.removeAll { now.timeIntervalSince($0.date) > window }
    }

    /// "Foo.app" for any process that belongs to Foo.app (helpers, XPC services, web content).
    private static func owningApp(of pid: pid_t) -> String? {
        if let responsible = responsiblePID?(pid), responsible > 0, responsible != pid, let app = appBundleName(of: responsible) {
            return app
        }
        return appBundleName(of: pid)
    }

    private static func appBundleName(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        guard let range = path.range(of: ".app/") else { return nil }
        return (String(path[..<range.lowerBound]) as NSString).lastPathComponent + ".app"
    }
}
