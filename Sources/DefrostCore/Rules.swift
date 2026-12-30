import Foundation

/// Limits for the system-wide rules. They come from two weeks of logs on a 16-core Mac; the comments say what each one is
/// based on. Limits for single apps are in CulpritEngine.
public struct Limits: Sendable {
    public var loadPerCoreWarning = 2.5       // trouble climbs clearly from about load 40 on 16 cores
    public var loadPerCoreCritical = 5.0      // a day that felt frozen sat above this for hours
    public var swapGrowthMB = 2048.0          // within 10 minutes
    public var arkCPU = 50.0                  // 54–93% when stuck; normally 3–8%
    public var arkSeconds = 300.0
    public var coreaudiodCPU = 80.0           // screen stalls were about 20x more common above this
    public var windowServerCPU = 100.0        // median is about 45%
    public var fencesPerMinute = 4.0          // normal is 0.2
    public var overloadsPerMinute = 100.0
    public var slowSwitchMs = 800             // about 1% of switches
    public var backgroundCPU = 80.0           // of one core, for 10 minutes, by something without a window
    public var diskWarningGB = 15.0
    public init() {}
}

public struct RuleEngine: Sendable {
    public var limits: Limits
    private var trueSince: [String: Date] = [:]
    private var lastTrue: [String: Date] = [:]
    private var active: [String: Date] = [:]
    private var swap: [(Date, Double)] = []
    private var sawArk = false
    private var slice: LogSlice?
    private var lastLook: Date?
    private var rush = MemoryRush()

    public init(limits: Limits = Limits()) { self.limits = limits }

    /// True once `condition` has held for `seconds`; stays true until it has been false for 30 s, so a problem
    /// that wobbles around its limit doesn't flicker on and off.
    private mutating func holds(_ id: String, _ condition: Bool, for seconds: Double, now: Date) -> Date? {
        if condition {
            let start = trueSince[id] ?? now
            trueSince[id] = start; lastTrue[id] = now
            if active[id] == nil, now.timeIntervalSince(start) >= seconds { active[id] = start }
        } else {
            if let last = lastTrue[id], now.timeIntervalSince(last) < 30, active[id] != nil { return active[id] }
            trueSince[id] = nil; active[id] = nil
        }
        return active[id]
    }

    public mutating func take(_ s: LogSlice) { slice = s }

    public mutating func evaluate(_ r: Reading, apps: [AppUsage], findings: [Finding] = [], windowOwners: [(String, Int)] = [],
                                  pattern: FreezeHistory.Suspect? = nil, handsOff: (String) -> Bool = { _ in false }, repeaters: Set<String> = []) -> [Issue] {
        let now = r.date
        // After sleep, "high for 5 minutes" has to be earned again.
        if let last = lastLook, now.timeIntervalSince(last) > 120 { trueSince = [:]; lastTrue = [:]; active = [:]; swap = [] }
        lastLook = now
        var out: [Issue] = []
        func add(_ id: String, _ sev: Severity, _ title: String, _ detail: String, _ fixes: [Fix], _ since: Date, app: String? = nil) {
            out.append(Issue(id: id, severity: sev, title: title, detail: detail, fixes: fixes, since: since, app: app))
        }
        let biggest = apps.filter { $0.allCPU >= 30 && $0.name != "kernel_task" }.sorted { $0.allCPU > $1.allCPU }.prefix(3)
            .map { "\($0.name) \(Int($0.allCPU))%" }.joined(separator: ", ")
        let hoarders = apps.filter { $0.realMB >= 1024 && $0.name != "kernel_task" }.sorted { $0.realMB > $1.realMB }.prefix(3)
            .map { "\($0.name) \(CulpritEngine.gb($0.memMB))" }.joined(separator: ", ")
        // Whatever is growing right now is a better lead than whatever is big.
        let grower = rush.take(apps.filter { $0.kind != .macOS }, at: now), fast = grower.flatMap { g in apps.first { $0.id == g.app } }
        let most = (grower.map { " \($0.name) grew by \(gb($0.grewMB)) in \($0.minutes) min." } ?? "") + (hoarders.isEmpty ? "" : " Most is used by \(hoarders).")
        let memoryFixes: [Fix] = (fast.map { $0.bundlePath != nil && $0.copies == 1 && !$0.front && !handsOff($0.id) ? [.restartApp(key: $0.id, name: $0.name)] : [] } ?? []) + [.showApps]
        let held = apps.map(\.realMB).reduce(0, +)

        // Overload
        let perCore = r.load1 / Double(max(r.cores, 1))
        let crit = holds("load.crit", perCore >= limits.loadPerCoreCritical, for: 30, now: now)
        let warn = holds("load.warn", perCore >= limits.loadPerCoreWarning, for: 60, now: now)
        if let since = crit ?? warn {
            add("load", crit != nil ? .critical : .warning, "Too much is running at once",
                "Load is \(Int(r.load1)) on \(r.cores) cores." + (biggest.isEmpty ? "" : " Biggest: \(biggest)."),
                [.calmHeavyJobs, .showApps], since)
        }

        // Memory
        swap.append((now, r.swapMB)); swap.removeAll { now.timeIntervalSince($0.0) > 600 }
        let growth = r.swapMB - (swap.map(\.1).min() ?? r.swapMB)
        if let since = holds("mem.crit", r.memPressure >= 4, for: 10, now: now) {
            add("memory", .critical, "Memory has run out", "macOS reports critical memory pressure, with \(gb(r.swapMB)) swapped to disk.\(most)", memoryFixes, since)
        } else if let since = holds("mem.warn", r.memPressure == 2, for: 30, now: now) {
            add("memory", .warning, "Memory is getting tight", "\(Int(r.memFree))% is free and \(gb(r.swapMB)) is swapped to disk.\(most)", memoryFixes, since)
        } else if let since = holds("mem.swap", growth >= limits.swapGrowthMB, for: 0, now: now) {
            add("memory", .warning, "Memory is spilling to disk", "Swap grew by \(gb(growth)) in the last 10 minutes.\(most)", memoryFixes, since)
        } else if let g = grower, let since = holds("mem.rush", g.grewMB >= r.ramMB * 0.125 && held >= r.ramMB * 0.75, for: 0, now: now) {
            add("memory", .warning, "Memory is filling up fast", "At this pace the Mac will soon have to use the disk as memory.\(most)", memoryFixes, since)
        }

        // Audio
        if let ark = r.arkaudiod {
            sawArk = true
            if let since = holds("ark", ark >= limits.arkCPU, for: limits.arkSeconds, now: now) {
                add("ark", .warning, "The audio helper is stuck",
                    "arkaudiod has used about \(Int(ark))% CPU for \(minutes(since, now)). It normally uses under 10%.", [.restartArk, .showAudio], since)
            }
            _ = holds("ark.gone", false, for: 30, now: now)
        } else if sawArk, let since = holds("ark.gone", true, for: 30, now: now) {
            add("ark", .warning, "The audio helper isn't running", "SoundSource, Loopback and Audio Hijack need arkaudiod to work.", [.restartArk], since)
        }
        if let since = holds("coreaudiod", r.coreaudiod >= limits.coreaudiodCPU, for: 30, now: now) {
            let long = now.timeIntervalSince(since) >= 120
            add("coreaudiod", long ? .critical : .warning, "macOS audio is working too hard",
                "coreaudiod is at \(Int(r.coreaudiod))% CPU. The screen has stalled more often at this level.", [.restartArk, .restartCoreAudio], since)
        }

        // Drawing
        if let since = holds("ws", r.windowServer >= limits.windowServerCPU, for: 120, now: now) {
            let owners = windowOwners.prefix(3).map { "\($0.0) \($0.1)" }.joined(separator: ", ")
            add("ws", .warning, "Drawing the screen is taking a lot of CPU",
                "WindowServer is at \(Int(r.windowServer))% with \(r.windows) windows." + (owners.isEmpty ? "" : " Most windows: \(owners)."), [.showStage, .showDisplays], since)
        }

        // Any app. Being heavy isn't a problem by itself, so only two things interrupt you: an app that stopped
        // responding, and something without a window that keeps eating a core.
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for f in findings {
            guard let a = byID[f.app] else { continue }
            if f.kind == .hung, now.timeIntervalSince(f.since) >= 30 {
                add("hung:\(a.id)", .warning, "\(a.name) isn't responding", "It has been stuck since \(f.since.formatted(date: .omitted, time: .shortened))." + (a.kind == .macOS ? " It's part of macOS, so give it a minute. If it stays stuck, restart the Mac." : " It may recover by itself. Restarting it loses anything it hasn't saved."),
                    a.kind == .macOS ? [.showApps] : [.restartApp(key: a.id, name: a.name), .showApps], f.since, app: a.id)
            }
            if f.kind == .cpu, a.kind == .agent, a.allCPU >= limits.backgroundCPU, now.timeIntervalSince(f.since) >= 600 {
                add("background:\(a.id)", .warning, "\(a.name) keeps working in the background", f.text + ".",
                    // The third time in a week, slowing it once more isn't much of a fix.
                    repeaters.contains(a.id) ? [.keepSlow(key: a.id, name: a.name), .showApps] : (a.jobs.first.map { [.turnOffJob(label: $0, name: a.name)] } ?? []) + [.slowApp(key: a.id, name: a.name), .showApps], f.since, app: a.id)
            }
        }

        // Storage. macOS needs room for swap and temporary files.
        if let free = r.diskFreeGB, let since = holds("disk", free < min(limits.diskWarningGB, max(r.diskTotalGB * 0.05, 5)), for: 0, now: now) {
            add("disk", free < 5 ? .critical : .warning, "The disk is almost full", "\(Int(free)) GB is free. macOS slows down when it can't make room for swap and temporary files.", [.showDisk, .showCaches, .showStorage], since)
        }

        // Heat
        if let since = holds("thermal", r.thermal >= 2, for: 10, now: now) {
            add("thermal", r.thermal >= 3 ? .critical : .warning, "The Mac is hot and slowing itself down",
                biggest.isEmpty ? "macOS is limiting speed to cool down." : "Biggest CPU users: \(biggest).", [.calmHeavyJobs, .showApps], since)
        }

        // From the system log. A slice describes about a minute, and is ignored once it's old or was cut short.
        if let s = slice, now.timeIntervalSince(s.to) < 150 {
            let stuck = s.stuckApps.filter { byID[$0.key] != nil && !byID[$0.key]!.hung }
            if s.perMinute(s.fences) >= limits.fencesPerMinute || !stuck.isEmpty {
                let late = s.perMinute(s.fences) >= limits.fencesPerMinute
                let cause = StallCause.find(stuck: stuck, apps: apps, loadPerCore: perCore, cores: r.cores, pattern: pattern)
                var fixes: [Fix] = [.showApps]
                if let c = cause, !handsOff(c.app) { fixes.insert(c.basis == .notAnswering ? .restartApp(key: c.app, name: c.name) : .slowApp(key: c.app, name: c.name), at: 0) }
                else if perCore >= 1.5 { fixes.insert(.calmHeavyJobs, at: 0) }
                let m = Int(s.minutes.rounded()), window = m > 1 ? "in the last \(m) minutes" : "in the last minute"
                add("stall", .warning, late ? "The screen stalled" : "\(cause?.name ?? "An app") was slow to answer",
                    (late ? "\(s.fences) redraws came too late \(window)." : "It didn't react to macOS \(window).")
                        + (cause.map { late ? " " + $0.text : "" } ?? " Nothing points to one app." + (biggest.isEmpty ? "" : " Busiest: \(biggest).")),
                    fixes, s.from, app: cause.flatMap { $0.basis == .crowding ? nil : $0.app })
            }
            if s.gpuHangs > 0 {
                add("webgpu", .warning, "A browser's graphics process hung", "Reported \(s.gpuHangs)x in the last minute. Reloading the heaviest tab usually clears it.", [.showApps], s.from)
            }
            if s.perMinute(s.overloads) >= limits.overloadsPerMinute {
                let who = s.overloadApps.max { $0.value < $1.value }?.key
                add("overload", .warning, "Audio is skipping", "\(s.overloads) missed audio deadlines in the last minute" + (who.map { ", mostly from \($0)." } ?? "."), [.restartArk, .showAudio], s.from)
            }
            let slow = s.switches.filter { $0.ms >= limits.slowSwitchMs }
            if slow.count >= 3 || slow.contains(where: { $0.ms >= 1500 }) {
                add("stage", .warning, "Stage Manager is slow", "The slowest switch took \(String(format: "%.1f", Double(slow.map(\.ms).max() ?? 0) / 1000)) s. About 0.7 s is normal.", [.restartWindowManager, .showStage], s.from)
            }
        }
        return out.sorted { ($0.severity.rawValue, $1.id) > ($1.severity.rawValue, $0.id) }
    }

    private func gb(_ mb: Double) -> String { String(format: "%.1f GB", mb / 1024) }
    private func minutes(_ a: Date, _ b: Date) -> String { "\(max(1, Int(b.timeIntervalSince(a) / 60))) min" }
}
