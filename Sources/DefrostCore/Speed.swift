import Foundation

// MARK: Before an overload

/// Sees an overload coming. The load average is a slow echo of how much is waiting: after a jump it needs a minute or more to
/// show it. How fast it moves gives away where it's heading, so the jump is visible after two looks.
public struct DemandTracker: Sendable {
    private var anchor: (at: Date, load: Double)?
    private var high = 0, low = 0
    /// Too much is waiting right now, whatever the average still says. Stays true until it has clearly eased.
    public private(set) var ahead = false
    /// What the load average is heading for.
    public private(set) var demand = 0.0
    public init() {}

    public mutating func take(load: Double, at now: Date, cores: Int, limit: Double = Limits().loadPerCoreWarning) {
        guard let a = anchor, now > a.at, now.timeIntervalSince(a.at) <= 120 else { anchor = (now, load); high = 0; low = 0; ahead = false; demand = load; return }
        let dt = now.timeIntervalSince(a.at)
        guard dt >= 9.5 else { return }   // macOS updates the average every 5 s, so closer looks say little
        anchor = (now, load)
        let k = exp(-dt / 60)
        demand = max(0, (load - a.load * k) / (1 - k))
        let per = demand / Double(max(cores, 1))
        high = per >= limit ? high + 1 : 0
        low = per < limit / 2 ? low + 1 : 0
        if high >= 2 { ahead = true } else if low >= 2 { ahead = false }
    }
}

/// Finds the app whose memory is growing fastest over the last ten minutes.
public struct MemoryRush: Sendable {
    public struct Grower: Sendable, Equatable { public var app: String, name: String; public var grewMB: Double; public var minutes: Int }
    private var looks: [(at: Date, mem: [String: Double])] = []
    public init() {}

    public mutating func take(_ apps: [AppUsage], at now: Date) -> Grower? {
        if let l = looks.last, now.timeIntervalSince(l.at) > 120 || now < l.at { looks = [] }
        if looks.last.map({ now.timeIntervalSince($0.at) >= 28 }) ?? true { looks.append((now, Dictionary(apps.map { ($0.id, $0.memMB) }, uniquingKeysWith: +))) }
        looks.removeAll { now.timeIntervalSince($0.at) > 600 }
        guard let first = looks.first, now.timeIntervalSince(first.at) >= 60 else { return nil }
        // An app that wasn't there before has just been opened, and then filling up is what it does.
        let best = apps.compactMap { a in first.mem[a.id].map { (a, a.memMB - $0) } }.max { ($0.1, $1.0.id) < ($1.1, $0.0.id) }
        guard let (a, grew) = best, grew >= 1024 else { return nil }
        return Grower(app: a.id, name: a.name, grewMB: grew, minutes: max(1, Int(now.timeIntervalSince(first.at) / 60)))
    }
}

// MARK: What's normal for each app

/// What each app usually takes on this Mac, learned from the past week. Judging an app by its own past needs no list of known offenders.
public struct Habits: Sendable {
    public struct Usual: Sendable, Equatable { public var cpu: Double, mem: Double }
    public struct Climb: Sendable, Equatable { public var from: Double, to: Double; public var hours: Int }
    public private(set) var usual: [String: Usual] = [:]
    /// Apps whose memory has kept growing for hours.
    public private(set) var climbs: [String: Climb] = [:]
    public private(set) var days = 0
    /// Fewer days than this say too little about what's normal.
    public static let enoughDays = 3
    public init() {}

    public init(_ all: [AppMinute], now: Date) {
        struct Block { var cpu = 0.0, mem = 0.0 }
        var minutes: [Int: Int] = [:], by: [String: [Int: Block]] = [:], hours: [String: [Int: [Double]]] = [:]
        for m in all {
            let t = m.date.timeIntervalSince1970, b = Int(t / 600), h = Int(t / 3600), recent = now.timeIntervalSince(m.date) < 3600
            if !recent { minutes[b, default: 0] += 1 }
            for r in m.rows {
                if r.mem >= 256 { hours[r.key, default: [:]][h, default: []].append(r.mem) }
                guard !recent else { continue }
                var x = by[r.key, default: [:]][b] ?? Block()
                x.cpu += r.cpu; x.mem = max(x.mem, r.mem); by[r.key, default: [:]][b] = x
            }
        }
        days = Set(minutes.keys.map { $0 / 144 }).count
        func high(_ v: [Double]) -> Double { let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * 0.95))] }
        for (k, blocks) in by {
            let full = blocks.filter { (minutes[$0.key] ?? 0) >= 5 }
            guard full.count >= 30, Set(full.keys.map { $0 / 144 }).count >= Self.enoughDays else { continue }
            usual[k] = Usual(cpu: high(full.map { $0.value.cpu / Double(minutes[$0.key]!) }), mem: high(full.map(\.value.mem)))
        }
        for (k, h) in hours { if let c = Self.climb(h.mapValues { $0.sorted()[$0.count / 2] }, lastHour: Int(now.timeIntervalSince1970 / 3600)) { climbs[k] = c } }
    }

    /// Steady growth over at least six hours that is still going on. A restart or a big drop starts the count again.
    static func climb(_ hours: [Int: Double], lastHour: Int) -> Climb? {
        let all = hours.sorted { $0.key < $1.key }
        guard let end = all.last, lastHour - end.key <= 1 else { return nil }
        var run = [end]
        for p in all.dropLast().reversed() {
            guard let l = run.last, l.key - p.key <= 12, p.value <= l.value * 1.15 else { break }
            run.append(p)
        }
        run.reverse()
        guard run.count >= 6 else { return nil }
        let first = run[0].value, grew = end.value - first
        let steps = (0...4).map { run[(run.count - 1) * $0 / 4].value }
        guard grew >= 1024, grew >= first * 0.5, zip(steps, steps.dropFirst()).allSatisfy({ $1 - $0 >= grew * 0.08 }) else { return nil }
        return Climb(from: first, to: end.value, hours: end.key - run[0].key)
    }

    /// In words, when an app takes at least three times the CPU or two and a half times the memory it hardly ever goes above.
    public func unusual(_ a: AppUsage, recentCPU: Double?) -> String? {
        guard a.kind == .app || a.kind == .agent, let u = usual[a.id] else { return nil }
        if let c = recentCPU, c >= 60, c >= 3 * max(u.cpu, 10) { return "Using \(Int(c))% CPU for 10 minutes. It normally stays under \(Self.above(u.cpu, 5))%." }
        if a.memMB >= 2048, a.memMB >= 2.5 * u.mem { return "Holding \(CulpritEngine.gb(a.memMB)) of memory. It normally stays under \(CulpritEngine.gb(max(u.mem, 100)))." }
        return nil
    }
    private static func above(_ v: Double, _ step: Double) -> Int { Int((v / step).rounded(.down) * step + step) }
}

// MARK: What you no longer use

/// When each app and window was last in front. Holds ids and times only, never titles.
public struct UsageLog: Codable, Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        public var app: String; public var last: Date
        public init(app: String, last: Date) { self.app = app; self.last = last }
    }
    /// Watching without a break since then.
    public var since: Date
    public var saved: Date
    public var apps: [String: Date] = [:]
    public var windows: [UInt32: Window] = [:]
    public static let idleDays = 3.0

    public init(since: Date) { self.since = since; saved = since }

    /// What happened while nobody was watching is unknown, so after a longer break the count starts again.
    public static func resume(_ old: UsageLog?, now: Date) -> UsageLog {
        guard let old, now.timeIntervalSince(old.saved) < 3600, old.saved <= now else { return UsageLog(since: now) }
        return old
    }

    /// `alive` are all windows that exist now; an empty set means it's unknown.
    public mutating func note(front app: String?, window: UInt32?, alive: Set<UInt32>, at now: Date) {
        saved = now
        guard let app else { return }
        apps[app] = now
        // A window counts from the first time you used it. Many apps keep invisible ones, and those never come to the front.
        if let window { windows[window] = Window(app: app, last: now) }
        if !alive.isEmpty { windows = windows.filter { alive.contains($0.key) } }
    }

    public mutating func forgetApps(notIn running: Set<String>) { apps = apps.filter { running.contains($0.key) } }

    /// Days since an app was last used, counting from its launch when that was later.
    public func idleDays(_ app: String, launched: Date?, now: Date) -> Double {
        now.timeIntervalSince(max(apps[app] ?? since, launched ?? since)) / 86400
    }

    public func oldWindows(now: Date) -> [String: [UInt32]] {
        Dictionary(grouping: windows.filter { now.timeIntervalSince($0.value.last) >= Self.idleDays * 86400 }, by: \.value.app).mapValues { $0.map(\.key).sorted() }
    }
}

// MARK: What was left behind

/// Helpers that kept running after their app was closed or deleted.
public struct Leftover: Identifiable, Sendable, Equatable {
    public var id: String, name: String
    public var pids: [Int32]
    public var memMB: Double
    /// Its files are no longer on the disk.
    public var deleted: Bool

    /// Widgets, extensions and login helpers run without their app on purpose.
    static let meantToStay = [".appex/", ".xpc/", "/LoginItems/", "/LaunchAgents/", "/LaunchDaemons/", "/LaunchServices/"]

    /// `managed` are processes that launchd started and looks after. `old` says whether a process has been running for a while.
    public static func find(_ table: [Int32: ProcInfo], managed: Set<Int32>, myUID: UInt32, myPID: Int32, old: (Int32) -> Bool, exists: (String) -> Bool) -> [Leftover] {
        var mains: Set<String> = []
        for p in table.values { if let b = AppGrouper.bundle(p.realPath), p.realPath.hasPrefix(b + "/Contents/MacOS/") { mains.insert(b) } }
        var out: [String: Leftover] = [:], roots: [Int32: String] = [:]
        for p in table.values where p.ppid == 1 && !managed.contains(p.pid) && p.exec != nil && Policy.canTouch(p, myUID: myUID, myPID: myPID) {
            let path = p.realPath
            guard path.hasPrefix("/"), !AppGrouper.isApple(path), let b = AppGrouper.bundle(path), !meantToStay.contains(where: path.contains), old(p.pid) else { continue }
            let gone = !exists(path)
            guard gone || !mains.contains(b) else { continue }
            roots[p.pid] = b
            var l = out[b] ?? Leftover(id: b, name: String((b.split(separator: "/").last ?? "").dropLast(4)), pids: [], memMB: 0, deleted: false)
            l.pids.append(p.pid); l.memMB += p.memMB; l.deleted = l.deleted || gone; out[b] = l
        }
        // Their own helpers go with them.
        for p in table.values { if let b = roots[p.ppid], AppGrouper.bundle(p.realPath) == b { out[b]!.pids.append(p.pid); out[b]!.memMB += p.memMB } }
        return out.values.map { l in var l = l; l.pids.sort(); return l }.sorted { ($0.memMB, $1.id) > ($1.memMB, $0.id) }
    }
}

// MARK: What starts with the Mac

public struct StartupItem: Identifiable, Sendable, Equatable {
    public var id: String, name: String
    /// Average percent of one core since it started, counting everything it started.
    public var cpu: Double, memMB: Double
    /// Set for a background job, which can be switched off here. Apps are changed in System Settings.
    public var job: String?
    public init(id: String, name: String, cpu: Double, memMB: Double, job: String?) { self.id = id; self.name = name; self.cpu = cpu; self.memMB = memMB; self.job = job }
    /// One percent of a core all day long weighs about as much as 200 MB.
    public var weight: Double { cpu + memMB / 200 }
    public var heavy: Bool { cpu >= 3 || memMB >= 500 }
    public var cost: String { "\(cpu < 0.1 ? "Hardly any CPU" : String(format: "%.1f%% of a core on average", cpu)), \(CulpritEngine.gb(memMB))" }

    /// CPU and memory of some processes and all they started.
    public static func cost(of pids: [Int32], in table: [Int32: ProcInfo], age: (Int32) -> Double?) -> (cpu: Double, memMB: Double) {
        var kids: [Int32: [Int32]] = [:]
        for p in table.values { kids[p.ppid, default: []].append(p.pid) }
        var todo = pids, seen: Set<Int32> = [], seconds = 0.0, mem = 0.0
        while let p = todo.popLast() { if seen.insert(p).inserted, let i = table[p] { seconds += i.cpuSeconds + (i.totals?.childSeconds ?? 0); mem += i.memMB; todo += kids[p] ?? [] } }
        let t = pids.compactMap(age).max() ?? 0
        return (t >= 60 ? seconds / t * 100 : 0, mem)
    }
}
