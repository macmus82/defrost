import Foundation

public enum Severity: Int, Comparable, Codable, Sendable {
    case ok, tip, warning, critical
    public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
}

public struct ProcInfo: Identifiable, Hashable, Sendable {
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    public var cpuSeconds: Double
    public var rssMB: Double
    /// As `ps` shows it. A program can change this, so safety checks use `exec` as well.
    public var path: String
    /// The program file macOS says is running, when known.
    public var exec: String?
    /// Percent of one core over the last sampling interval.
    public var cpu: Double = 0
    /// The app this process was started from, when it isn't obvious from its own name.
    public var origin: String?
    /// The process macOS holds responsible for this one: for a web page helper, the browser.
    public var responsible: Int32?
    /// Running totals macOS keeps per process, known for this user's own processes only.
    public var totals: Totals?
    /// Percent of the graphics chip over the last interval.
    public var gpu: Double = 0
    /// CPU of helpers that started and ended between two looks, so no list ever showed them.
    public var hiddenCPU: Double = 0
    public var diskMBs: Double = 0
    public var wakeups: Double = 0
    /// Part of `memMB` that macOS has squeezed or moved to disk. Only looked up for processes where it matters.
    public var compressedMB: Double?
    /// Memory including what is compressed, swapped out or on the graphics chip. Falls back to `rssMB`.
    public var memMB: Double { totals?.footprintMB ?? rssMB }

    public struct Totals: Hashable, Sendable {
        public var footprintMB = 0.0, childSeconds = 0.0, diskMB = 0.0, wakeups = 0.0, gpuSeconds = 0.0
        public init(footprintMB: Double = 0, childSeconds: Double = 0, diskMB: Double = 0, wakeups: Double = 0, gpuSeconds: Double = 0) {
            self.footprintMB = footprintMB; self.childSeconds = childSeconds; self.diskMB = diskMB; self.wakeups = wakeups; self.gpuSeconds = gpuSeconds
        }
    }

    public var id: Int32 { pid }
    public var name: String { Self.last(path) }
    public var realPath: String { exec ?? path }
    public var realName: String { Self.last(realPath) }
    private static func last(_ s: String) -> String { s.split(separator: "/").last.map(String.init) ?? s }

    public init(pid: Int32, ppid: Int32, uid: UInt32, cpuSeconds: Double, rssMB: Double, path: String, cpu: Double = 0, origin: String? = nil) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.cpuSeconds = cpuSeconds
        self.rssMB = rssMB; self.path = path; self.cpu = cpu; self.origin = origin
    }

    /// Name of the outermost .app bundle in the path, if any.
    public var appName: String? {
        for part in realPath.split(separator: "/") where part.hasSuffix(".app") { return String(part.dropLast(4)) }
        return nil
    }
}

public struct StageSwitch: Codable, Hashable, Sendable {
    public var date: Date
    public var ms: Int
    public init(date: Date, ms: Int) { self.date = date; self.ms = ms }
}

/// What the system log said between two moments.
public struct LogSlice: Sendable {
    public var from: Date
    public var to: Date
    /// False when the log couldn't be read in time, so zero counts mean "unknown", not "fine".
    public var complete: Bool
    public var fences = 0
    public var pings = 0
    public var gpuHangs = 0
    public var overloads = 0
    public var overloadApps: [String: Int] = [:]
    public var pingPids: [Int32: Int] = [:]
    /// Apps with a Dock icon that kept failing to answer, by app id. Filled in by whoever knows the apps; see `keepVisible`.
    public var stuckApps: [String: Int] = [:]
    public var switches: [StageSwitch] = []

    public init(from: Date, to: Date, complete: Bool = true) { self.from = from; self.to = to; self.complete = complete }

    /// macOS also asks invisible helpers of its own, and those often don't answer although nothing is wrong. On one Mac that
    /// was behind 9 of 10 reported stalls. So only apps you can see count, and only when they missed three questions a minute.
    public mutating func keepVisible(_ app: (Int32) -> String?) {
        var by: [String: Int] = [:]
        for (pid, n) in pingPids { if let a = app(pid) { by[a] = max(by[a] ?? 0, n) } }
        stuckApps = by.filter { perMinute($0.value) >= 3 }
    }

    public var minutes: Double { max(to.timeIntervalSince(from) / 60, 1.0 / 60) }
    public func perMinute(_ n: Int) -> Double { Double(n) / max(minutes, 1) }
}

/// One look at the whole machine.
public struct Reading: Sendable {
    public var date: Date
    public var cores = 1
    public var load1 = 0.0
    public var cpu = 0.0
    public var memFree = 100.0
    /// 1 normal, 2 warning, 4 critical (macOS's own scale).
    public var memPressure = 1
    public var swapMB = 0.0
    public var gpu = 0.0
    public var windowServer = 0.0
    public var windowManager = 0.0
    public var coreaudiod = 0.0
    /// nil when the process isn't running.
    public var arkaudiod: Double?
    public var spawnsPerMinute = 0.0
    /// ProcessInfo.ThermalState raw value: 0 nominal, 1 fair, 2 serious, 3 critical.
    public var thermal = 0
    public var windows = 0
    public var windowProbeMs = 0.0
    public var ramMB = 16_384.0
    public var diskFreeGB: Double?
    public var diskTotalGB = 0.0
    public init(date: Date) { self.date = date }
}

public enum Fix: Hashable, Codable, Sendable {
    case restartArk, restartCoreAudio, restartAllAudio, restartSoundSource
    case restartWindowManager, restartDock, restartScreenshots
    case calmHeavyJobs
    case openAtLogin
    /// Slow whenever it isn't in front, from now on.
    case keepSlow(key: String, name: String)
    case showLoginItems
    /// Turns a background job off and keeps it off.
    case turnOffJob(label: String, name: String)
    case restartApp(key: String, name: String), slowApp(key: String, name: String)
    case setRate48(uid: String, name: String)
    case showApps, showProcesses, showAudio, showStage, showDisplays, showStorage, showCaches, showWeek, showSpeed, showTabs, showDisk
    /// Asks an app to quit; asks a leftover helper to stop; closes windows you haven't used for days.
    case quitApp(key: String, name: String), stopLeftover(key: String, name: String), closeWindows(key: String, name: String)
}

public struct Issue: Identifiable, Hashable, Sendable {
    public var id: String
    public var severity: Severity
    public var title: String
    public var detail: String
    public var fixes: [Fix]
    public var since: Date
    /// The app it's about, when there is one.
    public var app: String?
    public init(id: String, severity: Severity, title: String, detail: String, fixes: [Fix], since: Date, app: String? = nil) {
        self.app = app; self.id = id; self.severity = severity; self.title = title; self.detail = detail; self.fixes = fixes; self.since = since
    }
}
