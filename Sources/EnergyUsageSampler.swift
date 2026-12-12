import AppKit
import Darwin

/// Approximates the battery menu's "Using Significant Energy" list.
///
/// macOS's own list comes from private power-logging data. This samples each process's CPU time
/// every 15 s, attributes helpers to the app that owns them, and reports apps that averaged
/// at least 15 % of a CPU core over the last two minutes.
@MainActor
final class EnergyUsageSampler {
    struct Entry {
        let app: NSRunningApplication
        let cpu: Double
    }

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

    /// Apps over the threshold, heaviest first.
    func significantApps(limit: Int = 6) -> [Entry] {
        guard !samples.isEmpty else { return [] }
        var total: [String: Double] = [:]
        for s in samples { for (key, value) in s.usage { total[key, default: 0] += value } }
        let n = Double(samples.count)
        let me = getpid()
        var result: [Entry] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me {
            guard let key = app.bundleURL?.lastPathComponent, let sum = total[key] else { continue }
            let average = sum / n
            if average >= threshold { result.append(Entry(app: app, cpu: average)) }
        }
        return Array(result.sorted { $0.cpu > $1.cpu }.prefix(limit))
    }

    /// `--demo-apps`: the first few open apps, to see the list without waiting for real usage.
    static func demoEntries(limit: Int = 3) -> [Entry] {
        let me = getpid()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me }
            .prefix(limit)
            .map { Entry(app: $0, cpu: 0) }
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
