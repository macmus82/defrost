import Foundation

public enum AppKind: String, Codable, Sendable {
    /// Something with windows, a background helper, a part of macOS, or a command-line program.
    case app, agent, macOS, tool
}

/// Everything one app costs right now, with all its helper processes added up.
public struct AppUsage: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: AppKind
    public var bundlePath: String?
    /// The app that started it, for command-line programs.
    public var origin: String?
    public var pids: [Int32] = []
    public var cpu = 0.0, hiddenCPU = 0.0, gpu = 0.0, memMB = 0.0, residentMB = 0.0, diskMBs = 0.0, wakeups = 0.0
    public var compressedMB = 0.0
    public var windows = 0
    /// How many times the app itself is running, not counting its helpers.
    public var copies = 1
    public var hung = false
    public var front = false
    public var intel = false
    public var jobs: [String] = []
    public init(id: String, name: String, kind: AppKind, bundlePath: String? = nil, origin: String? = nil) {
        self.id = id; self.name = name; self.kind = kind; self.bundlePath = bundlePath; self.origin = origin
    }
    public var allCPU: Double { cpu + hiddenCPU }
    /// An estimate of the memory chips it really occupies. macOS compresses memory that isn't being used, typically to
    /// about a third, so an app can hold 18 GB on paper while most of it is squeezed away.
    public var realMB: Double { memMB - compressedMB * 2 / 3 }
    /// What's neither in ordinary memory nor compressed is memory the graphics chip uses.
    public var graphicsMB: Double { max(0, memMB - residentMB - compressedMB) }

    /// 0 to 100: how much of this Mac the app takes. Half of all cores, all of the graphics chip or two thirds of the
    /// memory is 100 on its own; smaller amounts of several things add up.
    public func impact(cores: Int, ramMB: Double) -> Double {
        let sum = allCPU / (Double(max(cores, 1)) * 100) * 2 + gpu / 100 + realMB / max(ramMB, 1) * 1.5 + diskMBs / 400 + wakeups / 8000 + (hung ? 0.6 : 0)
        return min(100, sum * 100)
    }
}

public enum Weight: Int, Comparable, Sendable {
    case none, light, medium, heavy
    public static func < (a: Weight, b: Weight) -> Bool { a.rawValue < b.rawValue }
    public init(impact: Double) { self = impact >= 40 ? .heavy : impact >= 12 ? .medium : impact >= 3 ? .light : .none }
}

public enum AppGrouper {
    /// The outermost app bundle in a path: ".../Chrome.app/.../Helper.app/..." belongs to Chrome.
    public static func bundle(_ path: String) -> String? {
        var at = path.startIndex
        while let r = path.range(of: ".app/", range: at..<path.endIndex) {
            let b = String(path[..<path.index(before: r.upperBound)])
            if b.split(separator: "/").last != ".app" { return b }
            at = r.upperBound
        }
        return nil
    }

    static func isApple(_ path: String) -> Bool {
        path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/") || path.hasPrefix("/sbin/") || path.hasPrefix("/Library/Apple/")
    }

    /// Safari and other apps that ship with macOS live under /System, but to you they're apps.
    private static func isShippedApp(_ bundle: String) -> Bool { !isApple(bundle) || bundle.contains("/Applications/") }

    static func identity(of p: ProcInfo, in table: [Int32: ProcInfo], safari: String?) -> AppUsage {
        func app(_ b: String) -> AppUsage {
            let name = String((b.split(separator: "/").last ?? "").dropLast(4))
            return AppUsage(id: b, name: name, kind: isShippedApp(b) ? .agent : .macOS, bundlePath: b)
        }
        if let b = bundle(p.realPath) { return app(b) }
        if isApple(p.realPath) {
            // A macOS helper that works for one app, such as a web page's process, counts towards that app.
            if let r = p.responsible, r != p.pid, let owner = table[r], let b = bundle(owner.realPath), isShippedApp(b) { return app(b) }
            if p.realName.hasPrefix("com.apple.WebKit."), let safari { return app(safari) }
            return AppUsage(id: "macos:\(p.realName)", name: p.realName, kind: .macOS)
        }
        if p.path == "kernel_task" || p.pid == 0 { return AppUsage(id: "macos:kernel_task", name: "kernel_task", kind: .macOS) }
        let from = PS.origin(of: p, in: table)
        return AppUsage(id: "tool:\(p.realName)|\(from ?? "")", name: p.realName, kind: p.ppid == 1 ? .agent : .tool, origin: from)
    }

    /// Adds processes up per app. `regular` holds the bundle paths of apps with a Dock icon.
    public static func group(_ procs: [ProcInfo], regular: Set<String> = [], front: Int32? = nil, hung: Set<Int32> = [], intel: Set<Int32> = [],
                             windows: [Int32: Int] = [:], jobs: [Int32: String] = [:]) -> [AppUsage] {
        let table = Dictionary(procs.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        let safari = procs.lazy.compactMap { bundle($0.realPath) }.first { $0.hasSuffix("/Safari.app") }
        var out: [String: AppUsage] = [:], jobTime: [String: Double] = [:]
        for p in procs where !p.path.hasPrefix("(") {
            let who = identity(of: p, in: table, safari: safari)
            var a = out[who.id] ?? who
            if let b = a.bundlePath, regular.contains(b) { a.kind = .app }
            a.pids.append(p.pid)
            a.cpu += p.cpu; a.hiddenCPU += p.hiddenCPU; a.gpu += p.gpu; a.memMB += p.memMB; a.residentMB += min(p.rssMB, p.memMB); a.compressedMB += min(p.compressedMB ?? 0, p.memMB); a.diskMBs += p.diskMBs; a.wakeups += p.wakeups
            a.windows += windows[p.pid] ?? 0
            if hung.contains(p.pid) { a.hung = true }
            if intel.contains(p.pid) { a.intel = true }
            if p.pid == front { a.front = true }
            if let j = jobs[p.pid], !a.jobs.contains(j) { a.jobs.append(j); jobTime[j] = p.cpuSeconds }
            out[who.id] = a
        }
        return out.values.map { a in
            // The job that has worked the most comes first, because that's the one worth turning off.
            var a = a
            a.jobs.sort { (jobTime[$0] ?? 0, $1) > (jobTime[$1] ?? 0, $0) }
            // Started more than once: the app's own program, running without a parent from the same app.
            guard let b = a.bundlePath, a.pids.count > 1 else { return a }
            let mine = Set(a.pids), main = a.pids.filter { p in table[p].map { $0.realPath.hasPrefix(b + "/Contents/MacOS/") && !mine.contains($0.ppid) } ?? false }
            a.copies = max(1, Dictionary(grouping: main) { table[$0]!.realPath }.values.map(\.count).max() ?? 1)
            return a
        }
    }
}

// MARK: Findings

/// One reason to look at an app, in words.
public struct Finding: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case hung, cpu, bursts, memory, leak, gpu, disk, wakeups, windows, crashes, flagged, intel }
    public var app: String
    public var name: String
    public var kind: Kind
    public var serious: Bool
    public var text: String
    public var since: Date
    public var id: String { app + "#" + kind.rawValue }
    public init(app: String, name: String, kind: Kind, serious: Bool, text: String, since: Date) {
        self.app = app; self.name = name; self.kind = kind; self.serious = serious; self.text = text; self.since = since
    }
    /// The first sentence, for narrow places.
    public var short: String { text.range(of: ". ").map { String(text[..<$0.lowerBound]) } ?? text }
}

/// Watches every app the same way, without knowing any of them, and says which ones cost too much and why.
public struct CulpritEngine: Sendable {
    struct Point: Sendable { var at: Date; var n = 0.0; var cpu = 0.0, hidden = 0.0, gpu = 0.0, disk = 0.0, wakeups = 0.0, mem = 0.0, front = 0.0 }
    private var tracks: [String: [Point]] = [:]
    private var hungSince: [String: Date] = [:]
    private var last: Date?
    public init() {}

    private static let minute = 60.0
    /// Two hours of minutes is enough to tell a leak from an app that just opened something big.
    private static let keep = 120

    public mutating func evaluate(_ apps: [AppUsage], at now: Date, cores: Int, ramMB: Double) -> [Finding] {
        // After sleep the past says nothing about now.
        if let last, now.timeIntervalSince(last) > 180 { tracks = [:]; hungSince = [:] }
        last = now
        var out: [Finding] = [], seen: Set<String> = []
        for a in apps {
            seen.insert(a.id)
            note(a, now)
            out += judge(a, now, cores: cores, ramMB: ramMB)
        }
        for k in tracks.keys where !seen.contains(k) { if let p = tracks[k]?.last, now.timeIntervalSince(p.at) > 300 { tracks[k] = nil } }
        hungSince = hungSince.filter { seen.contains($0.key) }
        return out
    }

    /// Average CPU over the last ten full minutes, or nil when it was in front for most of that time or hasn't been watched that long.
    public func backgroundCPU(_ id: String, at now: Date) -> Double? {
        guard let t = tracks[id] else { return nil }
        let p = t.filter { now.timeIntervalSince($0.at) <= 660 }, n = p.map(\.n).reduce(0, +)
        guard let first = p.first, now.timeIntervalSince(first.at) >= 540, n > 0, p.map(\.front).reduce(0, +) / n < 0.5 else { return nil }
        return p.map { $0.cpu + $0.hidden }.reduce(0, +) / n
    }

    private mutating func note(_ a: AppUsage, _ now: Date) {
        var t = tracks[a.id] ?? []
        if t.isEmpty || now.timeIntervalSince(t[t.count - 1].at) >= Self.minute { t.append(Point(at: now)); if t.count > Self.keep { t.removeFirst(t.count - Self.keep) } }
        let i = t.count - 1
        t[i].n += 1; t[i].cpu += a.cpu; t[i].hidden += a.hiddenCPU; t[i].gpu += a.gpu; t[i].disk += a.diskMBs; t[i].wakeups += a.wakeups
        t[i].mem = a.memMB; t[i].front += a.front ? 1 : 0
        tracks[a.id] = t
        if a.hung { if hungSince[a.id] == nil { hungSince[a.id] = now } } else { hungSince[a.id] = nil }
    }

    private func judge(_ a: AppUsage, _ now: Date, cores: Int, ramMB: Double) -> [Finding] {
        guard let t = tracks[a.id] else { return [] }
        var out: [Finding] = []
        func add(_ k: Finding.Kind, _ serious: Bool, _ text: String, _ since: Date) { out.append(Finding(app: a.id, name: a.name, kind: k, serious: serious, text: text, since: since)) }
        /// How long the average per minute has stayed at or above `limit`, if that's at least `minutes`.
        func held(_ minutes: Double, _ limit: Double, inBackground: Bool = false, _ f: (Point) -> Double) -> (since: Date, average: Double)? {
            var sum = 0.0, n = 0.0, since = now
            for p in t.reversed() {
                guard f(p) / p.n >= limit, !inBackground || p.front / p.n < 0.5 else { break }
                sum += f(p); n += p.n; since = p.at
            }
            return n > 0 && now.timeIntervalSince(since) >= minutes * 60 ? (since, sum / n) : nil
        }
        func span(_ d: Date) -> String {
            let m = Int(now.timeIntervalSince(d) / 60)
            return m >= 120 ? "\(m / 60) hours" : m >= 60 ? "an hour" : "\(max(m, 1)) min"
        }
        let where_ = a.kind == .app ? " in the background" : ""

        if let h = hungSince[a.id], now.timeIntervalSince(h) >= 15 { add(.hung, true, "Not responding for \(now.timeIntervalSince(h) < 90 ? "\(Int(now.timeIntervalSince(h))) seconds" : span(h))", h) }

        let big = Double(cores) * 25   // a quarter of the whole Mac
        if let h = held(3, big, { $0.cpu }) { add(.cpu, true, "Using \(Int(h.average))% CPU, \(Self.cores(h.average)) of \(cores) cores, for \(span(h.since))", h.since) }
        else if a.kind != .tool, let h = held(5, 60, inBackground: true, { $0.cpu }) { add(.cpu, false, "Using \(Int(h.average))% CPU\(where_) for \(span(h.since))", h.since) }
        else if a.kind == .tool, let h = held(10, 90, { $0.cpu }) { add(.cpu, false, "Using \(Int(h.average))% CPU for \(span(h.since))", h.since) }
        if let h = held(3, 60, { $0.hidden }) { add(.bursts, h.average >= big, "Keeps starting short-lived helpers that add up to \(Int(h.average))% CPU", h.since) }

        let share = a.memMB / max(ramMB, 1)
        if share >= 0.125, a.memMB >= 3072 {
            let where_ = a.compressedMB >= a.memMB / 2 ? " macOS has compressed \(Self.gb(a.compressedMB)) of it, so it takes up less than that."
                : a.graphicsMB >= a.memMB / 3 ? " About \(Self.gb(a.graphicsMB)) is graphics memory." : ""
            add(.memory, a.realMB / max(ramMB, 1) >= 0.25, "Holds \(Self.gb(a.memMB)) of memory, \(Int(share * 100))% of this Mac's\(a.copies > 1 ? ", in \(a.copies) copies" : "").\(where_)", t[0].at)
        }
        if let first = t.first(where: { now.timeIntervalSince($0.at) <= 7200 && $0.at > t[0].at.addingTimeInterval(299) }), now.timeIntervalSince(first.at) >= 1800 {
            let grew = a.memMB - first.mem
            // A leak climbs all the way. Something that opened a big file jumps once and stays there.
            let steps = stride(from: 0, through: 4, by: 1).map { i in t.min { abs($0.at.timeIntervalSince(first.at.addingTimeInterval(now.timeIntervalSince(first.at) * Double(i) / 4))) < abs($1.at.timeIntervalSince(first.at.addingTimeInterval(now.timeIntervalSince(first.at) * Double(i) / 4))) }!.mem }
            if grew >= 1024, grew >= first.mem * 0.3, zip(steps, steps.dropFirst()).allSatisfy({ $1 - $0 >= grew * 0.1 }) { add(.leak, false, "Memory grew by \(Self.gb(grew)) in \(span(first.at)) and keeps growing", first.at) }
        }
        if let h = held(5, 35, inBackground: true, { $0.gpu }), a.name != "WindowServer" { add(.gpu, false, "Using \(Int(h.average))% of the graphics chip\(where_) for \(span(h.since))", h.since) }
        if let h = held(3, 40, { $0.disk }) { add(.disk, h.average >= 200, "Reading and writing \(Int(h.average)) MB per second for \(span(h.since))", h.since) }
        if let h = held(5, 1500, { $0.wakeups }) { add(.wakeups, false, "Wakes the processor \(Int(h.average).formatted()) times a second", h.since) }
        if a.windows >= 100, a.kind != .macOS { add(.windows, false, "Has \(a.windows) windows open, counting hidden ones", now) }
        if a.intel, held(3, 25, { $0.cpu }) != nil { add(.intel, false, "Made for Intel Macs, so macOS has to translate it while it runs", now) }
        return out
    }

    static func cores(_ cpu: Double) -> String { let c = cpu / 100; return c < 9.95 ? String(format: "%.1f", c) : "\(Int(c.rounded()))" }
    public static func gb(_ mb: Double) -> String { mb >= 1024 ? String(format: mb >= 10240 ? "%.0f GB" : "%.1f GB", mb / 1024) : "\(Int(mb)) MB" }
}

// MARK: Looking back

/// One minute of the busiest apps, and whether the Mac was slow in it.
public struct AppMinute: Codable, Sendable {
    public struct Row: Codable, Sendable {
        public var key: String, name: String
        public var cpu: Double, mem: Double, gpu: Double, disk: Double
        public init(key: String, name: String, cpu: Double, mem: Double, gpu: Double, disk: Double) { self.key = key; self.name = name; self.cpu = cpu; self.mem = mem; self.gpu = gpu; self.disk = disk }
        private enum CodingKeys: String, CodingKey { case key = "k", name = "n", cpu = "c", mem = "m", gpu = "g", disk = "d" }
    }
    public var date: Date
    public var slow: Bool
    public var rows: [Row]
    public init(date: Date, slow: Bool, rows: [Row]) { self.date = date; self.slow = slow; self.rows = rows }
    private enum CodingKeys: String, CodingKey { case date = "t", slow = "s", rows = "a" }
}

public struct Suspect: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// Average CPU over all slow minutes and all calm ones, counting the minutes it wasn't busy as zero.
    public var slowCPU: Double, calmCPU: Double
    public var coreHours: Double
    public var peakMemMB: Double
    public var minutes: Int
    /// Clearly busier when the Mac was slow. A lead, not proof.
    public var standsOut: Bool
    public init(id: String, name: String, slowCPU: Double, calmCPU: Double, coreHours: Double, peakMemMB: Double, minutes: Int, standsOut: Bool) {
        self.id = id; self.name = name; self.slowCPU = slowCPU; self.calmCPU = calmCPU; self.coreHours = coreHours; self.peakMemMB = peakMemMB; self.minutes = minutes; self.standsOut = standsOut
    }
}

public enum LookBack {
    public static func rank(_ all: [AppMinute]) -> (slow: Int, calm: Int, suspects: [Suspect]) {
        let slow = all.filter(\.slow).count, calm = all.count - slow
        struct Sum { var name = "", s = 0.0, c = 0.0, mem = 0.0, n = 0 }
        var by: [String: Sum] = [:]
        for m in all { for r in m.rows { var x = by[r.key] ?? Sum(); x.name = r.name; if m.slow { x.s += r.cpu } else { x.c += r.cpu }; x.mem = max(x.mem, r.mem); x.n += 1; by[r.key] = x } }
        let out = by.map { k, x -> Suspect in
            let s = slow > 0 ? x.s / Double(slow) : 0, c = calm > 0 ? x.c / Double(calm) : 0
            return Suspect(id: k, name: x.name, slowCPU: s, calmCPU: c, coreHours: (x.s + x.c) / 6000, peakMemMB: x.mem, minutes: x.n,
                           standsOut: slow >= 10 && calm >= 10 && s >= 2 * c && s - c >= 15)
        }
        return (slow, calm, out.sorted { ($0.standsOut ? 1 : 0, max($0.slowCPU - $0.calmCPU, 0) + $0.coreHours, $1.name) > ($1.standsOut ? 1 : 0, max($1.slowCPU - $1.calmCPU, 0) + $1.coreHours, $0.name) })
    }

    /// The same definition of "slow" everywhere: too much queued, screens missing frames, or memory running out.
    public static func isSlow(loadPerCore: Double, fencesPerMinute: Double, stuckApps: Int = 0, memPressure: Int) -> Bool {
        loadPerCore >= 2.5 || fencesPerMinute >= 4 || stuckApps > 0 || memPressure >= 2
    }
}
