import AppKit
import DefrostCore
import Observation

enum Page: String, CaseIterable, Identifiable {
    case overview = "Overview", speed = "Speed up", tabs = "Browser tabs", disk = "Disk space", week = "Your week", apps = "Apps", checkup = "Checkup", processes = "Processes", jobs = "Background jobs", caches = "Caches"
    case audio = "Audio", stage = "Stage Manager", displays = "Displays", timeline = "Timeline", settings = "Settings"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .speed: "hare"
        case .tabs: "rectangle.stack"
        case .disk: "internaldrive"
        case .week: "calendar"
        case .apps: "square.grid.2x2"
        case .checkup: "stethoscope"
        case .processes: "list.bullet.rectangle"
        case .audio: "waveform"
        case .stage: "squares.leading.rectangle"
        case .displays: "display.2"
        case .timeline: "clock"
        case .jobs: "gearshape.2"
        case .caches: "archivebox"
        case .settings: "slider.horizontal.3"
        }
    }
}

enum ProcessOp {
    case slow, normal, pause, resume, quit, forceQuit
}

/// A question shown in the interface before something disruptive happens.
struct Pending: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    var button: String
    var destructive = false
    var run: @MainActor () -> Void
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    var ok: Bool
    var message: String
}

/// One line of the plan behind the Defrost button. You tick what should happen.
struct PlanItem: Identifiable {
    var id: String
    var title: String
    var detail: String
    var on: Bool
    var run: @MainActor () async -> ActionResult
}

/// One line of the checkup.
struct CheckItem: Identifiable {
    var id: String
    var severity: Severity
    var title: String
    var detail: String
    var fixes: [Fix] = []
}

struct DisplayTrial: Identifiable {
    var id: CGDirectDisplayID
    var name: String
    var previous: CGDisplayMode
    var secondsLeft: Int
}

@MainActor @Observable
final class Monitor {
    // What the interface shows
    private(set) var reading: Reading?
    private(set) var live: [Reading] = []
    private(set) var procs: [ProcInfo] = []
    private(set) var apps: [AppUsage] = []
    private(set) var findings: [Finding] = []
    private(set) var checkup: [CheckItem] = []
    private(set) var offenders: [SystemReport.Offender] = []
    private(set) var checkedAt: Date?
    var plan: [PlanItem]?
    private(set) var defrosting = false
    private(set) var issues: [Issue] = []
    private(set) var tips: [Issue] = []
    private(set) var windows = WindowState()
    // Ways to speed up; see SpeedUp.swift
    var suggestions: [Issue] = []
    var leftovers: [Leftover] = []
    var startup: [StartupItem] = []
    var habits = Habits()
    var learned: Date?
    @ObservationIgnored var usageLog: UsageLog
    @ObservationIgnored var usageSaved = Date()
    @ObservationIgnored private(set) var demand = DemandTracker()
    // Browser tabs; see BrowserTabs.swift
    var browsers: [BrowserState] = []
    var tabPicks: Set<String> = []
    var closedTabs: [BrowserTab] = []
    var askingTabs = false
    var closingTabs = false
    var tabLog: TabLog
    @ObservationIgnored var knownSpares: Set<String> = []
    /// The self-test talks to a browser of its own.
    @ObservationIgnored var tabTestPID: Int32?
    // Disk space; see DiskSpace.swift
    var diskScan: DiskScan.Result?
    var diskAt: Date?
    var diskStep: String?
    var diskPicks: Set<String> = []
    var trashed: [Trashed] = []
    var trashing = false
    @ObservationIgnored var diskTask: Task<Void, Never>?
    @ObservationIgnored var diskHome = NSHomeDirectory()
    @ObservationIgnored var diskApps = DiskScan.appFolders
    var diskDays: Double? { DiskForecast.daysLeft(cacheSamples, now: Date()) }
    private(set) var audio = AudioState()
    private(set) var displays: [DisplayInfo] = []
    private(set) var switches: [StageSwitch] = []
    private(set) var events: [TimelineEvent] = []
    private(set) var jobs: [Actions.JobState] = []
    private(set) var held: [HeldProcess] = []
    private(set) var busy: Set<Fix> = []
    private(set) var ownCPU = 0.0
    private(set) var lastLog: LogSlice?
    private(set) var trial: DisplayTrial?
    private(set) var caches: [CacheItem] = []
    private(set) var cacheSamples: [CacheSample] = []
    private(set) var cachesAt: Date?
    private(set) var measuringCaches = false
    /// The item being emptied now.
    private(set) var clearing: String?
    var cachePicks: Set<String> = []
    private(set) var screenshots: ScreenshotState?
    var toast: Toast?
    var lastFix: FollowUp?
    var opensAtLogin = true
    var pending: Pending?
    var page: Page = .overview
    var settings: Settings { didSet { if settings != oldValue { if settings.lastWeekly == oldValue.lastWeekly { settingsChanged = Date() }; if !settings.autoDefrost || !settings.autoCalm { restoreAutoSlowed() }; store.saveSettings(settings); onSettings?(); refreshTips(); refreshRepeaters() } } }

    @ObservationIgnored let store: Store
    @ObservationIgnored var cacheRoots = CacheDisk.roots
    @ObservationIgnored var onStatus: (() -> Void)?
    @ObservationIgnored var onSettings: (() -> Void)?
    @ObservationIgnored var openDashboard: ((Page) -> Void)?
    @ObservationIgnored var notify: ((Issue) -> Void)?
    @ObservationIgnored var notifyGap: ((String, Bool) -> Void)?
    @ObservationIgnored var notifyWeek: ((WeekSummary) -> Bool)?
    @ObservationIgnored var following: Task<Void, Never>?
    @ObservationIgnored var notifyResult: ((String, String) -> Void)?
    /// Number of our windows on screen. Sampling is faster while someone is looking.
    @ObservationIgnored var viewers = 0 { didSet { if viewers > oldValue { wake() } } }

    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let logs = LogReader()
    @ObservationIgnored private var engine = RuleEngine()
    @ObservationIgnored private var episodes = EpisodeTracker()
    /// Helpers you set back to normal by hand while the rest of their app stays slow.
    @ObservationIgnored private var spared: Set<Int32> = []
    @ObservationIgnored private(set) var culprits = CulpritEngine()
    @ObservationIgnored private(set) var table: [Int32: ProcInfo] = [:]
    @ObservationIgnored private var appMinute: [String: AppMinute.Row] = [:]
    @ObservationIgnored private var appLooks = 0.0
    @ObservationIgnored private var stuckApps = 0
    @ObservationIgnored private var freezes = FreezeHistory()
    /// Apps with a Dock icon by process id, kept a few minutes longer than they run, because the log is read later.
    @ObservationIgnored private var visible: [Int32: (app: String, seen: Date)] = [:]
    private(set) var repeaters: [RepeatOffender] = []
    /// Processes slowed by a "keep slow in the background" rule. Those follow the app as it comes to the front.
    @ObservationIgnored private var ruleSlowed: Set<Int32> = []
    /// Apps you agreed to stop by force. Used once, and only if the app is still stuck by then.
    @ObservationIgnored private var mayForce: Set<String> = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var napping: Task<Void, Never>?
    @ObservationIgnored private var lastAuto: [String: Date] = [:]
    @ObservationIgnored var settingsChanged = Date.distantPast
    @ObservationIgnored private var offering = false
    @ObservationIgnored private var autoSlowed: Set<Int32> = []
    @ObservationIgnored private var minute: [Reading] = []
    @ObservationIgnored private var fencesPerMinute = 0.0
    @ObservationIgnored private var coreaudioPid: Int32?
    @ObservationIgnored private var usage: (at: Date, cpu: Double)?
    @ObservationIgnored private var trialTimer: Task<Void, Never>?

    init(store: Store) {
        self.store = store
        settings = store.loadSettings()
        events = store.loadEvents()
        switches = store.loadSwitches()
        cacheSamples = store.loadCacheSamples()
        usageLog = UsageLog.resume(store.loadUsage(), now: Date())
        tabLog = TabLog.resume(store.loadTabs(), now: Date())
        held = store.loadHeld().filter { executablePath($0.pid) == $0.path }
    }

    var worst: Severity { issues.map(\.severity).max() ?? .ok }
    var recentSwitchMedian: Int? {
        let ms = switches.suffix(20).map(\.ms).sorted()
        return ms.isEmpty ? nil : ms[ms.count / 2]
    }

    // MARK: Loops

    func start() {
        displays = Displays.read()
        if store.writes { refreshLogin(); noteGap() }
        store.tidy(events: events)
        refreshRepeaters()
        tasks = [
            Task { [weak self] in
                guard let self else { return }
                await self.refreshAudio()
                // The first time, fill in the last day of switches so the numbers mean something right away.
                if self.switches.isEmpty {
                    let past = await self.logs.pastSwitches()
                    self.switches = (past + self.switches).sorted { $0.date < $1.date }
                    self.store.saveSwitches(self.switches)
                }
            },
            Task { [weak self] in
                while !Task.isCancelled { guard let self else { return }; await self.tick(); await self.nap() }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.windows = await WindowState.probe()
                    try? await Task.sleep(for: .seconds(self.viewers > 0 ? 10 : 30))
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.take(await self.logs.next())
                    try? await Task.sleep(for: .seconds(60))
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refreshJobs()
                    await self.refreshLeftovers()
                    if self.apps.isEmpty { try? await Task.sleep(for: .seconds(20)); continue }   // the first look isn't in yet
                    try? await Task.sleep(for: .seconds(300))
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refreshTabs()
                    try? await Task.sleep(for: .seconds(60))
                }
            },
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.runCheckup()
                    try? await Task.sleep(for: .seconds(6 * 3600))
                }
            },
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(40))
                guard let self else { return }
                self.freezes = await self.store.freezeHistory()
                while !Task.isCancelled {
                    await self.refreshHabits(); self.refreshSpeed()
                    try? await Task.sleep(for: .seconds(3 * 3600))
                }
            },
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(90))
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.measureCaches()
                    try? await Task.sleep(for: .seconds(6 * 3600))
                }
            },
        ]
    }

    func stop() {
        tasks.forEach { $0.cancel() }; following?.cancel(); diskTask?.cancel()
        // What is still going on hasn't ended, but its story ends here.
        for e in episodes.closeAll() { log(.cleared, "Last seen: \(e.title)", e.text + " Then Defrost was closed.", at: e.to) }
        // Nothing may stay frozen with no app left to unfreeze it.
        for h in held where h.paused && executablePath(h.pid) == h.path { _ = Actions.setPaused(h.pid, false) }
        // The same goes for apps that would never be sped up again when they come to the front.
        for h in held where ruleSlowed.contains(h.pid) && executablePath(h.pid) == h.path { _ = Actions.setSlow(h.pid, false) }
        for h in held where autoSlowed.contains(h.pid) && executablePath(h.pid) == h.path { _ = Actions.setSlow(h.pid, false) }
        held = held.compactMap { h in var h = h; h.paused = false; return h.slowed && !autoSlowed.contains(h.pid) && !ruleSlowed.contains(h.pid) ? h : nil }
        store.saveHeld(held)
        saveUse()
        store.flush()
    }

    private func nap() async {
        // A Mac that is fine is looked at less often, because looking costs something too.
        let calm = issues.isEmpty && (lastFix == nil || lastFix?.verdict != nil)
        let t = Task { _ = try? await Task.sleep(for: .seconds(viewers > 0 ? 3 : calm ? 15 : 10)) }
        napping = t; await t.value; napping = nil
    }
    private func wake() { napping?.cancel() }

    private func tick() async {
        let paused = Set(held.filter(\.paused).map(\.pid))
        let context = AppContext.read(windows: windows.byPid, jobs: Dictionary(jobs.compactMap { j in j.pid.map { ($0, j.id) } }, uniquingKeysWith: { a, _ in a }), paused: paused)
        guard let s = await sampler.sample(context, watched: viewers > 0) else { return }
        for (pid, app) in context.regularPids { visible[pid] = (app, Date()) }
        visible = visible.filter { Date().timeIntervalSince($0.value.seen) < 300 }
        var r = s.reading
        r.windows = windows.total; r.windowProbeMs = windows.answerMs
        procs = s.procs
        table = s.table
        reading = r
        held.removeAll { executablePath($0.pid) != $0.path }
        measureOwnCost()
        guard s.primed else { return }   // the first sample has no CPU numbers yet
        live.append(r)
        demand.take(load: r.load1, at: r.date, cores: r.cores)
        noteUse()
        if live.count > 1200 { live.removeFirst(live.count - 1200) }
        noteAudioRestart(s.procs)
        let all = s.apps.map { a in var a = a; if let b = a.bundlePath { a.name = AppNames.pretty(b) ?? a.name }; return a }
        apps = all.sorted { ($0.impact(cores: r.cores, ramMB: r.ramMB), $1.id) > ($1.impact(cores: r.cores, ramMB: r.ramMB), $0.id) }
        findings = culprits.evaluate(all, at: r.date, cores: r.cores, ramMB: r.ramMB).filter { !settings.ignored.contains($0.app) }
            .sorted { ($0.serious ? 1 : 0, $1.since, $1.id) > ($1.serious ? 1 : 0, $0.since, $0.id) }
        // An app you chose to keep slow may stay busy. That's settled, so it isn't reported again.
        let open = findings.filter { $0.kind != .cpu || !settings.calm.contains($0.app) }
        apply(engine.evaluate(r, apps: all, findings: open, windowOwners: windows.owners.map { ($0.name, $0.count) }, pattern: stallSuspect(all),
                              handsOff: { [self] k in app(k).map { !canSlow($0) || isProtected($0) } ?? true }, repeaters: Set(repeaters.map(\.app))))
        if live.count == 1 { refreshRepeaters() }   // older entries only have names, which mean something once the apps are known
        followCalmRules()
        followSlowedApps()
        record(r)
        await autopilot(r)
        onStatus?()
    }

    private func take(_ s: LogSlice) {
        var s = s
        s.keepVisible { visible[$0]?.app }
        lastLog = s
        engine.take(s)
        fencesPerMinute = s.perMinute(s.fences); stuckApps = s.stuckApps.count
        if !s.switches.isEmpty {
            switches = Array((switches + s.switches).suffix(2000))
            store.saveSwitches(switches)
        }
    }

    func refreshJobs() async { jobs = await Actions.jobStates(); refreshTips() }

    /// Asking about every device gives coreaudiod some work, so this only happens at launch, when the Audio page
    /// opens, and after an audio fix.
    func refreshAudio() async { audio = await AudioProbe.read(); refreshTips() }

    func refreshDisplays() { displays = Displays.read(); refreshTips() }

    private func measureOwnCost() {
        func seconds(_ who: Int32) -> Double {
            var u = rusage(); getrusage(who, &u)
            return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
        }
        let now = Date(), cpu = seconds(RUSAGE_SELF) + seconds(RUSAGE_CHILDREN)
        guard let u = usage else { usage = (now, cpu); return }
        let dt = now.timeIntervalSince(u.at)
        if dt >= 60 { ownCPU = (cpu - u.cpu) / dt * 100; usage = (now, cpu) }
    }

    // MARK: Issues

    func apply(_ new: [Issue]) {
        let step = episodes.take(new, at: Date()), new = step.issues
        for e in step.ended { log(.cleared, "Over: \(e.title)", e.text, at: e.to) }
        for i in step.began { log(.problem, i.title, i.detail, app: i.app) }
        if step.began.contains(where: { $0.app != nil }) { refreshRepeaters() }
        for i in step.announce { notify?(i) }
        if !autoSlowed.isEmpty, !demand.ahead, !new.contains(where: { Self.overloads.contains($0.id) }) { restoreAutoSlowed() }
        if issues != new { issues = new }
    }

    private func noteAudioRestart(_ procs: [ProcInfo]) {
        // Only visible in the top list when it's doing something, which it is right after a restart.
        guard let p = procs.first(where: { $0.name == "coreaudiod" })?.pid else { return }
        if let old = coreaudioPid, old != p { log(.note, "macOS audio restarted", "coreaudiod has a new process id (\(old) → \(p)).") }
        coreaudioPid = p
    }

    private func refreshTips() {
        var t: [Issue] = []
        func tip(_ id: String, _ title: String, _ detail: String, _ fix: Fix) {
            if !settings.hiddenTips.contains(id) { t.append(Issue(id: id, severity: .tip, title: title, detail: detail, fixes: [fix], since: Date())) }
        }
        for d in audio.devices where d.virtual && d.rate > 96_000 {
            tip("rate:\(d.uid)", "\(d.name) runs at \(Int(d.rate / 1000)) kHz", "That's \(Int((d.rate / 48_000).rounded())) times the audio data of your other devices.", .setRate48(uid: d.uid, name: d.name))
        }
        let slow = displays.filter { $0.sharp && $0.hz <= 60 && $0.canLower }
        if !slow.isEmpty {
            let total = displays.map(\.megapixels).reduce(0, +), saved = slow.map { $0.megapixels - Double($0.width * $0.height) / 1e6 }.reduce(0, +)
            tip("hidpi", "Side displays draw 4x the pixels", "\(slow.map(\.name).joined(separator: " and ")) at 1x would cut each full redraw from \(Int(total.rounded())) to \(Int((total - saved).rounded())) megapixels.", .showDisplays)
        }
        tips = t
    }

    func hideTip(_ id: String) { settings.hiddenTips.insert(id); suggestions.removeAll { $0.id == id }; refreshTips() }

    // MARK: History

    private func record(_ r: Reading) {
        minute.append(r)
        appLooks += 1
        for a in apps where a.impact(cores: r.cores, ramMB: r.ramMB) >= 0.5 {
            var x = appMinute[a.id] ?? AppMinute.Row(key: a.id, name: a.name, cpu: 0, mem: 0, gpu: 0, disk: 0)
            x.cpu += a.allCPU; x.gpu += a.gpu; x.disk += a.diskMBs; x.mem = max(x.mem, a.memMB)
            appMinute[a.id] = x
        }
        guard let first = minute.first, r.date.timeIntervalSince(first.date) >= 60 else { return }
        func avg(_ f: (Reading) -> Double) -> Double { minute.map(f).reduce(0, +) / Double(minute.count) }
        store.append(MinuteRecord(date: r.date, load: avg(\.load1), ws: avg(\.windowServer), coreaudiod: avg(\.coreaudiod), ark: avg { $0.arkaudiod ?? 0 },
                                  gpu: avg(\.gpu), swapMB: r.swapMB, fences: fencesPerMinute, windows: r.windows, answerMs: r.windowProbeMs, ownCPU: ownCPU))
        let slow = LookBack.isSlow(loadPerCore: avg(\.load1) / Double(max(r.cores, 1)), fencesPerMinute: fencesPerMinute, stuckApps: stuckApps, memPressure: minute.map(\.memPressure).max() ?? 1)
        func short(_ v: Double) -> Double { (v * 10).rounded() / 10 }
        let rows = appMinute.values.map { AppMinute.Row(key: $0.key, name: $0.name, cpu: short($0.cpu / appLooks), mem: $0.mem.rounded(), gpu: short($0.gpu / appLooks), disk: short($0.disk / appLooks)) }
        let top = Array(rows.sorted { $0.cpu + $0.mem / 200 > $1.cpu + $1.mem / 200 }.prefix(25))
        store.append(AppMinute(date: r.date, slow: slow, rows: top))
        freezes.add(at: r.date, stalled: fencesPerMinute >= engine.limits.fencesPerMinute, rows: top)
        minute = []; appMinute = [:]; appLooks = 0
        refreshRepeaters()
        refreshSpeed()
        offerWeek()
    }

    // MARK: Your week

    func week() async -> WeekSummary {
        WeekSummary(await store.vitals(since: Date().addingTimeInterval(-14 * 86400)).all, switches: switches, cores: reading?.cores ?? ProcessInfo.processInfo.activeProcessorCount, at: Date())
    }

    /// Once a week, and only while nothing else is going on.
    private func offerWeek() {
        guard store.writes, settings.weekly else { return }
        guard settings.lastWeekly != nil else { settings.lastWeekly = Date(); return }
        guard issues.isEmpty, WeekSummary.due(last: settings.lastWeekly, now: Date()), !offering else { return }
        offering = true
        Task {
            let w = await week()
            if notifyWeek?(w) == true { settings.lastWeekly = Date() }
            offering = false
        }
    }

    func lookBack(_ seconds: Double) async -> (slow: Int, calm: Int, suspects: [Suspect]) {
        var who: [String: (key: String, name: String)] = [:]
        for a in apps { for p in a.pids { if let n = table[p]?.name, who[n] == nil { who[n] = (a.id, a.name) } } }
        let m = await store.appMinutes(since: Date().addingTimeInterval(-seconds), cores: reading?.cores ?? 8, who: who)
        return await Task.detached { LookBack.rank(m) }.value
    }

    /// `at` is for things that are only certain a while after they happened, such as the end of a problem.
    func log(_ kind: TimelineEvent.Kind, _ title: String, _ detail: String, at date: Date = Date(), app: String? = nil) {
        let e = TimelineEvent(date: date, kind: kind, title: title, detail: detail, app: app)
        events.insert(e, at: (events.lastIndex { $0.date <= date } ?? -1) + 1)
        if events.count > Store.eventLimit { events.removeFirst(events.count - Store.eventLimit) }
        store.append(e, to: "events.jsonl")
    }

    // MARK: Causes and repeat offenders

    private func stallSuspect(_ all: [AppUsage]) -> FreezeHistory.Suspect? {
        let own = Bundle.main.bundlePath, system = Set(all.filter { $0.kind == .macOS }.map(\.id))
        return freezes.suspect(busyNow: Set(all.filter { $0.allCPU >= FreezeHistory.busy }.map(\.id))) { $0 == own || system.contains($0) || $0.hasPrefix("macos:") || $0.hasPrefix("/System/") }
    }

    func refreshRepeaters() {
        let byName = Dictionary(apps.map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
        let since = Date().addingTimeInterval(-7 * 86400)
        let all = events.reversed().prefix { $0.date > since }.filter { $0.kind == .problem }.compactMap { e -> Offense? in
            if let r = Offense.read(title: e.title) { return (e.app ?? byName[r.name]).map { Offense(date: e.date, app: $0, name: r.name, kind: r.kind) } }
            return e.app.map { Offense(date: e.date, app: $0, name: appName($0), kind: .stall) }
        }
        let new = RepeatOffender.find(all, now: Date(), settled: settings.settled).filter { o in
            !settings.calm.contains(o.app) && !settings.ignored.contains(o.app) && !(app(o.app).map { isProtected($0) || !canSlow($0) } ?? true)
        }
        if new != repeaters { repeaters = new }
    }

    /// Lasting fixes for an app that keeps coming back, mildest first.
    func lastingFixes(_ o: RepeatOffender) -> [Fix] {
        let mine = app(o.app)?.jobs.compactMap { id in jobs.first { $0.id == id && !$0.system } }.first
        return [.keepSlow(key: o.app, name: o.name), mine.map { .turnOffJob(label: $0.id, name: $0.name) } ?? .showLoginItems]
    }

    func leaveAlone(_ o: RepeatOffender) {
        settings.settled[o.app] = .distantFuture
        log(.note, "Left alone: \(o.name)", "You won't be asked about it again. You can change that in Settings.")
    }

    // MARK: Automatic defrost. Off unless switched on, and at most once every 30 minutes per rule. It does the mild part of what
    // the Defrost button offers: nothing that can lose work, needs a password or stays changed after the problem is over.

    static let autoTitle = "Automatic defrost"
    /// Trouble that slowing heavy jobs helps against.
    private static let overloads: Set<String> = ["load", "thermal"]

    var autoStatus: String {
        guard settings.autoDefrost else { return "Off. Defrost only acts when you press the button." }
        if settings.quiet.contains(Date()) { return "On, but waiting for your quiet hours to end." }
        guard let e = events.last(where: { $0.title == Self.autoTitle }) else { return "On. Nothing has needed it yet." }
        return "On. Last acted \(e.date.formatted(.relative(presentation: .named)))."
    }

    func autopilot(_ r: Reading) async {
        // A moment to change your mind after touching a switch, and no acting while you're deciding about a plan.
        guard settings.autoDefrost, r.date.timeIntervalSince(settingsChanged) >= 120, !settings.quiet.contains(r.date), plan == nil, !defrosting else { return }
        func due(_ k: String, _ seconds: Double = 1800) -> Bool { lastAuto[k].map { r.date.timeIntervalSince($0) > seconds } ?? true }
        if settings.autoRestartArk, busy.isEmpty, due("ark"), let i = issues.first(where: { $0.id == "ark" }), i.fixes.contains(.restartArk) {
            lastAuto["ark"] = r.date
            log(.note, Self.autoTitle, "Restarting the audio helper because it was stuck.")
            perform(.restartArk)
        }
        // Acting early has a clock of its own, so that it never uses up the turn a real overload needs.
        let over = issues.contains(where: { Self.overloads.contains($0.id) }), turn = over ? "calm" : "early"
        if settings.autoCalm, due(turn), over || demand.ahead {
            let c = calmCandidates()
            if !c.isEmpty {
                lastAuto[turn] = r.date
                let before = probes([.load]), slowed = slowDown(c)
                autoSlowed.formUnion(slowed)
                if !slowed.isEmpty { log(.note, Self.autoTitle, over ? "Slowed heavy jobs until the overload is over." : "Slowed heavy jobs because the load was heading for \(Int(demand.demand)) on \(r.cores) cores."); followUp("Slowed heavy jobs", before) }
            }
        }
        if settings.clearMemory, due("memory"), issues.contains(where: { $0.id == "memory" }) {
            let list = memoryHelpers()
            if !list.isEmpty {
                lastAuto["memory"] = r.date
                log(.note, Self.autoTitle, "Restarting \(list.map(\.name).joined(separator: ", ")) because memory was tight.")
                Task { for a in list { finish("Restart \(a.name)", await Actions.restart(a, force: false)) } }
            }
        }
        // Clearing is work for the disk, so it waits until the Mac is calm. A nearly full disk doesn't wait for the limit.
        if settings.clearCaches, cachesAt != nil, clearing == nil, !measuringCaches, due("caches", 86400), due("caches.look", 3600), !issues.contains(where: { Self.overloads.contains($0.id) || $0.severity == .critical && $0.id != "disk" }) {
            lastAuto["caches.look"] = r.date
            await recheckCaches()
            let list = routineCaches, mb = list.map(\.mb).reduce(0, +), full = issues.contains { $0.id == "disk" }
            if !list.isEmpty, full || mb >= Double(settings.cacheLimitGB) * 1024 {
                lastAuto["caches"] = r.date
                log(.note, Self.autoTitle, "Clearing up to \(CulpritEngine.gb(mb)) of caches because \(full ? "the disk is almost full" : "they passed \(settings.cacheLimitGB) GB").")
                Task { await clearCaches(list) }
            }
        }
    }

    /// Background helpers that hold a lot of memory and can be restarted without you losing anything you see.
    private func memoryHelpers() -> [AppUsage] {
        let hosts = Set(apps.compactMap(\.origin))
        return apps.filter { Policy.mayRestartAlone($0, findings: findings, processes: $0.pids.compactMap { table[$0] }, hosts: hosts, isProtected: isProtected($0) || settings.ignored.contains($0.id), myUID: getuid(), myPID: getpid()) }
    }

    /// What the Defrost button and automatic defrost would clear.
    var routineCaches: [CacheItem] { Policy.routineCaches(caches, keep: settings.keepCaches, isProtected: isProtected) }

    private func restoreAutoSlowed() {
        let mine = held.filter { autoSlowed.contains($0.pid) && $0.slowed }
        autoSlowed = []
        for h in mine { release(h, quietly: true) }
        if !mine.isEmpty { log(.action, "Back to normal speed", mine.map(\.name).joined(separator: ", ")) }
    }

    // MARK: Fixes

    func calmCandidates() -> [ProcInfo] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let already = Set(held.map(\.pid))
        return Policy.calmCandidates(procs, appBundles: apps.compactMap { $0.bundleURL?.path }, appPIDs: Set(apps.map(\.processIdentifier)), myUID: getuid(), myPID: getpid(), protected: settings.protected)
            .filter { !already.contains($0.pid) }
    }

    /// Entry point for every fix button. Asks first when the fix interrupts something.
    func request(_ fix: Fix) {
        switch fix {
        case .showApps: openDashboard?(.apps)
        case .showProcesses: openDashboard?(.processes)
        case .showCaches: openDashboard?(.caches)
        case .showWeek: openDashboard?(.week)
        case .showSpeed: openDashboard?(.speed)
        case .showTabs: openDashboard?(.tabs)
        case .showDisk: openDashboard?(.disk)
        case .quitApp(let key, _): if let a = app(key) { quit(a, force: false) }
        case .stopLeftover(let key, let name): stopLeftover(key, name)
        case .closeWindows(let key, let name): closeOldWindows(key, name)
        case .showStorage: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
        case .showAudio: openDashboard?(.audio)
        case .showStage: openDashboard?(.stage)
        case .showDisplays: openDashboard?(.displays)
        case .calmHeavyJobs:
            let c = calmCandidates()
            guard !c.isEmpty else {
                toast = Toast(ok: true, message: "No heavy background jobs to calm. What's busy now is macOS itself or apps you have open.")
                return
            }
            let names = c.prefix(5).map { "\($0.name) (\(Int($0.cpu))%)" }.joined(separator: ", ") + (c.count > 5 ? " and \(c.count - 5) more" : "")
            pending = Pending(title: "Calm \(c.count) heavy job\(c.count == 1 ? "" : "s")?",
                              message: "\(names). They keep running, but only on the efficiency cores, until you set them back to normal.", button: "Calm") { [weak self] in
                guard let self else { return }
                let before = self.probes(for: fix), done = self.slowDown(c)
                if !done.isEmpty { self.followUp(fix.info.title, before) }
                self.toast = Toast(ok: done.count == c.count, message: done.count == c.count ? "Slowed \(done.count) job\(done.count == 1 ? "" : "s"). Undo it in the list of slowed jobs." : "Slowed \(done.count) of \(c.count). The others had ended or macOS didn't allow it.")
            }
        case .slowApp(let key, _): if let a = app(key) { slow(a) }
        case .keepSlow(let key, let name):
            settings.calm.insert(key); settings.settled[key] = Date()
            followCalmRules()
            finish(fix.info.title, ActionResult(ok: true, message: "\(name) now runs on the efficiency cores whenever it isn't in front, also after a restart. You can stop that in Settings."))
        case .showLoginItems: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
        case .openAtLogin: finish(fix.info.title, setLogin(true))
        case .restartApp(let key, _):
            guard let a = app(key) else { return }
            let lost = a.hung ? "It has stopped responding, so it can't save anything. Unsaved work in it is lost." : "It's asked to quit, and may ask you to save first."
            pending = Pending(title: "Restart \(a.name)?", message: lost + quietNote(a.name), button: a.hung ? "Force restart" : "Restart", destructive: a.hung) { [weak self] in
                if a.hung { self?.mayForce.insert(key) } else { self?.mayForce.remove(key) }
                self?.perform(fix)
            }
        default:
            let i = fix.info
            guard let w = i.warning else { perform(fix); return }
            pending = Pending(title: i.title + "?", message: w + (i.needsPassword ? " macOS will ask for your password." : ""), button: fix.buttonVerb) { [weak self] in self?.perform(fix) }
        }
    }

    func perform(_ fix: Fix) {
        guard !busy.contains(fix) else { return }
        busy.insert(fix)
        let before = probes(for: fix)
        Task {
            var r: ActionResult
            switch fix {
            case .restartArk: r = await Actions.restartArk()
            case .restartCoreAudio: r = await Actions.restartCoreAudio()
            case .restartAllAudio: r = await Actions.restartAllAudio()
            case .restartSoundSource: r = await Actions.restartApp(bundleID: "com.rogueamoeba.soundsource", label: "SoundSource")
            case .restartWindowManager:
                r = await Actions.bounce("WindowManager", label: "Stage Manager")
                if r.ok { r.message = "Stage Manager restarted. It takes less than a second, so you may not have seen it." }
            case .restartDock: r = await Actions.bounce("Dock", label: "The Dock")
            case .restartScreenshots: r = await Screenshots.restart()
            case .turnOffJob(let label, _): r = await Actions.setJob(label, on: false)
            case .restartApp(let key, let name): if let a = app(key) { r = await restart(a) } else { r = ActionResult(ok: false, message: "\(name) isn't running.") }
            case .setRate48(let uid, let name):
                let got = await AudioProbe.setRate(uid: uid, to: 48_000)
                r = got == 48_000 ? ActionResult(ok: true, message: "\(name) now runs at 48 kHz.")
                    : ActionResult(ok: false, message: "\(name) didn't accept 48 kHz. Change it in Loopback instead.")
            case .calmHeavyJobs, .openAtLogin, .slowApp, .keepSlow, .showLoginItems, .showApps, .showProcesses, .showAudio, .showStage, .showDisplays, .showStorage, .showCaches, .showWeek, .showSpeed, .showTabs, .showDisk, .quitApp, .stopLeftover, .closeWindows: r = ActionResult(ok: true, message: "")
            }
            busy.remove(fix)
            finish(fix.info.title, r)
            if r.ok { followUp(fix.info.title, before) }
            if r.ok, case .turnOffJob(let label, _) = fix, let a = apps.first(where: { $0.jobs.contains(label) }) { settings.settled[a.id] = Date() }
            switch fix {
            case .setRate48, .restartCoreAudio, .restartAllAudio: await refreshAudio()
            case .turnOffJob: await refreshJobs(); await refreshLeftovers(); refreshSpeed()
            default: break
            }
        }
    }

    func finish(_ title: String, _ r: ActionResult) {
        toast = Toast(ok: r.ok, message: r.message)
        log(.action, title, r.message)
        // The panel closes when the password window appears, so the result has to reach you another way.
        if viewers == 0 { notifyResult?(title, r.message) }
    }

    // MARK: Screenshots

    func refreshScreenshots() async { screenshots = await Task.detached { Screenshots.read() }.value }

    func setInstantScreenshots(_ on: Bool) {
        let ok = Screenshots.setInstant(on)
        finish("Save screenshots right away: \(on ? "on" : "off")", ActionResult(ok: ok, message: !ok ? "macOS didn't save the setting." : on ? "Screenshots are now saved right away, without the preview in the corner." : "The preview in the corner is back. Screenshots are saved once it's gone."))
        Task { await refreshScreenshots() }
    }

    func saveScreenshotsToPictures() {
        let ok = Screenshots.setFolder(NSHomeDirectory() + "/Pictures")
        finish("Screenshot folder", ActionResult(ok: ok, message: ok ? "Screenshots are now saved in Pictures." : "macOS didn't save the setting."))
        Task { await refreshScreenshots() }
    }

    func setJob(_ job: Actions.JobState, on: Bool) {
        Task {
            let r = await Actions.setJob(job.id, on: on)
            finish(on ? "Turn on \(job.name)" : "Turn off \(job.name)", r)
            jobs = await Actions.jobStates(); refreshTips()
        }
    }

    private static let lagScript = NSHomeDirectory() + "/Library/Scripts/fw_lag.sh"
    static var canMarkLag: Bool { FileManager.default.isReadableFile(atPath: lagScript) }

    func markLag() {
        let script = Self.lagScript
        guard Self.canMarkLag else { toast = Toast(ok: false, message: "FreezeWatch's Mark Lag script isn't there."); return }
        log(.note, "You marked lag", procs.prefix(4).map { "\($0.name) \(Int($0.cpu))%" }.joined(separator: ", "))
        toast = Toast(ok: true, message: "Marked. FreezeWatch is saving the details of this moment.")
        Task { _ = await Shell.run("/bin/bash", [script, "marked in Defrost"], timeout: 240) }
    }

    // MARK: Single processes

    func isHeld(_ pid: Int32) -> HeldProcess? { held.first { $0.pid == pid } }
    func canTouch(_ p: ProcInfo) -> Bool { Policy.canTouch(p, myUID: getuid(), myPID: getpid()) }

    /// Returns the ids that were really slowed.
    @discardableResult
    private func slowDown(_ list: [ProcInfo]) -> Set<Int32> {
        var done: Set<Int32> = []
        for p in list { if case .some = hold(p, slow: true, pause: nil) { done.insert(p.pid) } }
        if !done.isEmpty { log(.action, "Slowed heavy jobs", list.filter { done.contains($0.pid) }.map(\.name).joined(separator: ", ")) }
        return done
    }

    private func hold(_ p: ProcInfo, slow: Bool?, pause: Bool?, app: String? = nil, appID: String? = nil) -> HeldProcess? {
        // The id may have been handed to another program since the list was drawn.
        guard canTouch(p), let path = executablePath(p.pid), path == p.exec else { return nil }
        var h = isHeld(p.pid) ?? HeldProcess(pid: p.pid, path: path, name: p.name, paused: false, slowed: false, app: app)
        if let appID { h.appID = appID }
        if let slow { guard Actions.setSlow(p.pid, slow) else { return nil }; h.slowed = slow }
        if let pause { guard Actions.setPaused(p.pid, pause) else { return nil }; h.paused = pause }
        held.removeAll { $0.pid == p.pid }
        if h.slowed || h.paused { held.append(h) }
        store.saveHeld(held)
        return h
    }

    func release(_ h: HeldProcess, quietly: Bool = false) {
        guard executablePath(h.pid) == h.path else { held.removeAll { $0.pid == h.pid }; store.saveHeld(held); return }
        var ok = true
        if h.paused { ok = Actions.setPaused(h.pid, false) && ok }
        if h.slowed { ok = Actions.setSlow(h.pid, false) && ok }
        if ok { held.removeAll { $0.pid == h.pid }; store.saveHeld(held) }
        if !quietly { finish("\(h.name) back to normal", ActionResult(ok: ok, message: ok ? "\(h.name) is back to normal." : "macOS didn't allow changing \(h.name).")) }
    }

    /// Undoes a whole group at once.
    func release(_ list: [HeldProcess]) {
        for h in list { release(h, quietly: true); if let i = ruleSlowed.firstIndex(of: h.pid) { ruleSlowed.remove(at: i) } }
        // Undoing a "slow whenever it isn't in front" app means you no longer want that.
        let ids = Set(list.map(\.pid)); for a in apps where settings.calm.contains(a.id) && !ids.isDisjoint(with: a.pids) { settings.calm.remove(a.id) }
        let left = held.filter { ids.contains($0.pid) }.count
        finish("Undo", ActionResult(ok: left == 0, message: left == 0 ? "Back to normal: \(Array(Set(list.map { $0.app ?? $0.name })).sorted().joined(separator: ", "))." : "macOS didn't allow changing \(left) of them."))
    }

    func request(_ op: ProcessOp, _ p: ProcInfo) {
        func go(_ title: String, _ done: String, _ work: () -> Bool) {
            let ok = work()
            finish(title, ActionResult(ok: ok, message: ok ? done : "Couldn't do that: \(p.name) has ended, or macOS didn't allow it."))
        }
        let quiet = quietNote(p.appName ?? p.name)
        switch op {
        case .slow: go("Slow down \(p.name)", "\(p.name) now runs only on the efficiency cores. Its CPU% may stay high, but it leaves the fast cores free.") { hold(p, slow: true, pause: nil) != nil }
        case .normal: go("Normal speed for \(p.name)", "\(p.name) is back to normal speed.") { spared.insert(p.pid); return hold(p, slow: false, pause: nil) != nil }
        case .resume: go("Resume \(p.name)", "\(p.name) is running again.") { hold(p, slow: nil, pause: false) != nil }
        case .pause:
            pending = Pending(title: "Pause \(p.name)?", message: "It freezes completely until you resume it. Network connections it has open may time out." + quiet, button: "Pause") { [weak self] in
                guard let self else { return }
                let ok = self.hold(p, slow: nil, pause: true) != nil
                self.finish("Pause \(p.name)", ActionResult(ok: ok, message: ok ? "\(p.name) is paused." : "Couldn't pause \(p.name)."))
            }
        case .quit, .forceQuit:
            let force = op == .forceQuit
            pending = Pending(title: "\(force ? "Force quit" : "Quit") \(p.name)?",
                              message: (force ? "It stops immediately, and anything it hasn't saved is lost." : "It's asked to quit, and may ask you to save first.") + quiet,
                              button: force ? "Force quit" : "Quit", destructive: force) { [weak self] in self?.end(p, force: force) }
        }
    }

    private func end(_ p: ProcInfo, force: Bool) {
        guard canTouch(p), executablePath(p.pid) == p.exec else { finish("Quit \(p.name)", ActionResult(ok: false, message: "\(p.name) has already ended.")); return }
        // A paused process can't react to being asked to quit.
        if let h = isHeld(p.pid), h.paused { _ = Actions.setPaused(p.pid, false) }
        if !force, let app = NSRunningApplication(processIdentifier: p.pid), app.activationPolicy == .regular { app.terminate() }
        else { kill(p.pid, force ? SIGKILL : SIGTERM) }
        Task {
            for _ in 0..<20 where executablePath(p.pid) == p.exec { try? await Task.sleep(for: .milliseconds(250)) }
            let gone = executablePath(p.pid) != p.exec
            finish("\(force ? "Force quit" : "Quit") \(p.name)", ActionResult(ok: gone, message: gone ? "\(p.name) has quit." : "\(p.name) is still running. It may be asking you to save, or you can force quit it."))
        }
    }

    private func restart(_ a: AppUsage) async -> ActionResult {
        let agreed = mayForce.remove(a.id) != nil
        return await Actions.restart(a, force: agreed && (app(a.id)?.hung ?? false))
    }

    private func quietNote(_ name: String) -> String { settings.protected.contains(name) && settings.quiet.contains(Date()) ? " It's a protected app, and these are your quiet hours." : "" }

    // MARK: Whole apps

    func app(_ key: String) -> AppUsage? { apps.first { $0.id == key } }
    func findings(for a: AppUsage) -> [Finding] { findings.filter { $0.app == a.id } }
    func isSlowed(_ a: AppUsage) -> Bool { held.contains { $0.slowed && a.pids.contains($0.pid) } }
    /// Apps with something to say about them come first, then the ones that take the most.
    var weighing: [AppUsage] {
        let flagged = Set(findings.map(\.app))
        return apps.filter { flagged.contains($0.id) } + apps.filter { !flagged.contains($0.id) }
    }
    /// Protection goes by the app's file name, which is also what single processes are checked against.
    private func protectionName(_ a: AppUsage) -> String { a.bundlePath.map { String(($0.split(separator: "/").last ?? "").dropLast(4)) } ?? a.name }
    func isProtected(_ a: AppUsage) -> Bool { settings.protected.contains(protectionName(a)) || settings.protected.contains(a.name) }
    func setProtected(_ a: AppUsage, _ on: Bool) {
        if on { settings.protected.insert(protectionName(a)) } else { settings.protected.subtract([protectionName(a), a.name]) }
        followCalmRules()
    }
    /// A readable name for an app id from the settings, also when that app isn't running.
    func appName(_ id: String) -> String {
        if let a = app(id) { return a.name }
        if id.hasSuffix(".app") { return String((id.split(separator: "/").last ?? "").dropLast(4)) }
        return String(id.split(separator: ":", maxSplits: 1).last ?? "").split(separator: "|").first.map(String.init) ?? id
    }
    func canSlow(_ a: AppUsage) -> Bool { a.kind != .macOS && a.pids.contains { table[$0].map(canTouch) ?? false } }
    /// With several copies running, only one would be opened again, without its document. So that isn't offered.
    func canRestart(_ a: AppUsage) -> Bool { a.kind != .macOS && a.copies == 1 && (a.bundlePath != nil || !a.jobs.isEmpty) && canSlow(a) }

    private func slowQuietly(_ a: AppUsage) -> Int { a.pids.compactMap { table[$0] }.filter { isHeld($0.pid)?.slowed != true && hold($0, slow: true, pause: nil, app: a.name, appID: a.id) != nil }.count }

    /// Apps start new helpers all the time, and those begin at full speed. This slows the ones of apps you slowed.
    func followSlowedApps() {
        spared.formIntersection(table.keys)
        let slow = Set(held.filter(\.slowed).compactMap(\.appID))
        guard !slow.isEmpty else { return }
        for a in apps where slow.contains(a.id) && a.kind != .macOS {
            for p in a.pids where isHeld(p) == nil && !spared.contains(p) { if let i = table[p] { _ = hold(i, slow: true, pause: nil, app: a.name, appID: a.id) } }
        }
    }

    func slow(_ a: AppUsage) {
        spared.subtract(a.pids)
        let before = probes([.load]), n = slowQuietly(a), ok = n > 0 || isSlowed(a)
        if n > 0 { followUp("Slow down \(a.name)", before) }
        finish("Slow down \(a.name)", ActionResult(ok: ok, message: ok ? "\(a.name) now runs only on the efficiency cores. Its CPU% may stay high, but it leaves the fast cores free." : "macOS didn't allow slowing \(a.name)."))
    }
    func unslow(_ a: AppUsage) {
        for h in held where a.pids.contains(h.pid) { release(h, quietly: true) }
        ruleSlowed.subtract(a.pids)
        settings.calm.remove(a.id)   // or it would be slowed again a moment later
        finish("\(a.name) back to normal", ActionResult(ok: !isSlowed(a), message: isSlowed(a) ? "macOS didn't allow changing all of \(a.name)." : "\(a.name) is back to normal speed."))
    }

    func quit(_ a: AppUsage, force: Bool) {
        let mine = a.pids.compactMap { table[$0] }.filter(canTouch)
        guard !mine.isEmpty else { return }
        let several = a.copies > 1 ? "\(a.copies) copies are running, and this ends all of them, also ones a script started. " : ""
        pending = Pending(title: "\(force ? "Force quit" : "Quit") \(a.copies > 1 ? "all copies of " : "")\(a.name)?", message: several + (force ? "It stops immediately, and anything it hasn't saved is lost." : "It's asked to quit, and may ask you to save first.") + (a.jobs.isEmpty ? "" : " It's started by a background job, so it may come back by itself.") + quietNote(a.name),
                          button: force ? "Force quit" : "Quit", destructive: force) { [weak self] in
            guard let self else { return }
            let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == a.bundlePath && a.bundlePath != nil }
            if a.copies > 1 {
                for p in mine where executablePath(p.pid) == p.exec && !mine.contains(where: { $0.pid == p.ppid }) {
                    if !force, let app = running.first(where: { $0.processIdentifier == p.pid && $0.activationPolicy == .regular }) { app.terminate() } else { kill(p.pid, force ? SIGKILL : SIGTERM) }
                }
            } else if let main = running.first(where: { $0.activationPolicy == .regular }) ?? running.first { _ = force ? main.forceTerminate() : main.terminate() }
            else { for p in mine where executablePath(p.pid) == p.exec { kill(p.pid, force ? SIGKILL : SIGTERM) } }
            Task {
                func left() -> Int { mine.filter { executablePath($0.pid) == $0.exec }.count }
                for _ in 0..<24 where left() > 0 { try? await Task.sleep(for: .milliseconds(250)) }
                let gone = left() == 0
                self.finish("\(force ? "Force quit" : "Quit") \(a.name)", ActionResult(ok: gone, message: gone ? "\(a.name) has quit." : "Part of \(a.name) is still running. It may be asking you to save, or have started again."))
            }
        }
    }

    func setCalm(_ a: AppUsage, _ on: Bool) {
        if on { settings.calm.insert(a.id) } else { settings.calm.remove(a.id) }
        log(.action, on ? "Keep \(a.name) slow in the background" : "Stop slowing \(a.name) in the background", "")
        followCalmRules()
    }
    func setIgnored(_ a: AppUsage, _ on: Bool) { if on { settings.ignored.insert(a.id); findings.removeAll { $0.app == a.id } } else { settings.ignored.remove(a.id) } }

    /// Slows the chosen apps while something else is in front, and gives them full speed the moment they're used.
    func followCalmRules() {
        guard !settings.calm.isEmpty || !ruleSlowed.isEmpty else { return }
        let front = NSWorkspace.shared.frontmostApplication?.bundleURL?.path
        for a in apps {
            let mine = ruleSlowed.intersection(a.pids)
            if settings.calm.contains(a.id), a.bundlePath != front, !isProtected(a) {
                for p in a.pids where isHeld(p) == nil { if let i = table[p], hold(i, slow: true, pause: nil, app: a.name) != nil { ruleSlowed.insert(p) } }
            } else if !mine.isEmpty {
                for h in held where mine.contains(h.pid) { release(h, quietly: true) }
                ruleSlowed.subtract(mine)
            }
        }
        ruleSlowed = ruleSlowed.filter { isHeld($0) != nil }
    }

    // MARK: The Defrost button. It makes a plan, you tick what should happen, and only then does anything change.

    func makePlan() {
        var out: [PlanItem] = []
        if let i = issues.first(where: { $0.id == "ark" }) {
            out.append(PlanItem(id: "ark", title: "Restart the audio helper", detail: i.detail + " Sound may cut out for a few seconds.", on: true) { await Actions.restartArk() })
        }
        let heavy = Dictionary(grouping: calmCandidates()) { p in apps.first { $0.pids.contains(p.pid) }?.name ?? p.name }
        for (name, list) in heavy.sorted(by: { $0.value.map(\.cpu).reduce(0, +) > $1.value.map(\.cpu).reduce(0, +) }).prefix(6) {
            out.append(PlanItem(id: "slow:\(name)", title: "Slow down \(name)", detail: "\(Int(list.map(\.cpu).reduce(0, +)))% CPU. It keeps running on the efficiency cores, and you can undo it.", on: true) { [weak self] in
                let n = self?.slowDown(list).count ?? 0
                return ActionResult(ok: n > 0, message: n > 0 ? "\(name) slowed." : "\(name) had already ended.")
            })
        }
        for a in apps where a.kind != .macOS && !isProtected(a) && !settings.ignored.contains(a.id) {
            let f = findings(for: a)
            // An open app may be doing exactly what you asked it to, so this is only a suggestion.
            if a.kind == .app, !a.front, canSlow(a), !isSlowed(a), let c = f.first(where: { $0.kind == .cpu || $0.kind == .bursts }) {
                out.append(PlanItem(id: "slowapp:\(a.id)", title: "Slow down \(a.name)", detail: c.text + ". It's open, so it will feel slower until you undo it.", on: false) { [weak self] in
                    let n = self?.slowQuietly(a) ?? 0
                    return ActionResult(ok: n > 0, message: n > 0 ? "\(a.name) slowed." : "macOS didn't allow slowing \(a.name).")
                })
            }
            if f.contains(where: { $0.kind == .hung }), a.bundlePath != nil, a.copies == 1 {
                out.append(PlanItem(id: "restart:\(a.id)", title: "Force restart \(a.name)", detail: "It isn't responding. Unsaved work in it is lost.", on: false) { [weak self] in
                    self?.mayForce.insert(a.id)
                    return await self?.restart(a) ?? ActionResult(ok: false, message: "")
                })
            } else if let m = f.first(where: { $0.kind == .memory || $0.kind == .leak }), canRestart(a), !a.front {
                out.append(PlanItem(id: "restart:\(a.id)", title: "Restart \(a.name)", detail: m.text + (m.text.hasSuffix(".") ? "" : ".") + " It may ask you to save first.", on: a.kind == .agent) { await Actions.restart(a, force: false) })
            }
            if let job = a.jobs.first(where: { j in jobs.first { $0.id == j }?.system == false }), let c = f.first(where: { $0.kind == .cpu }) {
                out.append(PlanItem(id: "job:\(job)", title: "Turn off \(jobs.first { $0.id == job }?.name ?? a.name)", detail: c.text + ". Stays off until you turn it back on under Background jobs.", on: false) { [weak self] in
                    let r = await Actions.setJob(job, on: false); await self?.refreshJobs(); return r
                })
            }
        }
        if settings.clearCaches {
            let list = routineCaches
            if !list.isEmpty {
                let names = list.prefix(4).map(\.name).joined(separator: ", ") + (list.count > 4 ? " and \(list.count - 4) more" : "")
                out.append(PlanItem(id: "caches", title: "Clear up to \(CulpritEngine.gb(list.map(\.mb).reduce(0, +))) of caches", detail: "\(names). Deleted right away. The apps make them again when needed.", on: true) { [weak self] in
                    await self?.emptyCaches(list) ?? ActionResult(ok: false, message: "")
                })
            }
        }
        if settings.clearMemory {
            out.append(PlanItem(id: "memory", title: "Clear file copies from memory", detail: "macOS keeps files you used in memory. More memory shows as free afterwards, but files open slower at first. macOS asks for your password.", on: true) { await Actions.purgeMemory() })
        }
        if out.isEmpty { toast = Toast(ok: true, message: "Nothing to defrost. No app is stuck, and nothing in the background is taking much.") } else { toast = nil; plan = out }
    }

    func runPlan() {
        guard let chosen = plan?.filter(\.on) else { return }
        plan = nil
        guard !chosen.isEmpty else { return }
        defrosting = true
        // Clearing files doesn't change how busy the Mac is, so there's nothing to compare after only that.
        let before = chosen.contains { !["caches", "memory"].contains($0.id) } ? probes([.load] + (chosen.contains { $0.id == "ark" } ? [.helper] : [])) : []
        Task {
            var bad: [String] = [], said = ""
            for i in chosen {
                let r = await i.run()
                log(.action, i.title, r.message)
                said = r.message
                if !r.ok { bad.append(r.message) }
            }
            defrosting = false
            let done = chosen.count - bad.count
            if done > 0 { followUp("Defrost", before) }
            let text = chosen.count == 1 && bad.isEmpty ? said : bad.isEmpty ? "Done: \(chosen.map(\.title).joined(separator: ", "))." : "\(done) of \(chosen.count) done. " + bad.joined(separator: " ")
            toast = Toast(ok: bad.isEmpty, message: text)
            if viewers == 0 { notifyResult?("Defrosted", text) }
        }
    }

    // MARK: Checkup: things that don't show in any live number

    func runCheckup() async {
        async let reports = store.systemReports()
        async let extensions = Shell.run("/usr/bin/systemextensionsctl", ["list"], timeout: 10)
        await refreshJobs()
        guard let r = reading else { return }
        var out: [CheckItem] = []
        func add(_ id: String, _ s: Severity, _ t: String, _ d: String, _ f: [Fix] = []) { out.append(CheckItem(id: id, severity: s, title: t, detail: d, fixes: f)) }

        let bad = SystemReport.offenders(await reports, since: Date().addingTimeInterval(-7 * 86400))
        offenders = bad
        let often = bad.filter { $0.total >= 3 }
        add("reports", often.isEmpty ? .ok : .tip, often.isEmpty ? "No app keeps getting into trouble" : "\(often.count) program\(often.count == 1 ? "" : "s") keep\(often.count == 1 ? "s" : "") getting into trouble",
            often.isEmpty ? "macOS filed no more than two reports about any program in the last 7 days." : "macOS filed at least three reports about each in the last 7 days. The list is below.")

        if let free = r.diskFreeGB { let low = free < max(20, r.diskTotalGB * 0.08); add("disk", low ? .warning : .ok, low ? "The disk is getting full" : "Enough disk space", "\(Int(free)) of \(Int(r.diskTotalGB)) GB is free.", low ? [.showDisk, .showCaches, .showStorage] : []) }
        if cachesAt != nil { let mb = cacheTotal, much = mb > 20 * 1024; add("caches", much ? .tip : .ok, much ? "Caches take up a lot of space" : "Caches are a normal size", "\(CulpritEngine.gb(mb)) in all." + (much ? " Apps make them again when needed, so clearing them frees space for a while. It doesn't make a Mac with a free disk faster." : ""), much ? [.showCaches] : []) }
        let up = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9 / 86400
        add("uptime", up > 14 ? .tip : .ok, up > 14 ? "Not restarted for \(Int(up)) days" : "Restarted recently", up > 14 ? "Small leaks in macOS and in apps add up. A restart clears them all at once." : "The Mac has been on for \(up < 2 ? "\(Int(up * 24)) hours" : "\(Int(up)) days").")
        add("swap", r.swapMB > r.ramMB * 0.25 ? .warning : .ok, r.swapMB > r.ramMB * 0.25 ? "A lot of memory is swapped to disk" : "Memory is fine", "\(CulpritEngine.gb(r.swapMB)) swapped, \(Int(r.memFree))% of memory free.", r.swapMB > r.ramMB * 0.25 ? [.showApps] : [])
        let intel = apps.filter(\.intel).map(\.name)
        add("intel", intel.isEmpty ? .ok : .tip, intel.isEmpty ? "Every open app is made for Apple silicon" : "\(intel.count) app\(intel.count == 1 ? " is" : "s are") made for Intel Macs", intel.isEmpty ? "None has to be translated while it runs." : "macOS translates \(intel.joined(separator: ", ")) while running. Look for a newer version.")
        if ProcessInfo.processInfo.isLowPowerModeEnabled { add("lowpower", .tip, "Low Power Mode is on", "macOS runs the processor slower to save energy. You can change it in System Settings, Battery.") }
        if r.thermal >= 1 { add("heat", r.thermal >= 2 ? .warning : .tip, "The Mac is warm", "macOS is starting to limit speed. Check that the vents are free.") }

        let on = jobs.filter(\.on), failing = on.filter(\.failing)
        add("jobs", on.count > 25 ? .tip : .ok, "\(on.count) background jobs that didn't come with macOS", "\(on.filter(\.running).count) of them are running now. Most start by themselves when you log in. You can switch off the ones you don't need under Background jobs.")
        if !failing.isEmpty { add("failing", .tip, "\(failing.count) background job\(failing.count == 1 ? "" : "s") ended with an error", failing.map(\.name).joined(separator: ", ") + ". A job that fails and is started again and again wastes time.") }
        let ext = await extensions.out.split(separator: "\n").filter { $0.contains("[activated enabled]") }.compactMap { $0.split(separator: "\t").dropLast().last.map(String.init) }
        if !ext.isEmpty { add("extensions", .ok, "\(ext.count) system extension\(ext.count == 1 ? "" : "s")", ext.joined(separator: ", ") + ". They work inside macOS all the time, so remove any you don't use.") }
        add("windows", windows.total >= 500 ? .tip : .ok, "\(windows.total) windows, \(windows.onScreen) on screen", windows.total >= 500 ? "Most windows: \(windows.owners.prefix(4).map { "\($0.name) \($0.count)" }.joined(separator: ", ")). Every window, hidden ones too, is work for the part of macOS that draws the screen." : "That's a normal number.", windows.total >= 500 ? [.showStage] : [])
        let px = displays.map(\.megapixels).reduce(0, +)
        add("displays", px > 30 ? .tip : .ok, "\(displays.count) display\(displays.count == 1 ? "" : "s"), \(Int(px.rounded())) megapixels", px > 30 ? "That's a lot to redraw. Side displays at 1x need a quarter of the pixels." : "That's a normal amount to draw.", px > 30 ? [.showDisplays] : [])
        if !AppContext.canSeeHangs { add("hangs", .tip, "Defrost can't see stuck apps on this version of macOS", "Everything else works.") }
        checkup = out.sorted { $0.severity > $1.severity }
        checkedAt = Date()
    }

    // MARK: Caches. They're measured every 6 hours, and cleared when you ask or when you've switched that on.

    var cacheTotal: Double { caches.map(\.mb).reduce(0, +) }
    var pickedCaches: [CacheItem] { caches.filter { cachePicks.contains($0.id) && $0.canClear } }
    var cacheGrowth: (since: Date, mb: [String: Double])? { CacheSample.growth(cacheSamples, now: caches, at: Date()) }
    private func isProtected(_ i: CacheItem) -> Bool { settings.protected.contains { i.owners.contains(CacheCatalog.plain($0)) || i.id.hasPrefix(CacheCatalog.plain($0)) } }

    func measureCaches() async {
        guard !measuringCaches, clearing == nil else { return }
        measuringCaches = true
        defer { measuringCaches = false }
        let first = cachesAt == nil, known = Set(caches.map(\.id)), found = await CacheDisk.measure(cacheRoots)
        caches = CacheDisk.mark(found, await CacheDisk.running())
        cachesAt = Date()
        // What you ticked or unticked stays that way.
        cachePicks.formUnion(caches.filter { (first || !known.contains($0.id)) && $0.routine && $0.mb >= 10 && !isProtected($0) && !settings.keepCaches.contains($0.id) }.map(\.id))
        noteCacheSizes()
    }

    /// Looks again at what is in use, without measuring.
    func recheckCaches() async { let r = await CacheDisk.running(); if clearing == nil { caches = CacheDisk.mark(caches, r) } }

    private func noteCacheSizes() {
        let s = CacheSample(date: Date(), mb: cacheTotal.rounded(), items: Dictionary(caches.filter { $0.mb >= 10 }.map { ($0.id, $0.mb.rounded()) }, uniquingKeysWith: { a, _ in a }), freeGB: reading?.diskFreeGB)
        cacheSamples.append(s)
        store.append(s, to: "caches.jsonl")
    }

    func requestClearCaches() {
        let list = pickedCaches
        guard !list.isEmpty, clearing == nil else { return }
        let mb = list.map(\.mb).reduce(0, +), notes = list.filter { !$0.routine }.map { "\($0.name): \($0.note ?? "")" }
        pending = Pending(title: "Clear up to \(CulpritEngine.gb(mb)) from \(list.count) cache\(list.count == 1 ? "" : "s")?",
                          message: "They're deleted right away, not moved to the Trash. The apps make them again, so they may start slower the first time. Logins and settings aren't in here." + (notes.isEmpty ? "" : "\n" + notes.joined(separator: "\n")),
                          button: "Clear", destructive: true) { [weak self] in Task { await self?.clearCaches(list) } }
    }

    func clearCaches(_ list: [CacheItem]) async { finish("Clear caches", await emptyCaches(list)) }

    func setKeepCache(_ i: CacheItem, _ on: Bool) {
        if on { settings.keepCaches.insert(i.id); cachePicks.remove(i.id) } else { settings.keepCaches.remove(i.id) }
    }

    private func emptyCaches(_ list: [CacheItem]) async -> ActionResult {
        guard clearing == nil else { return ActionResult(ok: false, message: "Caches are already being cleared.") }
        clearing = list.first?.name ?? ""
        var freed = 0.0, done: [String] = [], skipped: [String] = [], partly: [String] = []
        for i in list {
            clearing = i.name
            // An app may have been opened since the list was drawn, or while the one before was being cleared.
            guard let now = CacheDisk.mark([i], await CacheDisk.running()).first, now.canClear else { skipped.append(i.name); continue }
            let r = await CacheDisk.clear(i, cacheRoots)
            freed += r.freed
            if r.refused || r.left > 0 { partly.append(i.name) } else { done.append(i.name) }
            if let n = caches.firstIndex(where: { $0.id == i.id }) { caches[n].mb = max(0, caches[n].mb - r.freed) }
        }
        clearing = nil
        noteCacheSizes()
        var text = "Cleared \(CulpritEngine.gb(freed)) from \(done.count + partly.count) cache\(done.count + partly.count == 1 ? "" : "s")."
        if !skipped.isEmpty { text += " Left alone because in use: \(skipped.joined(separator: ", "))." }
        if !partly.isEmpty { text += " Some files couldn't be deleted: \(partly.joined(separator: ", "))." }
        await recheckCaches()
        return ActionResult(ok: skipped.isEmpty && partly.isEmpty, message: text)
    }

    // MARK: Displays. A change undoes itself after 15 seconds unless it's kept, like in System Settings.

    func setSharp(_ d: DisplayInfo, _ sharp: Bool) {
        guard trial == nil, let old = CGDisplayCopyDisplayMode(d.id), let new = Displays.twin(d.id, sharp: sharp) else { return }
        guard Displays.apply(new, to: d.id, permanently: false) else { finish(d.name, ActionResult(ok: false, message: "\(d.name) didn't accept the change.")); return }
        trial = DisplayTrial(id: d.id, name: d.name, previous: old, secondsLeft: 15)
        trialTimer = Task { [weak self] in
            while let self, let t = self.trial, t.secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                self.trial?.secondsLeft -= 1
            }
            self?.endTrial(keep: false)
        }
    }

    func endTrial(keep: Bool) {
        guard let t = trial else { return }
        trialTimer?.cancel(); trial = nil
        let mode = keep ? CGDisplayCopyDisplayMode(t.id) : t.previous
        let ok = mode.map { Displays.apply($0, to: t.id, permanently: keep) } ?? false
        refreshDisplays()
        finish("\(t.name) resolution", ActionResult(ok: ok, message: ok ? (keep ? "Kept the new setting for \(t.name)." : "\(t.name) is back to how it was.") : "\(t.name) didn't accept the change. Check it in System Settings."))
    }

    // MARK: Fixed states for screenshots

    func loadSample(table: [Int32: ProcInfo], leftovers: [Leftover]) { self.table = table; self.leftovers = leftovers }
    func loadSample(screenshots: ScreenshotState) { self.screenshots = screenshots }
    func loadSample(caches: [CacheItem], samples: [CacheSample]) {
        self.caches = caches; cacheSamples = samples; cachesAt = Date(); cachePicks = Set(caches.filter { $0.routine && $0.mb >= 10 }.map(\.id))
    }

    func loadSample(reading: Reading, live: [Reading], procs: [ProcInfo], table: [Int32: ProcInfo], apps: [AppUsage], findings: [Finding], issues: [Issue], held: [HeldProcess], events: [TimelineEvent], repeaters: [RepeatOffender] = []) {
        self.repeaters = repeaters
        self.reading = reading; self.live = live; self.procs = procs; self.table = table; self.apps = apps; self.findings = findings; self.issues = issues; self.held = held; self.events = events
    }
}

extension Fix {
    var buttonVerb: String {
        switch self {
        case .turnOffJob: "Turn off"
        case .setRate48: "Change"
        default: "Restart"
        }
    }
}

/// The name an app shows to you, which can differ from its file name.
@MainActor
enum AppNames {
    private static var cache: [String: String?] = [:]
    private static var icons: [String: NSImage] = [:]
    static func pretty(_ bundle: String) -> String? {
        if let c = cache[bundle] { return c }
        let i = Bundle(path: bundle)?.infoDictionary
        let n = [i?["CFBundleDisplayName"], i?["CFBundleName"]].compactMap { $0 as? String }.first { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "_", with: " ") }
        cache[bundle] = n
        return n
    }
    static func icon(_ bundle: String) -> NSImage {
        if let i = icons[bundle] { return i }
        let i = NSWorkspace.shared.icon(forFile: bundle); i.size = NSSize(width: 32, height: 32); icons[bundle] = i
        return i
    }
}
