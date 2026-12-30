import DefrostCore
import Foundation

struct TimelineEvent: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case problem, cleared, action, note }
    var id = UUID()
    var date: Date
    var kind: Kind
    var title: String
    var detail: String
    /// The app it's about, so that repeat offenders can be counted.
    var app: String? = nil
}

/// Something Defrost slowed down or paused, kept so that it can always be undone.
struct HeldProcess: Codable, Hashable, Identifiable, Sendable {
    var pid: Int32
    var path: String
    var name: String
    var paused: Bool
    var slowed: Bool
    /// The app it belongs to, so that an app with thirty helpers shows as one line.
    var app: String? = nil
    /// Set when the whole app was slowed by hand, so that helpers it starts later are slowed too.
    var appID: String? = nil
    var id: Int32 { pid }
}

struct Settings: Codable, Equatable {
    var notify = true
    var showLoad = false
    var hotkey = false
    /// The switch for everything Defrost does by itself. The ones below say what that includes.
    var autoDefrost = false
    var autoRestartArk = true
    var autoCalm = true
    /// These two also count for the plan behind the Defrost button.
    var clearCaches = false
    var clearMemory = false
    /// Caches are cleared automatically once this much can go.
    var cacheLimitGB = 10
    /// Caches that are never cleared automatically or by the Defrost button, by id.
    var keepCaches: Set<String> = []
    var quiet = QuietHours()
    var hiddenTips: Set<String> = []
    /// Ask browsers for their tabs. Off until you say so, because macOS asks for permission.
    var watchTabs = false
    /// Apps never touched automatically or by the Defrost button.
    var protected: Set<String> = []
    /// Apps you don't want to hear about.
    var ignored: Set<String> = []
    /// Apps kept slow whenever they aren't in front, by id.
    var calm: Set<String> = []
    /// You said no to opening at login, so it isn't asked again.
    var loginDeclined = false
    /// One summary a week, and when the last one was shown.
    var weekly = true
    var lastWeekly: Date?
    /// When you last decided what to do about a repeat offender, by app id. In the far future: leave it alone for good.
    var settled: [String: Date] = [:]

    init() {}
    // Missing keys fall back to defaults, so adding a setting later doesn't wipe the others.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func get(_ k: CodingKeys, _ v: Bool) -> Bool { (try? c.decode(Bool.self, forKey: k)) ?? v }
        notify = get(.notify, true); showLoad = get(.showLoad, false); hotkey = get(.hotkey, false)
        autoRestartArk = get(.autoRestartArk, false); autoCalm = get(.autoCalm, false)
        if let on = try? c.decode(Bool.self, forKey: .autoDefrost) { autoDefrost = on } else {
            // Before 2.2 there were two separate rules. Whoever used one keeps exactly that; for everyone else both are ready but off.
            autoDefrost = autoRestartArk || autoCalm
            if !autoDefrost { autoRestartArk = true; autoCalm = true }
        }
        watchTabs = get(.watchTabs, false)
        loginDeclined = get(.loginDeclined, false)
        weekly = get(.weekly, true); lastWeekly = try? c.decode(Date.self, forKey: .lastWeekly)
        settled = (try? c.decode([String: Date].self, forKey: .settled)) ?? [:]
        clearCaches = get(.clearCaches, false); clearMemory = get(.clearMemory, false)
        cacheLimitGB = max(1, (try? c.decode(Int.self, forKey: .cacheLimitGB)) ?? 10)
        quiet = (try? c.decode(QuietHours.self, forKey: .quiet)) ?? QuietHours()
        func set(_ k: CodingKeys, _ v: Set<String>) -> Set<String> { (try? c.decode(Set<String>.self, forKey: k)) ?? v }
        hiddenTips = set(.hiddenTips, []); protected = set(.protected, []); ignored = set(.ignored, []); calm = set(.calm, []); keepCaches = set(.keepCaches, [])
    }
}

struct MinuteRecord: Codable, Sendable {
    var date: Date
    var load: Double, ws: Double, coreaudiod: Double, ark: Double, gpu: Double, swapMB: Double
    var fences: Double, windows: Int, answerMs: Double, ownCPU: Double?   // the first versions didn't record their own cost
}

final class Store: @unchecked Sendable {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Defrost")
    static let freezeWatch = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/FreezeWatch")
    private let queue = DispatchQueue(label: "defrost.store", qos: .utility)
    /// Off in screenshot and self-test runs, so they never write into the real history.
    let writes: Bool

    init(writes: Bool) {
        self.writes = writes
        if writes { try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true) }
    }

    private func load<T: Decodable>(_ type: T.Type, _ file: String) -> T? {
        (try? Data(contentsOf: Self.folder.appending(path: file))).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
    private func save<T: Encodable>(_ v: T, _ file: String) {
        guard writes, let d = try? JSONEncoder().encode(v) else { return }
        queue.async { try? d.write(to: Self.folder.appending(path: file), options: .atomic) }
    }

    static var isFirstLaunch: Bool { !FileManager.default.fileExists(atPath: folder.appending(path: "settings.json").path) }

    /// Waits for pending writes. Used when the app quits.
    func flush() { queue.sync {} }

    func loadSettings() -> Settings { load(Settings.self, "settings.json") ?? Settings() }
    func saveSettings(_ s: Settings) { save(s, "settings.json") }
    func loadHeld() -> [HeldProcess] { load([HeldProcess].self, "held.json") ?? [] }
    func saveHeld(_ h: [HeldProcess]) { save(h, "held.json") }
    func loadSwitches() -> [StageSwitch] { load([StageSwitch].self, "switches.json") ?? [] }
    func saveSwitches(_ s: [StageSwitch]) { save(s, "switches.json") }

    func loadUsage() -> UsageLog? { load(UsageLog.self, "use.json") }
    func saveUsage(_ u: UsageLog) { save(u, "use.json") }
    func loadTabs() -> TabLog? { load(TabLog.self, "tabs.json") }
    func saveTabs(_ t: TabLog) { save(t, "tabs.json") }
    func forgetTabs() { guard writes else { return }; queue.async { try? FileManager.default.removeItem(at: Self.folder.appending(path: "tabs.json")) } }

    /// Defrost's own app minutes, a day at a time so that memory stays low.
    func ownAppMinutes(days: Int) async -> [AppMinute] {
        await Task.detached(priority: .utility) {
            let since = Date().addingTimeInterval(-Double(days) * 86400)
            return (0...days).flatMap { n in autoreleasepool { self.lines(AppMinute.self, Self.folder.appending(path: "apps-\(Self.day.string(from: since.addingTimeInterval(Double(n) * 86400))).jsonl")).filter { $0.date >= since } } }
        }.value
    }

    func append<T: Encodable>(_ v: T, to file: String) {
        guard writes, var d = try? JSONEncoder().encode(v) else { return }
        d.append(10)
        queue.async {
            let url = Self.folder.appending(path: file)
            if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; _ = try? h.seekToEnd(); try? h.write(contentsOf: d) }
            else { try? d.write(to: url) }
        }
    }

    private static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    func append(_ m: AppMinute) { append(m, to: "apps-\(Self.day.string(from: m.date)).jsonl") }

    /// Minutes of app history. Before Defrost kept its own, FreezeWatch's process list fills in; `who` maps its
    /// process names to apps that are running now.
    func appMinutes(since: Date, cores: Int, who: [String: (key: String, name: String)]) async -> [AppMinute] {
        await Task.detached(priority: .utility) {
            var own: [AppMinute] = [], d = since
            var days: [String] = []
            while d <= Date().addingTimeInterval(86400) { days.append(Self.day.string(from: d)); d = Calendar.current.date(byAdding: .day, value: 1, to: d)! }
            for day in days { own += self.lines(AppMinute.self, Self.folder.appending(path: "apps-\(day).jsonl")).filter { $0.date >= since } }
            let end = own.first?.date ?? Date()
            guard since < end.addingTimeInterval(-120) else { return own }
            var old: [AppMinute] = []
            let minute = DateFormatter(); minute.locale = Locale(identifier: "en_US_POSIX"); minute.dateFormat = "yyyy-MM-dd HH:mm"
            for day in days {
                guard let v = try? String(contentsOf: Self.freezeWatch.appending(path: "vitals-\(day).log"), encoding: .utf8),
                      let p = try? String(contentsOf: Self.freezeWatch.appending(path: "procs-\(day).csv"), encoding: .utf8) else { continue }
                var rows: [Substring: [String: AppMinute.Row]] = [:]
                for line in p.split(separator: "\n") {
                    let f = line.split(separator: ",")
                    guard f.count == 5, let cpu = Double(f[3]), let mem = Double(f[4]) else { continue }
                    let n = String(f[2]), app = n.range(of: " Helper").map { String(n[..<$0.lowerBound]) } ?? n, w = who[n] ?? who[app] ?? (app, app)
                    var r = rows[f[0]]?[w.key] ?? AppMinute.Row(key: w.key, name: w.name, cpu: 0, mem: 0, gpu: 0, disk: 0)
                    r.cpu += cpu; r.mem += mem; rows[f[0], default: [:]][w.key] = r
                }
                for line in v.split(separator: "\n") {
                    let m = line.prefix(16)
                    guard let at = minute.date(from: String(m)), at >= since, at < end, let r = rows[m], let x = Vitals.parse(line) else { continue }
                    old.append(AppMinute(date: at, slow: LookBack.isSlow(loadPerCore: x.load1 / Double(max(cores, 1)), fencesPerMinute: x.fences, memPressure: 1), rows: Array(r.values)))
                }
            }
            return old + own
        }.value
    }

    /// The last week of stalls and who was busy, put together from the two files each minute is written to.
    func freezeHistory() async -> FreezeHistory {
        await Task.detached(priority: .utility) {
            struct Stamp: Decodable { var date: Date; var fences: Double }
            var h = FreezeHistory()
            let since = Date().addingTimeInterval(-7 * 86400)
            for n in 0...7 {
                let day = Self.day.string(from: since.addingTimeInterval(Double(n) * 86400))
                let fences = Dictionary(self.lines(Stamp.self, Self.folder.appending(path: "minutes-\(day).jsonl")).map { ($0.date, $0.fences) }, uniquingKeysWith: { a, _ in a })
                for m in self.lines(AppMinute.self, Self.folder.appending(path: "apps-\(day).jsonl")) where m.date >= since {
                    if let f = fences[m.date] { h.add(at: m.date, stalled: f >= Limits().fencesPerMinute, rows: m.rows) }
                }
            }
            return h
        }.value
    }

    /// macOS's own crash, hang and "used too much" reports.
    func systemReports() async -> [SystemReport] {
        await Task.detached(priority: .utility) {
            ["/Library/Logs/DiagnosticReports", NSHomeDirectory() + "/Library/Logs/DiagnosticReports"].flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }.compactMap(SystemReport.parse)
        }.value
    }

    /// Sizes of the caches over the last 90 days.
    func loadCacheSamples() -> [CacheSample] { lines(CacheSample.self, Self.folder.appending(path: "caches.jsonl")).filter { $0.date > Date().addingTimeInterval(-90 * 86400) } }

    func append(_ m: MinuteRecord) { append(m, to: "minutes-\(Self.day.string(from: m.date)).jsonl") }

    /// When Defrost last wrote down a minute.
    func lastMinute() -> Date? {
        struct Stamp: Decodable { var date: Date }
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: Self.folder.path)) ?? []).filter { $0.hasPrefix("minutes-") && $0.hasSuffix(".jsonl") }.sorted()
        return files.last.flatMap { lines(Stamp.self, Self.folder.appending(path: $0)).last?.date }
    }

    private func lines<T: Decodable>(_ type: T.Type, _ url: URL) -> [T] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        return d.split(separator: 10).compactMap { try? dec.decode(type, from: $0) }
    }

    func loadEvents() -> [TimelineEvent] { Array(lines(TimelineEvent.self, Self.folder.appending(path: "events.jsonl")).sorted { $0.date < $1.date }.filter { $0.date > Date().addingTimeInterval(-Self.eventDays * 86400) }.suffix(Self.eventLimit)) }
    static let eventDays = 90.0, eventLimit = 5000

    /// Minute by minute, from Defrost's own records. FreezeWatch's logs, if there are any, fill in the time before and between.
    func vitals(since: Date) async -> (all: [Vitals], usedOther: Bool) {
        async let own = ownMinutes(since: since)
        async let other = freezeWatchVitals(since: since)
        return History.merge(own: await own, other: await other)
    }

    private func ownMinutes(since: Date) async -> [Vitals] {
        await Task.detached(priority: .utility) {
            var out: [Vitals] = [], d = since
            while d <= Date().addingTimeInterval(86400) {
                out += self.lines(MinuteRecord.self, Self.folder.appending(path: "minutes-\(Self.day.string(from: d)).jsonl")).filter { $0.date >= since }
                    .map { Vitals(date: $0.date, load1: $0.load, windowServer: $0.ws, coreaudiod: $0.coreaudiod, fences: $0.fences) }
                d = Calendar.current.date(byAdding: .day, value: 1, to: d)!
            }
            return out
        }.value
    }

    func freezeWatchVitals(since: Date) async -> [Vitals] {
        await Task.detached(priority: .utility) {
            var out: [Vitals] = [], d = since
            let cal = Calendar.current
            while d <= Date().addingTimeInterval(86400) {
                let url = Self.freezeWatch.appending(path: "vitals-\(Self.day.string(from: d)).log")
                if let data = try? Data(contentsOf: url) {
                    out += String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap(Vitals.parse).filter { $0.date >= since }
                }
                d = cal.date(byAdding: .day, value: 1, to: d)!
            }
            return out
        }.value
    }

    /// Keeps 30 days of minute records and 90 days of the timeline.
    func tidy(events: [TimelineEvent]) {
        guard writes else { return }
        queue.async {
            let fm = FileManager.default, cutoff = Date().addingTimeInterval(-30 * 86400)
            for f in (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where (f.lastPathComponent.hasPrefix("minutes-") || f.lastPathComponent.hasPrefix("apps-")) && f.pathExtension == "jsonl" {
                if let m = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m < cutoff { try? fm.removeItem(at: f) }
            }
            let enc = JSONEncoder(), url = Self.folder.appending(path: "events.jsonl")
            // Rewritten only when something in it is too old, or there's too much of it.
            if let d = try? Data(contentsOf: url), d.split(separator: 10).count > events.count + 50 {
                try? events.compactMap { try? enc.encode($0) }.map { $0 + [10] }.reduce(Data(), +).write(to: url, options: .atomic)
            }
        }
    }
}
