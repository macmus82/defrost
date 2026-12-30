import AppKit
import DefrostCore
import SwiftUI

/// Not a public call, but the only way to know which window on the screen an accessibility element stands for.
@_silgen_name("_AXUIElementGetWindow") private func windowNumber(_ e: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Closes single windows the way you would, by pressing their close button, so an app can still ask you to save.
/// macOS allows this only after you've said yes to it under Accessibility.
enum AppWindows {
    struct Open { var id: CGWindowID; var title: String; var element: AXUIElement }
    static var allowed: Bool { AXIsProcessTrusted() }
    static func ask() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    private static func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }

    static func list(_ pid: Int32) -> [Open] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 2)   // a stuck app must not hold up Defrost
        return ((value(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []).compactMap { w in
            var id: CGWindowID = 0
            guard windowNumber(w, &id) == .success, id != 0 else { return nil }
            return Open(id: id, title: value(w, kAXTitleAttribute) as? String ?? "", element: w)
        }
    }
    /// True when the app accepted the click. Whether the window really went away is checked afterwards.
    static func close(_ w: Open) -> Bool {
        guard let b = value(w.element, kAXCloseButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() else { return false }
        return AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) == .success
    }
}

enum ProcessAge {
    /// Seconds since a process started.
    static func of(_ pid: Int32) -> Double? {
        var i = proc_bsdinfo(), n = Int32(MemoryLayout<proc_bsdinfo>.size)
        n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &i, n)
        return n > 0 ? Date().timeIntervalSince1970 - Double(i.pbi_start_tvsec) : nil
    }
}

extension Monitor {
    // MARK: Ways to speed up. All of these are only suggestions: nothing here closes, quits or switches off anything by itself.

    /// Runs with every look, so it only notes what is in front.
    func noteUse() {
        let front = NSWorkspace.shared.frontmostApplication
        usageLog.note(front: front?.bundleURL?.path, window: front.flatMap { windows.front[$0.processIdentifier] }, alive: windows.ids, at: Date())
        if Date().timeIntervalSince(usageSaved) >= 300 { saveUse() }
    }
    func saveUse() {
        usageSaved = Date()
        usageLog.forgetApps(notIn: Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path }))
        store.saveUsage(usageLog)
    }

    /// Runs once a minute.
    func refreshSpeed() {
        let now = Date(), mine = apps.filter { $0.kind != .macOS && !settings.ignored.contains($0.id) && !isProtected($0) && canSlow($0) }
        var out: [Issue] = []
        func add(_ kind: SpeedKind, _ id: String, _ title: String, _ detail: String, _ fixes: [Fix]) {
            let key = "\(kind.rawValue):\(id)"
            if !settings.hiddenTips.contains(key) { out.append(Issue(id: key, severity: .tip, title: title, detail: detail, fixes: fixes, since: now, app: id)) }
        }
        var told: Set<String> = []
        for a in mine {
            let restart: [Fix] = canRestart(a) ? [.restartApp(key: a.id, name: a.name)] : []
            if let c = habits.climbs[a.id], a.memMB >= c.to * 0.85 {
                told.insert(a.id)
                add(.memory, a.id, "\(a.name) keeps growing", "Its memory went from \(CulpritEngine.gb(c.from)) to \(CulpritEngine.gb(a.memMB)) in about \(c.hours) hours. A restart gives that back.", restart + [.showApps])
            } else if let f = findings.first(where: { $0.app == a.id && $0.kind == .leak }) {
                told.insert(a.id)
                add(.memory, a.id, "\(a.name) keeps growing", f.text + ". A restart gives that back.", restart + [.showApps])
            } else if let t = habits.unusual(a, recentCPU: culprits.backgroundCPU(a.id, at: now)) {
                told.insert(a.id)
                add(.unusual, a.id, "\(a.name) takes more than usual", t, restart + [.slowApp(key: a.id, name: a.name)])
            }
        }
        let launched = Dictionary(NSWorkspace.shared.runningApplications.compactMap { a in a.bundleURL.map { ($0.path, a.launchDate) } }, uniquingKeysWith: { a, _ in a })
        var idle: [(app: AppUsage, days: Double)] = []
        for a in mine where a.kind == .app && !a.front && !told.contains(a.id) && (a.memMB >= 500 || a.allCPU >= 5) {
            let started: Date? = launched[a.id] ?? nil
            let days = usageLog.idleDays(a.id, launched: started, now: now)
            if days >= UsageLog.idleDays { idle.append((app: a, days: days)) }
        }
        idle.sort { $0.app.memMB > $1.app.memMB }
        for (a, days) in idle.prefix(5) { add(.forgotten, a.id, "\(a.name) hasn't been used for \(Int(days)) days", "It's still open and holds \(CulpritEngine.gb(a.memMB))\(a.allCPU >= 5 ? ", using \(Int(a.allCPU))% CPU" : "").", [.quitApp(key: a.id, name: a.name)]) }
        for l in leftovers { add(.leftover, l.id, "\(l.name) left something running", (l.deleted ? "Its files are gone from the disk, but" : "The app is closed, but") + " \(l.pids.count == 1 ? "a helper still runs" : "\(l.pids.count) helpers still run") and hold\(l.pids.count == 1 ? "s" : "") \(CulpritEngine.gb(l.memMB)).", [.stopLeftover(key: l.id, name: l.name)]) }
        for (id, w) in usageLog.oldWindows(now: now).sorted(by: { ($0.value.count, $1.key) > ($1.value.count, $0.key) }) where w.count >= 2 || windows.total >= 500 {
            let name = appName(id)
            add(.windows, id, "\(w.count) \(name) window\(w.count == 1 ? "" : "s") not used for 3 days", "Every open window is something more to keep in memory and draw.", [.closeWindows(key: id, name: name)])
        }
        let spare = spareTabs
        for b in browsers {
            let mine = spare.filter { $0.tab.browser == b.id }, copies = mine.filter { $0.why == .copy }.count, old = mine.count - copies
            guard old >= 5 || copies >= 3 else { continue }
            let what = [old > 0 ? "\(old) you haven't looked at for 3 days" : nil, copies > 0 ? "\(copies) that \(copies == 1 ? "is" : "are") open twice" : nil].compactMap { $0 }.joined(separator: " and ")
            add(.tabs, b.id, "\(mine.count) \(b.name) tabs could go", "Of \(b.tabs.count) tabs, \(what).", [.showTabs])
        }
        if let d = diskDays, d <= 14 { add(.disk, "full", "The disk is filling up", "At this pace it's nearly full in about \(max(1, Int(d.rounded()))) day\(d.rounded() <= 1 ? "" : "s"). A full disk slows everything down.", [.showDisk, .showCaches]) }
        if let s = startup.first(where: { $0.heavy && $0.job != nil }), let j = s.job { add(.startup, j, "\(s.name) runs from the moment you log in", "\(s.cost). Turn it off if you don't need it.", [.turnOffJob(label: j, name: s.name)]) }
        if out != suggestions { suggestions = out }
        if demand.ahead, !issues.contains(where: { $0.id == "load" }), !settings.autoDefrost || settings.quiet.contains(now) || !settings.autoCalm, !calmCandidates().isEmpty {
            suggestions.insert(Issue(id: "ahead", severity: .tip, title: "A lot is starting at once", detail: "The load is heading for \(Int(demand.demand)) on \(reading?.cores ?? 0) cores.", fixes: [.calmHeavyJobs], since: now), at: 0)
        }
    }

    func refreshLeftovers() async {
        let list = await Shell.run("/bin/launchctl", ["list"])
        guard list.ok else { leftovers = []; return }   // without the list, a job that belongs there would look left behind
        let managed = Set(Launchctl.parseList(list.out).values.compactMap(\.pid)), t = table
        leftovers = await Task.detached(priority: .utility) {
            Leftover.find(t, managed: managed, myUID: getuid(), myPID: getpid(), old: { (ProcessAge.of($0) ?? 0) >= 600 }, exists: { FileManager.default.fileExists(atPath: $0) })
        }.value.filter { l in !settings.protected.contains(l.name) && !settings.ignored.contains(l.id) }
        refreshStartup()
    }

    private func refreshStartup() {
        var out: [StartupItem] = [], seen: Set<Int32> = []
        for j in jobs where j.atLogin && !j.system {
            guard let p = j.pid, let i = table[p], Policy.canTouch(i, myUID: getuid(), myPID: getpid()) else { continue }
            let c = StartupItem.cost(of: [p], in: table, age: ProcessAge.of); seen.insert(p)
            out.append(StartupItem(id: "job:" + j.id, name: j.name, cpu: c.cpu, memMB: c.memMB, job: j.id))
        }
        // An app that was there within three minutes of your first process came with the login, or was opened again after a restart.
        let me = getuid(), login = table.values.filter { $0.uid == me && $0.ppid == 1 }.compactMap { ProcessAge.of($0.pid) }.max() ?? 0
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy != .prohibited && a.processIdentifier != getpid() && !seen.contains(a.processIdentifier) {
            // Parts of macOS start too, but there's nothing to choose about them. An app started by a job is already counted there.
            guard let b = a.bundleURL?.path, !b.hasPrefix("/System/"), !startedBy(seen, a.processIdentifier), let u = app(b), u.kind != .macOS, let age = ProcessAge.of(a.processIdentifier), login - age <= 180 else { continue }
            let c = StartupItem.cost(of: [a.processIdentifier], in: table, age: ProcessAge.of)
            // What macOS starts for an app isn't its child, so the app's own total can be larger.
            if !out.contains(where: { $0.id == "app:" + b }) { out.append(StartupItem(id: "app:" + b, name: u.name, cpu: c.cpu, memMB: max(c.memMB, u.memMB), job: nil)) }
        }
        startup = out.sorted { ($0.weight, $1.name) > ($1.weight, $0.name) }
    }

    private func startedBy(_ jobs: Set<Int32>, _ pid: Int32) -> Bool {
        var p = pid
        for _ in 0..<20 { if jobs.contains(p) { return true }; guard let i = table[p], i.ppid > 1 else { return false }; p = i.ppid }
        return false
    }

    /// Learns what's normal for each app from the last week.
    func refreshHabits() async {
        let m = await store.ownAppMinutes(days: 7)
        habits = await Task.detached(priority: .utility) { Habits(m, now: Date()) }.value
        learned = Date()
    }

    func stopLeftover(_ key: String, _ name: String) {
        guard let l = leftovers.first(where: { $0.id == key }) else { return }
        pending = Pending(title: "Stop what \(name) left running?", message: "\(l.pids.count == 1 ? "One helper is" : "\(l.pids.count) helpers are") asked to end. \(l.deleted ? "The app itself is no longer there." : "If you open \(name) again, it starts them again.")", button: "Stop") { [weak self] in
            guard let self else { return }
            let mine = l.pids.compactMap { self.table[$0] }.filter { self.canTouch($0) && executablePath($0.pid) == $0.exec }
            for p in mine { kill(p.pid, SIGTERM) }
            Task {
                func left() -> Int { mine.filter { executablePath($0.pid) == $0.exec }.count }
                for _ in 0..<20 where left() > 0 { try? await Task.sleep(for: .milliseconds(250)) }
                self.leftovers.removeAll { $0.id == key && left() == 0 }
                self.finish("Stop what \(name) left running", ActionResult(ok: left() == 0, message: left() == 0 ? "Stopped. That frees \(CulpritEngine.gb(l.memMB))." : "\(left()) of \(mine.count) didn't end."))
                self.refreshSpeed()
            }
        }
    }

    func closeOldWindows(_ key: String, _ name: String) {
        guard AppWindows.allowed else {
            pending = Pending(title: "Let Defrost close windows?", message: "macOS asks for your permission first, under Privacy & Security, Accessibility. Defrost uses it only to press the close button of windows you agreed to close. After allowing it, press the button here again.", button: "Continue") { AppWindows.ask() }
            return
        }
        let old = Set(usageLog.oldWindows(now: Date())[key] ?? []), pids = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == key }.map(\.processIdentifier)
        Task {
            let all = await Self.windows(of: pids).filter { old.contains($0.id) }
            guard !all.isEmpty else { toast = Toast(ok: false, message: "macOS doesn't show these windows right now. They may be on another desktop. Go there and try again."); return }
            let titles = all.prefix(6).map { "“\($0.title.isEmpty ? "Untitled" : String($0.title.prefix(60)))”" }.joined(separator: ", ") + (all.count > 6 ? " and \(all.count - 6) more" : "")
            pending = Pending(title: "Close \(all.count) \(name) window\(all.count == 1 ? "" : "s")?", message: "\(titles). \(name) may ask you to save first.", button: "Close") { [weak self] in
                Task {
                    guard let self else { return }
                    let closed = await self.closeWindows(all.map(\.id), pids)
                    self.finish("Close \(name) windows", ActionResult(ok: closed == all.count, message: closed == all.count ? "Closed \(closed) window\(closed == 1 ? "" : "s")." : "Closed \(closed) of \(all.count). \(name) may be asking you to save."))
                    self.refreshSpeed()
                }
            }
        }
    }

    /// Returns how many are gone afterwards.
    func closeWindows(_ ids: [CGWindowID], _ pids: [Int32]) async -> Int {
        for w in await Self.windows(of: pids) where ids.contains(w.id) { _ = AppWindows.close(w) }
        try? await Task.sleep(for: .seconds(1))
        let left = Set(await Self.windows(of: pids).map(\.id)), gone = ids.filter { !left.contains($0) }
        for i in gone { usageLog.windows[i] = nil }
        return gone.count
    }
    /// Off the main thread, because an app can take its time to answer. Defrost's own windows can only be asked for on it.
    private static func windows(of pids: [Int32]) async -> [AppWindows.Open] {
        if pids == [getpid()] { return AppWindows.list(getpid()) }
        nonisolated(unsafe) var out: [AppWindows.Open] = []
        await Task.detached { out = pids.flatMap(AppWindows.list) }.value
        return out
    }
}

enum SpeedKind: String, CaseIterable, Identifiable {
    case memory, unusual, forgotten, leftover, windows, tabs, disk, startup
    var id: String { rawValue }
}

/// The first few suggestions, for the panel and the overview.
struct SpeedTips: View {
    @Environment(Monitor.self) private var monitor
    var limit: Int
    var body: some View {
        // The card about an app that keeps coming back already offers to turn off its job.
        let asked = Set(monitor.repeaters.flatMap { monitor.app($0.app)?.jobs ?? [] })
        let all = monitor.suggestions.filter { !(($0.app).map(asked.contains) ?? false) } + monitor.tips
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text("Ways to speed up").font(.headline); Spacer(); Button(all.count > limit ? "All \(all.count)" : "More") { monitor.openDashboard?(.speed) }.buttonStyle(.link) }
                ForEach(all.prefix(limit)) { IssueCard(issue: $0) }
            }
        }
    }
}

// MARK: Page

struct SpeedPage: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        let s = monitor.suggestions + monitor.tips
        VStack(alignment: .leading, spacing: 16) {
            Text(s.isEmpty ? "Nothing to speed up right now" : "\(s.count) thing\(s.count == 1 ? "" : "s") that would lighten the load").font(.title2.weight(.semibold))
            ForEach(s) { IssueCard(issue: $0) }
            SectionTitle("What Defrost looks for")
            Card(padding: 8) {
                VStack(spacing: 0) {
                    ForEach(Array(looks.enumerated()), id: \.offset) { i, l in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: l.symbol).foregroundStyle(Color.data).frame(width: 20).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) { Text(l.title); Text(l.state).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                            Spacer(minLength: 0)
                        }.padding(8)
                        if i < looks.count - 1 { Divider().opacity(0.5) }
                    }
                }
            }
            SectionTitle("Starts with your Mac", note: monitor.startup.isEmpty ? nil : "since the last login, heaviest first")
            if monitor.startup.isEmpty { Text("Looking…").foregroundStyle(.secondary) } else {
                Card(padding: 8) {
                    VStack(spacing: 0) {
                        ForEach(monitor.startup.prefix(15)) { i in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 1) { Text(i.name).lineLimit(1); Text(i.cost).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                                Spacer(minLength: 8)
                                if let j = i.job { Button("Turn off…") { monitor.request(.turnOffJob(label: j, name: i.name)) }.controlSize(.small) } else { Text("App").font(.callout).foregroundStyle(.secondary) }
                            }.padding(8)
                            Divider().opacity(0.5)
                        }
                    }
                }
                HStack {
                    Text("macOS only lets you choose which apps open at login in System Settings.").font(.callout).foregroundStyle(.secondary)
                    Button("See login items") { monitor.request(.showLoginItems) }.controlSize(.small)
                }
            }
        }
    }

    private var looks: [(symbol: String, title: String, state: String)] {
        let m = monitor, has = Set(m.suggestions.map { $0.id.prefix { $0 != ":" } }.map(String.init))
        func say(_ k: SpeedKind, _ none: String) -> String { has.contains(k.rawValue) ? "See above." : none }
        let watched = Date().timeIntervalSince(m.usageLog.since) / 86400
        let wait = watched < UsageLog.idleDays ? "Starts after 3 days of watching. \(watched < 1 ? "It began today." : "\(Int(watched)) of 3 days done.")" : nil
        return [
            ("hare", "Overloads that are about to happen", !m.settings.autoDefrost || !m.settings.autoCalm ? "Shows a warning. Turn on automatic defrost to have heavy background jobs slowed in time." : m.settings.quiet.contains(Date()) ? "Slows heavy background jobs in time, but not during your quiet hours." : "Slows heavy background jobs in time, and undoes it afterwards."),
            ("memorychip", "Apps whose memory keeps growing", say(.memory, "None right now.")),
            ("chart.line.uptrend.xyaxis", "Apps that take more than they usually do", has.contains(SpeedKind.unusual.rawValue) ? "See above." : m.learned == nil ? "Learning…" : m.habits.days < Habits.enoughDays ? "Still learning what's normal: \(m.habits.days) of \(Habits.enoughDays) days." : say(.unusual, "None right now. Knows what's normal for \(m.habits.usual.count) apps.")),
            ("moon.zzz", "Apps you left open and don't use", say(.forgotten, wait ?? "None right now.")),
            ("macwindow.on.rectangle", "Windows you haven't used for 3 days", say(.windows, wait ?? "None right now.")),
            ("rectangle.stack", "Browser tabs open twice or unused for 3 days", !m.settings.watchTabs ? "Off. Turn it on under Browser tabs." : say(.tabs, m.spareTabs.isEmpty ? "None right now." : "\(m.spareTabs.count) so far, not enough to matter.")),
            ("internaldrive", "A disk that is filling up", say(.disk, m.cacheSamples.filter { $0.freeGB != nil }.count < 8 ? "Needs a few days of numbers first." : "Not at the moment.")),
            ("shippingbox", "Helpers left behind by closed or deleted apps", say(.leftover, "None right now.")),
        ]
    }
}
