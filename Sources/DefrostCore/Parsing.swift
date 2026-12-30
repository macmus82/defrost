import Foundation

public enum PS {
    /// Arguments whose output `parse` understands.
    public static let arguments = ["-Axo", "pid=,ppid=,uid=,time=,rss=,comm="]

    /// "425:46.02", "1:02:03.50" or "2-01:02:03" to seconds.
    public static func seconds(_ s: Substring) -> Double? {
        var rest = s, days = 0.0
        if let dash = s.firstIndex(of: "-") {
            guard let d = Double(s[..<dash]) else { return nil }
            days = d; rest = s[s.index(after: dash)...]
        }
        var total = 0.0
        for part in rest.split(separator: ":", omittingEmptySubsequences: false) {
            guard let v = Double(part) else { return nil }
            total = total * 60 + v
        }
        return days * 86400 + total
    }

    public static func parse(_ text: String) -> [ProcInfo] {
        var out: [ProcInfo] = []
        for line in text.split(separator: "\n") {
            // The command path may contain spaces, so only the first five columns are split off.
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count == 6, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = UInt32(f[2]),
                  let t = seconds(f[3]), let rss = Double(f[4]) else { continue }
            out.append(ProcInfo(pid: pid, ppid: ppid, uid: uid, cpuSeconds: t, rssMB: rss / 1024,
                                path: f[5].trimmingCharacters(in: .whitespaces)))
        }
        return out
    }

    /// Fills in `cpu` from the CPU time used since the previous table. A pid that is new, or was reused by a
    /// different program, has used all of its CPU time inside this interval.
    public static func addCPU(_ now: [ProcInfo], previous: [Int32: ProcInfo], elapsed: Double) -> [ProcInfo] {
        guard elapsed > 0 else { return now }
        return now.map { p in
            var p = p
            var used = p.cpuSeconds
            if let old = previous[p.pid], old.path == p.path, old.cpuSeconds <= p.cpuSeconds { used -= old.cpuSeconds }
            p.cpu = used / elapsed * 100
            return p
        }
    }

    /// Fills in the other per-second numbers from the running totals.
    public static func addRates(_ now: [ProcInfo], previous: [Int32: ProcInfo], elapsed: Double) -> [ProcInfo] {
        guard elapsed > 0 else { return now }
        // When a child ends, macOS adds its whole life's CPU time to its parent. What it used while it was in our
        // lists has been counted already, so only the rest is news.
        let alive = Dictionary(now.map { ($0.pid, $0.path) }, uniquingKeysWith: { a, _ in a })
        var counted: [Int32: Double] = [:]
        for old in previous.values where alive[old.pid] != old.path {
            // When a whole tree ends at once, everything ends up at the nearest process that's still there.
            var heir = old.ppid, hops = 0
            while let up = previous[heir], alive[heir] != up.path, hops < 40 { heir = up.ppid; hops += 1 }
            counted[heir, default: 0] += old.cpuSeconds + (old.totals?.childSeconds ?? 0)
        }
        return now.map { p in
            guard let t = p.totals, let old = previous[p.pid], old.path == p.path, let o = old.totals else { return p }
            var p = p
            p.hiddenCPU = max(0, t.childSeconds - o.childSeconds - (counted[p.pid] ?? 0)) / elapsed * 100
            p.diskMBs = max(0, t.diskMB - o.diskMB) / elapsed
            p.wakeups = max(0, t.wakeups - o.wakeups) / elapsed
            p.gpu = max(0, t.gpuSeconds - o.gpuSeconds) / elapsed * 100
            return p
        }
    }

    /// Reads `top -stats pid,cmprs` into pid -> megabytes.
    public static func parseCompressed(_ text: String) -> [Int32: Double] {
        var out: [Int32: Double] = [:], inTable = false
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ")
            guard inTable else { inTable = f.first == "PID"; continue }
            guard f.count >= 2, let pid = Int32(f[0].filter(\.isNumber)), let n = Double(f[1].prefix { $0.isNumber || $0 == "." }) else { continue }
            let unit = f[1].first { $0.isLetter }
            out[pid] = unit == "G" ? n * 1024 : unit == "M" ? n : unit == "K" ? n / 1024 : n / 1_048_576
        }
        return out
    }

    /// Finds the app a process came from by walking up its parents.
    public static func origin(of p: ProcInfo, in table: [Int32: ProcInfo]) -> String? {
        var current = p, best: String? = nil, hops = 0
        while hops < 40 {
            if let app = current.appName { best = app }
            guard current.ppid > 1, let parent = table[current.ppid] else { break }
            current = parent; hops += 1
        }
        return best?.lowercased() == p.name.lowercased() ? nil : best
    }

    /// macOS hands out process ids in order up to 99999 and then wraps, so two ids of our own tell how many
    /// processes were started in between. This also counts the ones too short-lived to ever show up in a list.
    public static func spawned(from a: Int32, to b: Int32) -> Int { Int(b >= a ? b - a : b + 99999 - a) }
}

/// Pairs "did begin" with "did complete", keeping unfinished switches between log slices so that slow ones
/// that straddle two slices are still measured.
public struct StageTracker: Sendable {
    private var open: [String: Date] = [:]
    public init() {}

    public mutating func feed(_ message: String, at date: Date) -> StageSwitch? {
        guard message.contains("'stageTransition'"), let a = message.firstIndex(of: "["), let b = message.firstIndex(of: "]"), a < b
        else { return nil }
        let id = String(message[message.index(after: a)..<b])
        if message.contains("did begin") { open[id] = date; return nil }
        guard let start = open.removeValue(forKey: id) else { return nil }
        let ms = Int((date.timeIntervalSince(start) * 1000).rounded())
        // Under 300 ms is a cancelled transition, the same floor FreezeWatch uses. There is no upper cut-off.
        return ms >= 300 ? StageSwitch(date: start, ms: ms) : nil
    }

    public mutating func dropStale(before date: Date) { open = open.filter { $0.value >= date } }
}

public enum LogParser {
    public static let predicate = """
    (process == "WindowServer" AND (eventMessage CONTAINS "timed out fence" OR eventMessage CONTAINS "failed to act on a ping")) \
    OR (process == "coreaudiod" AND (eventMessage CONTAINS "Audio IO Overload" OR eventMessage CONTAINS "overload_type")) \
    OR (process == "WindowManager" AND category == "activity" AND eventMessage CONTAINS "stageTransition") \
    OR (eventMessage CONTAINS "GPUProcess" AND eventMessage CONTAINS "unresponsive")
    """

    /// "2026-12-24 06:43:10.459337+0000"
    public static func date(_ s: String) -> Date? {
        guard s.count >= 24 else { return nil }
        let whole = String(s.prefix(19)), rest = s.dropFirst(19)
        guard let signAt = rest.lastIndex(where: { $0 == "-" || $0 == "+" }) else { return nil }
        let fraction = Double("0" + rest[..<signAt]) ?? 0
        guard let base = formatter.date(from: whole + rest[signAt...]) else { return nil }
        return base.addingTimeInterval(fraction)
    }
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ssZ"; return f
    }()

    /// Reads `log show --style ndjson` output. Only events inside [from, to) count, so back-to-back slices
    /// neither lose nor double-count anything.
    public static func parse(_ text: String, from: Date, to: Date, complete: Bool, stage: inout StageTracker) -> LogSlice {
        var slice = LogSlice(from: from, to: to, complete: complete)
        for line in text.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let msg = obj["eventMessage"] as? String, let ts = obj["timestamp"] as? String,
                  let when = date(ts), when >= from, when < to else { continue }
            if msg.contains("stageTransition") {
                if let s = stage.feed(msg, at: when) { slice.switches.append(s) }
            } else if msg.contains("timed out fence") {
                slice.fences += 1
            } else if msg.contains("failed to act on a ping") {
                slice.pings += 1
                if let pid = msg.split(separator: " ").dropFirst().first.flatMap({ Int32($0) }) { slice.pingPids[pid, default: 0] += 1 }
            } else if msg.contains("Audio IO Overload") {
                slice.overloads += 1
            } else if let type = field("overload_type", in: msg) {
                // A second message names the app. The "…End" ones only say that an earlier overload is over.
                if !type.hasSuffix("End"), let app = field("HostApplicationDisplayID", in: msg) { slice.overloadApps[app, default: 0] += 1 }
            } else if msg.contains("GPUProcess") {
                slice.gpuHangs += 1
            }
        }
        stage.dropStale(before: to.addingTimeInterval(-120))
        return slice
    }

    static func field(_ key: String, in msg: String) -> String? {
        guard let r = msg.range(of: "\"\(key)\": ") else { return nil }
        let v = msg[r.upperBound...].prefix { $0 != "," && $0 != "}" && $0 != "\n" }
        let s = v.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return s.isEmpty ? nil : s
    }
}

/// One line of FreezeWatch's vitals log, for the long-range charts.
public struct Vitals: Sendable {
    public var date: Date
    public var load1 = 0.0, windowServer = 0.0, coreaudiod = 0.0, fences = 0.0, pings = 0.0, overloads = 0.0, swapMB = 0.0
    public init(date: Date, load1: Double = 0, windowServer: Double = 0, coreaudiod: Double = 0, fences: Double = 0) {
        self.date = date; self.load1 = load1; self.windowServer = windowServer; self.coreaudiod = coreaudiod; self.fences = fences
    }

    public static func parse(_ line: Substring) -> Vitals? {
        let f = line.split(separator: " ")
        guard f.count > 5, let d = formatter.date(from: "\(f[0]) \(f[1])") else { return nil }
        var v = Vitals(date: d), covered = 60.0
        for part in f.dropFirst(2) {
            guard let eq = part.firstIndex(of: "=") else { continue }
            let key = part[..<eq], val = part[part.index(after: eq)...]
            let number = Double(val.prefix { $0.isNumber || $0 == "." }) ?? 0
            switch key {
            case "load": v.load1 = number
            case "WS": v.windowServer = number
            case "coreaudiod": v.coreaudiod = number
            case "fence": v.fences = number
            case "ping": v.pings = number
            case "logsec": covered = max(60, number)
            case "audio": v.overloads = number
            case "swap": v.swapMB = number
            default: break
            }
            if part.hasPrefix("top=") { break }
        }
        // Newer FreezeWatch lines can cover more than a minute of log.
        v.fences *= 60 / covered; v.pings *= 60 / covered; v.overloads *= 60 / covered
        return v
    }
    private static let formatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()
}

public enum Launchctl {
    /// Reads `launchctl list` into label -> (pid, last exit code).
    public static func parseList(_ text: String) -> [String: (pid: Int32?, exit: Int?)] {
        var out: [String: (pid: Int32?, exit: Int?)] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\t")
            guard f.count == 3, f[2] != "Label" else { continue }
            out[String(f[2])] = (Int32(f[0]), Int(f[1]))
        }
        return out
    }

    /// Reads `launchctl print-disabled` into the set of labels that are switched off.
    public static func parseDisabled(_ text: String) -> Set<String> {
        var out: Set<String> = []
        for line in text.split(separator: "\n") where line.hasSuffix("=> disabled") || line.hasSuffix("=> true") {
            let q = line.split(separator: "\"")
            if q.count >= 2 { out.insert(String(q[1])) }
        }
        return out
    }
}
