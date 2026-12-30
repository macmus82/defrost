import AppKit
import DefrostCore
import SwiftUI

/// `Defrost --selftest`: tries the process and job controls on throwaway processes of its own.
/// It never touches audio, Stage Manager, displays or anything the user is running.
@MainActor
enum SelfTest {
    static func run() async -> Bool {
        var good = true
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  (\(detail))")"); if !ok { good = false } }

        /// For things not every Mac has.
        func skip(_ name: String, _ why: String) { print("SKIP  \(name)  (\(why))") }

        // A busy process to slow, pause and quit. On an overloaded Mac it gets only part of a core, so the checks compare
        // before with after instead of asking for a fixed amount.
        let yes = Process(); yes.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); yes.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        try! yes.run()
        let pid = yes.processIdentifier
        let monitor = Monitor(store: Store(writes: false))
        let sampler = SystemSampler()
        func cpu() async -> Double {
            _ = await sampler.sample(); try? await Task.sleep(for: .seconds(1.5))
            return await sampler.sample()?.procs.first { $0.pid == pid }?.cpu ?? 0
        }
        /// Percent of a performance core used over 1.5 s. Slowed jobs should be kept off those, even when their CPU% stays high.
        func fastCores() async -> Double {
            func seconds() -> Double {
                var r = rusage_info_v6(), tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
                _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) } }
                return Double(r.ri_user_ptime + r.ri_system_ptime) * Double(tb.numer) / Double(tb.denom) / 1e9
            }
            let a = seconds(); try? await Task.sleep(for: .seconds(1.5)); return (seconds() - a) / 1.5 * 100
        }
        let normal = await cpu(), fastBefore = await fastCores()
        check("sampler sees a busy process", normal > 15, "\(Int(normal))%")
        var p = await sampler.info(pid)!; p.exec = executablePath(pid); p.cpu = normal
        monitor.request(.slow, p)
        let slowed = await cpu(), fastSlowed = await fastCores()
        check("slow down keeps it off the performance cores", monitor.isHeld(pid)?.slowed == true && fastBefore > 15 && fastSlowed < fastBefore / 10, "performance cores \(Int(fastBefore))% → \(Int(fastSlowed))%, all cores \(Int(normal))% → \(Int(slowed))%")
        monitor.request(.normal, p)
        let fastBack = await fastCores()
        check("undo slow down", monitor.isHeld(pid) == nil && fastBack > 15, "performance cores \(Int(fastBack))%")
        monitor.request(.pause, p)
        check("pause asks first", monitor.pending != nil && monitor.isHeld(pid) == nil)
        monitor.pending?.run(); monitor.pending = nil
        let paused = await cpu()
        check("pause", monitor.isHeld(pid)?.paused == true && paused < 1, "\(Int(paused))%")
        monitor.stop()
        let resumed = await cpu()
        check("quitting Defrost resumes paused jobs", resumed > 15, "\(Int(resumed))%")
        var wrong = p; wrong.exec = "/usr/bin/something-else"
        monitor.request(.slow, wrong)
        check("refuses a reused process id", monitor.isHeld(pid) == nil)
        monitor.request(.quit, p); monitor.pending?.run(); monitor.pending = nil
        for _ in 0..<20 where yes.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        check("quit", !yes.isRunning)

        // Whole apps: a busy tool of our own, seen and slowed as one line
        let pair = (0..<2).map { _ in let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); p.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try! p.run(); return p }
        _ = await sampler.sample(); try? await Task.sleep(for: .seconds(1.5))
        let look = await sampler.sample()
        let both = look?.apps.first { a in pair.allSatisfy { a.pids.contains($0.processIdentifier) } }
        check("adds an app's processes up", (both?.cpu ?? 0) > 30 && both?.pids.count == 2, both.map { "\($0.name): \(Int($0.cpu))% in \($0.pids.count) processes" } ?? "not grouped")
        if let both, let look {
            monitor.loadSample(reading: look.reading, live: [], procs: look.procs, table: look.table, apps: look.apps, findings: [], issues: [], held: [], events: [])
            check("can slow it, but not restart it", monitor.canSlow(both) && !monitor.canRestart(both))
            monitor.slow(both)
            check("slows all of its processes", pair.allSatisfy { monitor.isHeld($0.processIdentifier)?.slowed == true })
            let late = Process(); late.executableURL = URL(fileURLWithPath: "/usr/bin/yes"); late.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try! late.run()
            try? await Task.sleep(for: .milliseconds(300))
            if let again = await sampler.sample() {
                monitor.loadSample(reading: again.reading, live: [], procs: again.procs, table: again.table, apps: again.apps, findings: [], issues: [], held: monitor.held, events: [])
                monitor.followSlowedApps()
                check("a helper started later is slowed too", monitor.isHeld(late.processIdentifier)?.slowed == true)
                if let q = again.table[late.processIdentifier] {
                    monitor.request(.normal, q); monitor.followSlowedApps()
                    check("unless you set that one back yourself", monitor.isHeld(late.processIdentifier) == nil && monitor.held.count == 2)
                }
            } else { check("a helper started later is slowed too", false, "no sample") }
            late.terminate()
            monitor.unslow(both)
            check("and sets them back", monitor.held.isEmpty)
            func busy(_ load: Double) -> Reading { var r = look.reading; r.date = Date(); r.load1 = load; return r }
            func show(_ load: Double) { monitor.loadSample(reading: busy(load), live: [busy(load)], procs: look.procs, table: look.table, apps: look.apps, findings: [], issues: [], held: monitor.held, events: monitor.events) }
            show(42); monitor.followUp("Test", monitor.probes([.load]), after: 0.3)
            check("says it's checking whether a fix helped", monitor.lastFix != nil && monitor.lastFix?.verdict == nil)
            show(11); try? await Task.sleep(for: .milliseconds(700))
            check("then says what changed", monitor.lastFix?.verdict == .better && monitor.events.last?.detail == "Load went from 42 to 11.", monitor.lastFix?.text ?? "nothing")
            monitor.lastFix = nil
            monitor.makePlan()
            let mine = monitor.plan?.first { $0.id == "slow:yes" }
            check("the Defrost plan finds it, and changes nothing yet", mine?.on == true && monitor.held.isEmpty, "\(monitor.plan?.count ?? 0) in the plan")
            check("nothing that can lose work starts ticked", (monitor.plan ?? []).allSatisfy { !$0.on || !$0.title.hasPrefix("Force") })
            monitor.plan = monitor.plan?.filter { $0.id == "slow:yes" }
            monitor.runPlan()
            for _ in 0..<30 where monitor.defrosting { try? await Task.sleep(for: .milliseconds(100)) }
            check("carries the plan out", pair.allSatisfy { monitor.isHeld($0.processIdentifier)?.slowed == true }, monitor.toast?.message ?? "")
            monitor.release(monitor.held)
            check("undoes it as a group", monitor.held.isEmpty)
            // A made-up past in which this app was the problem on three days.
            let past = (1...3).map { TimelineEvent(date: Date().addingTimeInterval(Double(-$0) * 86400), kind: .problem, title: "\(both.name) keeps working in the background", detail: "") }
            monitor.loadSample(reading: look.reading, live: [], procs: look.procs, table: look.table, apps: look.apps, findings: [], issues: [], held: [], events: past)
            monitor.refreshRepeaters()
            check("notices an app that keeps coming back", monitor.repeaters.map(\.app) == [both.id], monitor.repeaters.first?.text ?? "nothing")
            if let o = monitor.repeaters.first, let fix = monitor.lastingFixes(o).first {
                monitor.request(fix)
                check("keeps it slow from then on, and stops asking", pair.allSatisfy { monitor.isHeld($0.processIdentifier)?.slowed == true } && monitor.settings.calm.contains(both.id) && monitor.repeaters.isEmpty, monitor.toast?.message ?? "")
                monitor.settings.calm.remove(both.id); monitor.followCalmRules()
                check("until you stop that", monitor.held.isEmpty)
                monitor.settings.settled = [:]; monitor.leaveAlone(o)
                check("leaves it alone if you say so", monitor.held.isEmpty && monitor.repeaters.isEmpty)
            }
            let mac = look.apps.filter { $0.kind == .macOS }
            check("leaves every part of macOS alone", !mac.isEmpty && mac.allSatisfy { !monitor.canSlow($0) && !monitor.canRestart($0) }, "\(mac.count) parts")
            let session = AppUsage(id: "/System/Library/CoreServices/loginwindow.app", name: "loginwindow", kind: .macOS, bundlePath: "/System/Library/CoreServices/loginwindow.app")
            let refused = await Actions.restart(session, force: true)
            check("refuses to restart loginwindow", !refused.ok, refused.message)
        }

        // Automatic defrost, on made-up trouble. It only knows about our own busy process here.
        let was = Data(#"{"autoRestartArk":false,"autoCalm":true}"#.utf8), fresh = Data(#"{"autoRestartArk":false,"autoCalm":false}"#.utf8)
        let a = try? JSONDecoder().decode(Settings.self, from: was), b = try? JSONDecoder().decode(Settings.self, from: fresh)
        check("older settings keep their meaning", a?.autoDefrost == true && a?.autoCalm == true && a?.autoRestartArk == false && b?.autoDefrost == false && b?.autoCalm == true && b?.clearCaches == false)
        if let r = look?.reading, let mine = look?.procs.filter({ p in pair.contains { $0.processIdentifier == p.pid } }), !mine.isEmpty {
            let m = Monitor(store: Store(writes: false)); m.settings = Settings()
            let trouble = Issue(id: "load", severity: .warning, title: "Made up", detail: "", fixes: [.calmHeavyJobs], since: Date())
            func now() -> Reading { var r = r; r.date = Date(); return r }
            m.loadSample(reading: r, live: [], procs: mine.map { var p = $0; p.cpu = 90; return p }, table: [:], apps: [], findings: [], issues: [trouble], held: [], events: [])
            m.settingsChanged = .distantPast; await m.autopilot(now())
            check("automatic defrost is off until you switch it on", m.held.isEmpty)
            m.settings.autoDefrost = true; await m.autopilot(now())
            check("and waits a moment after you do", m.held.isEmpty)
            m.settings.quiet = QuietHours(on: true, from: 0, to: 1440, weekdaysOnly: false); m.settingsChanged = .distantPast; await m.autopilot(now())
            check("quiet hours hold it back", m.held.isEmpty)
            m.settings.quiet.on = false; m.settingsChanged = .distantPast; await m.autopilot(now())
            check("then it slows what's heavy", !m.held.isEmpty && m.held.count == mine.count, "\(m.held.count) of \(mine.count)")
            m.apply([])
            check("and sets it back when the trouble is over", m.held.isEmpty)
        }
        pair.forEach { $0.terminate() }

        // A throwaway app that saves nothing, to restart
        await throwawayApp(check)

        // A made-up home folder with caches to clear, and things next to them that must survive
        await throwawayCaches(check)

        // A throwaway launchd job to switch off and on
        let label = "local.defrost.selftest", folder = FileManager.default.temporaryDirectory.appending(path: "defrost-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(label).plist")
        let plist: [String: Any] = ["Label": label, "ProgramArguments": ["/bin/sleep", "300"], "RunAtLoad": true]
        try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: file)
        let on = await Actions.setJob(label, on: true, plistPath: file.path)
        let running = await Shell.run("/bin/launchctl", ["list"])
        check("job on", on.ok && Launchctl.parseList(running.out)[label]?.pid != nil, on.message)
        let off = await Actions.setJob(label, on: false, plistPath: file.path)
        let after = await Shell.run("/bin/launchctl", ["list"]), disabled = await Shell.run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"])
        check("job off, and stays off", off.ok && Launchctl.parseList(after.out)[label] == nil && Launchctl.parseDisabled(disabled.out).contains(label), off.message)
        _ = await Shell.run("/bin/launchctl", ["enable", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: folder)

        // Screenshot settings, in a settings file of its own
        let own = "local.defrost.selftest.\(getpid())"
        let start = Screenshots.read(own)
        check("screenshots start with macOS's settings", !start.instant && start.folder == NSHomeDirectory() + "/Desktop", start.folder)
        let on1 = Screenshots.setInstant(true, own) && Screenshots.read(own).instant, off1 = Screenshots.setInstant(false, own) && !Screenshots.read(own).instant
        check("screenshots saved right away, and back", on1 && off1)
        check("screenshot folder", Screenshots.setFolder("/tmp", own) && Screenshots.read(own).folder == "/tmp" && Screenshots.read(own).verdict == .fine)
        check("sees mounted disks", Screenshots.mounts().contains { $0.path == "/" && $0.local }, "\(Screenshots.mounts().count), \(Screenshots.mounts().filter { !$0.local }.count) not on this Mac")
        // A stand-in that ignores polite requests, as a stuck program does.
        let stuckName = "dfstuck\(getpid() % 100000)", stuckPath = FileManager.default.temporaryDirectory.appending(path: stuckName).path
        try? FileManager.default.copyItem(atPath: Bundle.main.executablePath ?? CommandLine.arguments[0], toPath: stuckPath)
        let stuck = Process(); stuck.executableURL = URL(fileURLWithPath: stuckPath); stuck.arguments = ["--stubborn"]
        do {
            try stuck.run(); try? await Task.sleep(for: .milliseconds(500))
            let was = stuck.isRunning, gone = await Screenshots.stop(stuckName)
            check("stops a stuck program", was && gone && !stuck.isRunning)
        } catch { check("stops a stuck program", false, "\(error)") }
        try? FileManager.default.removeItem(atPath: stuckPath)

        // Read-only checks against the real machine
        let shots = Screenshots.read()
        check("reads screenshot settings", !shots.folder.isEmpty, "right away: \(shots.instant), folder: \(shots.verdict.rawValue)")
        let ark = await Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/com.rogueamoeba.arkaudiod"])
        if FileManager.default.fileExists(atPath: "/Library/LaunchAgents/com.rogueamoeba.arkaudiod.plist") { check("audio helper job exists under the name Defrost restarts", ark.ok) }
        else { skip("audio helper", "no Rogue Amoeba audio app here") }
        for n in ["coreaudiod", "Dock", "WindowManager", "SystemUIServer"] { let found = await Actions.pid(of: n); check("finds \(n)", found != nil) }
        let slice = await LogReader().next()
        check("reads the system log", slice.complete, "\(slice.pings) pings, \(slice.fences) stalls, \(slice.switches.count) switches in \(Int(slice.minutes * 60)) s")
        let w = await WindowState.probe()
        check("window list", w.total > 0, "\(w.total) windows in \(Int(w.answerMs)) ms")
        check("displays", !Displays.read().isEmpty, Displays.read().map { "\($0.name) \(String(format: "%.1f", $0.megapixels)) MP\($0.canLower ? ", can go 1x" : "")" }.joined(separator: "; "))
        await speed(check, skip)
        await disk(check)
        let smooth = SmoothnessTest(); smooth.start(seconds: 3)
        while smooth.running { try? await Task.sleep(for: .milliseconds(200)) }
        check("smoothness test hears every display", smooth.results.count == NSScreen.screens.count && smooth.results.allSatisfy { $0.expected > 60 },
              smooth.results.map { "\($0.name) \($0.missed)/\($0.expected)" }.joined(separator: ", "))
        // macOS only marks an app as stuck once it ignores a real click or key press, so a hang can't be staged here without taking over the keyboard.
        check("can ask macOS which apps are stuck", AppContext.canSeeHangs, "\(AppContext.read(windows: [:], jobs: [:], paused: []).hung.count) right now")
        let states = await Actions.jobStates()
        check("lists background jobs", states.contains { !$0.system } && !states.contains { $0.id.hasPrefix("com.apple.") }, "\(states.count) jobs, \(states.filter(\.running).count) running, \(states.filter(\.failing).count) ended with an error")
        let real = await sampler.sample()
        check("reads memory and graphics per app", (real?.apps.contains { $0.memMB > 200 } ?? false) && !Totals.gpuSeconds().isEmpty, "\(real?.apps.count ?? 0) apps from \(real?.table.count ?? 0) processes, graphics for \(Totals.gpuSeconds().count)")
        let reports = await monitor.store.systemReports()
        if reports.isEmpty { skip("macOS's own reports", "there are none") } else { check("reads macOS's own reports", true, "\(reports.count) reports") }
        let history = await monitor.store.appMinutes(since: Date().addingTimeInterval(-86400), cores: 16, who: [:])
        let ranked = LookBack.rank(history)
        if history.count < 30 { skip("ranks the last 24 hours", "only \(history.count) minutes recorded so far") }
        else { check("ranks the last 24 hours", !ranked.suspects.isEmpty, "\(ranked.slow) slow of \(ranked.slow + ranked.calm) minutes, first: \(ranked.suspects.first?.name ?? "")") }
        let recorded = await monitor.store.vitals(since: Date().addingTimeInterval(-14 * 86400)), week = await monitor.week()
        if recorded.all.isEmpty { skip("adds up the week", "nothing recorded yet") }
        else { check("adds up the week", week.now.minutes > 0 && zip(recorded.all, recorded.all.dropFirst()).allSatisfy { $0.date <= $1.date }, "\(week.headline). \(week.line)") }
        let past = await monitor.store.freezeWatchVitals(since: Date().addingTimeInterval(-86400))
        let t0 = Date(), freezes = await monitor.store.freezeHistory()
        check("reads which apps were busy in past stalls", true, "\(freezes.count) stalls in 7 days, read in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
        if FileManager.default.fileExists(atPath: Store.freezeWatch.path) { check("reads FreezeWatch history", !past.isEmpty, "\(past.count) minutes") }
        else { skip("FreezeWatch history", "FreezeWatch isn't installed") }
        _ = await Shell.run("/usr/bin/defaults", ["delete", own])
        try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Library/Preferences/\(own).plist")
        print(good ? "All checks passed." : "Some checks failed.")
        return good
    }

    /// Leftovers, unused windows and startup costs, tried on a throwaway app and Defrost's own windows.
    private static func speed(_ check: (String, Bool, String) -> Void, _ skip: (String, String) -> Void) async {
        let fm = FileManager.default, m = Monitor(store: Store(writes: false)), sampler = SystemSampler()
        // An app of which only a helper is running: a copy of this program that just waits.
        let base = fm.temporaryDirectory.path + "/defrost-left-\(getpid())", bundle = base + "/Selftest Left.app", helper = bundle + "/Contents/Helpers/helper"
        try? fm.createDirectory(atPath: bundle + "/Contents/Helpers", withIntermediateDirectories: true)
        try? fm.copyItem(atPath: Bundle.main.executablePath!, toPath: helper)
        defer { try? fm.removeItem(atPath: base) }
        // Started by a shell that ends right away, so that nothing owns it any more.
        _ = await Shell.run("/bin/sh", ["-c", "'\(helper)' --idle >/dev/null 2>&1 &"])
        try? await Task.sleep(for: .milliseconds(700))
        if let t = await sampler.sample()?.table {
            func look(_ old: Bool, _ exists: Bool = true) -> Leftover? { Leftover.find(t, managed: [], myUID: getuid(), myPID: getpid(), old: { _ in old }, exists: { exists || !$0.contains("Selftest Left") && fm.fileExists(atPath: $0) }).first { $0.name == "Selftest Left" } }
            let l = look(true)
            check("finds a helper left behind by its app", l?.pids.count == 1 && l?.deleted == false && look(false) == nil && look(true, false)?.deleted == true, "")
            if let l {
                m.loadSample(table: t, leftovers: [l])
                m.stopLeftover(l.id, l.name); m.pending?.run(); m.pending = nil
                for _ in 0..<40 where m.toast == nil { try? await Task.sleep(for: .milliseconds(100)) }
                check("stops it after asking", m.toast?.ok == true && executablePath(l.pids[0]) != helper, m.toast?.message ?? "")
            }
            let list = await Shell.run("/bin/launchctl", ["list"]), managed = Set(Launchctl.parseList(list.out).values.compactMap(\.pid))
            let real = Leftover.find(t, managed: managed, myUID: getuid(), myPID: getpid(), old: { (ProcessAge.of($0) ?? 0) >= 600 }, exists: { fm.fileExists(atPath: $0) })
            check("looks for real leftovers", true, real.isEmpty ? "none" : real.map { "\($0.name) \($0.pids.count)x\($0.deleted ? ", deleted" : "")" }.joined(separator: "; "))
        }
        check("knows how long a process has been running", (ProcessAge.of(getpid()) ?? -1) >= 0 && (ProcessAge.of(1) ?? 0) > 60 || ProcessAge.of(getppid()) ?? 0 > 0, "")

        // Two windows of its own: one unused for four days, one used just now.
        let two = (0..<2).map { _ in let w = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 300, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; w.orderBack(nil); return w }
        try? await Task.sleep(for: .milliseconds(400))
        let ids = two.map { UInt32($0.windowNumber) }, me = Bundle.main.bundlePath
        m.usageLog = UsageLog(since: Date().addingTimeInterval(-5 * 86400))
        m.usageLog.windows = [ids[0]: .init(app: me, last: Date().addingTimeInterval(-4 * 86400)), ids[1]: .init(app: me, last: Date())]
        let old = m.usageLog.oldWindows(now: Date())[me] ?? []
        let closed = await m.closeWindows(old, [getpid()])
        check("closes only the unused window", old == [ids[0]] && closed == 1 && !two[0].isVisible && two[1].isVisible, "\(closed) closed")
        two.forEach { $0.close() }
        let state = await WindowState.probe()
        check("sees which window is in front", !state.front.isEmpty && state.ids.count > 50, "\(state.front.count) apps with a window in view, \(state.ids.count) windows in all")

        let t0 = Date(); await m.refreshHabits()
        if m.habits.usual.isEmpty { skip("learns what's normal for each app", "\(m.habits.days) days recorded so far") }
        else { check("learns what's normal for each app", true, "\(m.habits.usual.count) apps from \(m.habits.days) days in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, \(m.habits.climbs.count) growing") }
    }

    /// Searches a home folder of its own, half a year from now, and moves two small things to the Trash and back.
    private static func disk(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default
        guard let tmp = CacheDisk.real(fm.temporaryDirectory.path) else { check("throwaway home folder", false, "no temporary folder"); return }
        let base = tmp + "/defrost-disk-\(getpid())", home = base + "/home"
        defer { try? fm.removeItem(atPath: base) }
        func put(_ path: String, _ mb: Int) { try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true); fm.createFile(atPath: path, contents: Data(repeating: 7, count: mb << 20)) }
        let dmg = home + "/Downloads/Defrost selftest \(getpid()).dmg", big = home + "/Movies/trip.mov"
        put(dmg, 6); put(big, 501); put(home + "/Library/Big/file.mov", 6); put(home + "/Library/x.dmg", 6); put(home + "/.hidden/y.dmg", 6); put(home + "/Downloads/z.pkg/inside.dmg", 6); put(home + "/Archive/keep.dmg", 6); put(home + "/Downloads/small.dmg", 1)
        try? fm.createSymbolicLink(atPath: home + "/Downloads/link.dmg", withDestinationPath: home + "/Archive/keep.dmg")
        let m = Monitor(store: Store(writes: false)); m.diskHome = home; m.diskApps = [home + "/Applications"]
        let r = await DiskScan.run(home: home, apps: m.diskApps, busy: [], now: Date().addingTimeInterval(200 * 86400)) { _ in }
        check("finds old installers and big files, and nothing else", Set(r.finds.map(\.path)) == [dmg, big] && r.refused.isEmpty, r.finds.map { "\($0.kind.rawValue) \($0.name)" }.joined(separator: ", "))
        check("a fresh file isn't old", await DiskScan.run(home: home, apps: [], busy: []) { _ in }.finds.map(\.kind) == [.recent], "")
        m.diskScan = r; m.diskPicks = Set(r.finds.filter(DiskRescue.startsTicked).map(\.id))
        check("only the installer starts ticked", m.diskPicked.map(\.path) == [dmg], "")
        m.requestTrash()
        check("moving to the Trash asks first", m.pending != nil && fm.fileExists(atPath: dmg), "")
        m.pending = nil
        // Someone wrote to the big file in the meantime.
        if let h = FileHandle(forWritingAtPath: big) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data([1])); try? h.close() }
        await m.trash(r.finds)
        check("moves what's unchanged, leaves the rest", !fm.fileExists(atPath: dmg) && fm.fileExists(atPath: big) && m.trashed.count == 1, m.toast?.message ?? "")
        if let t = m.trashed.first {
            m.putBack(t)
            check("puts it back", fm.fileExists(atPath: dmg) && m.trashed.isEmpty, m.toast?.message ?? "")
            if !fm.fileExists(atPath: dmg) { print("      left in the Trash: \(t.now.lastPathComponent)") }
        }
        // The real apps are only looked at.
        let t0 = Date(), real = await DiskScan.run(home: base + "/none", apps: DiskScan.appFolders, busy: []) { _ in }
        check("looks for apps you don't open", true, "\(real.finds.count) in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    /// `Defrost --selftest-tabs`: copies Chrome to a temporary folder, opens that copy hidden and with an empty profile, and closes tabs only in there.
    /// Opening the installed one a second time isn't enough: macOS then passes every question to the first.
    static func runTabs() async -> Bool {
        var good = true
        func check(_ name: String, _ ok: Bool, _ detail: String = "") { print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  (\(detail))")"); if !ok { good = false } }
        let fm = FileManager.default
        let chrome = "com.google.Chrome"
        guard let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chrome), let tmp = CacheDisk.real(fm.temporaryDirectory.path) else { print("SKIP  browser tabs  (needs Chrome)"); return true }
        let base = tmp + "/defrost-tabs-\(getpid())"
        try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)
        let app = URL(fileURLWithPath: base + "/Browser.app")
        do { try fm.copyItem(at: installed, to: app) } catch { check("copies Chrome", false, error.localizedDescription); return false }
        let pages = ["one", "two", "three"].map { n -> String in let p = base + "/\(n).html"; try? "<title>\(n)</title>\(n)".write(toFile: p, atomically: true, encoding: .utf8); return "file://" + p }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.hides = true; c.createsNewApplicationInstance = true
        c.arguments = ["--user-data-dir=\(base)/profile", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain", pages[0], pages[1], pages[0], pages[2], pages[1]]
        guard let own = try? await NSWorkspace.shared.openApplication(at: app, configuration: c) else { check("opens the browser", false); return false }
        let pid = own.processIdentifier
        defer { own.forceTerminate(); usleep(700_000); try? fm.removeItem(atPath: base) }
        var tabs: [BrowserTab] = []
        for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(500)); if case .tabs(let t) = await TabReader.list(pid, chrome) { tabs = t; if t.filter({ $0.url.hasPrefix("file://" + base) && !$0.title.isEmpty }).count >= 5 { break } } }
        // Some browsers add a welcome page of their own.
        let extra = tabs.filter { !$0.url.hasPrefix("file://" + base) }.count
        check("reads the tabs of the browser it was told to", tabs.count - extra == 5 && tabs.contains(where: \.active) && Set(tabs.map(\.url)).isSuperset(of: pages), "\(tabs.count) tabs, \(extra) of its own")
        guard tabs.count - extra == 5 else { return false }   // never go on with anyone else's tabs
        let m = Monitor(store: Store(writes: false)); m.tabTestPID = pid
        m.tabLog.note(tabs, browser: chrome, at: Date())
        let spare = m.tabLog.spare(tabs, now: Date())
        check("finds the two copies", spare.count == 2 && spare.allSatisfy { $0.why == .copy && $0.tab.url.hasPrefix("file://" + base) })
        guard good else { return false }
        var changed = spare[0].tab; changed.url = pages[2] + "?changed"
        await TabReader.close([changed] + tabs.filter(\.active), pid, chrome); try? await Task.sleep(for: .seconds(1))
        if case .tabs(let t) = await TabReader.list(pid, chrome) { check("leaves the tab in view, and one that changed", t.count == tabs.count, "\(t.count) left") }
        await m.closeTabs(spare.map(\.tab))
        if case .tabs(let t) = await TabReader.list(pid, chrome) { check("closes the copies and keeps one of each", t.count == tabs.count - 2 && Set(t.map(\.url)).isSuperset(of: pages), m.toast?.message ?? "") } else { check("still answers", false) }
        check("remembers what it closed", m.closedTabs.count == 2)
        return good
    }

    /// Clears caches in a folder of its own. The real ones are only measured.
    private static func throwawayCaches(_ check: (String, Bool, String) -> Void) async {
        let fm = FileManager.default
        guard let tmp = CacheDisk.real(fm.temporaryDirectory.path) else { check("throwaway caches", false, "no temporary folder"); return }
        let base = tmp + "/defrost-caches-\(getpid())", home = base + "/home", outside = base + "/outside"
        defer { try? fm.removeItem(atPath: base) }
        func put(_ path: String, _ kb: Int = 2048) { try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true); fm.createFile(atPath: path, contents: Data(repeating: 7, count: kb * 1024)) }
        let caches = home + "/Library/Caches", chat = home + "/Library/Application Support/Selftest Chat"
        put(outside + "/precious"); put(home + "/Documents/letter")
        put(caches + "/local.defrost.one/deep/er/file"); put(caches + "/local.defrost.busy/file"); put(caches + "/com.apple.selftest/file"); put(caches + "/selftest-odd/file")
        put(chat + "/Cache/Cache_Data/f"); put(chat + "/Local Storage/login"); put(chat + "/Cookies"); put(home + "/Library/Application Support/Selftest Game/Cache/savegame")
        put(home + "/go/pkg/mod/pkg/file"); chmod(home + "/go/pkg/mod/pkg/file", 0o444); chmod(home + "/go/pkg/mod/pkg", 0o555)
        try? fm.createSymbolicLink(atPath: caches + "/local.defrost.one/link", withDestinationPath: outside)
        try? fm.createSymbolicLink(atPath: caches + "/local.defrost.link", withDestinationPath: outside)
        let m = Monitor(store: Store(writes: false)); m.cacheRoots = CacheRoots(home: home, system: nil)
        // Another program keeps this file open
        let reader = Process(); reader.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); reader.arguments = ["-f", caches + "/local.defrost.busy/file"]; reader.standardOutput = FileHandle(forWritingAtPath: "/dev/null"); try? reader.run()
        defer { reader.terminate() }
        try? await Task.sleep(for: .milliseconds(500))
        await m.measureCaches()
        func item(_ end: String) -> CacheItem? { m.caches.first { $0.paths.contains { $0.hasSuffix(end) } } }
        check("finds caches", item("local.defrost.one") != nil && item("Selftest Chat/Cache") != nil && item("go/pkg/mod") != nil, "\(m.caches.count) found")
        check("sees which cache is in use", item("local.defrost.busy")?.usedBy.isEmpty == false && item("local.defrost.one")?.usedBy == [], item("local.defrost.busy")?.usedBy.joined(separator: ", ") ?? "not found")
        check("a game's own Cache folder isn't taken for one, nor is a link", item("Selftest Game/Cache") == nil && item("local.defrost.link") == nil, "")
        check("unknown folders start unticked", item("selftest-odd").map { !m.cachePicks.contains($0.id) } ?? false, "")
        m.requestClearCaches()
        check("nothing ticked, nothing asked", m.pending == nil, "")
        m.cachePicks = Set(m.caches.map(\.id))   // these are too small to start ticked
        m.requestClearCaches()
        check("clearing asks first", m.pending != nil && fm.fileExists(atPath: caches + "/local.defrost.one/deep/er/file"), ""); m.pending = nil
        await m.clearCaches(m.caches)   // everything, also what the page wouldn't let you tick
        func there(_ p: String) -> Bool { fm.fileExists(atPath: p) }
        check("clears caches, and keeps their folders", !there(caches + "/local.defrost.one/deep") && there(caches + "/local.defrost.one") && !there(chat + "/Cache/Cache_Data") && !there(home + "/go/pkg/mod/pkg"), m.toast?.message ?? "")
        check("leaves a cache in use alone", there(caches + "/local.defrost.busy/file"), "")
        check("leaves macOS's caches alone, and doesn't even look", item("com.apple.selftest") == nil && there(caches + "/com.apple.selftest/file"), "")
        check("logins, saved games, documents and linked folders survive", [outside + "/precious", home + "/Documents/letter", chat + "/Local Storage/login", chat + "/Cookies", home + "/Library/Application Support/Selftest Game/Cache/savegame"].allSatisfy(there), "")
        let bad = await CacheDisk.clear(CacheItem(id: "x", name: "x", kind: .app, paths: [home + "/Documents", caches + "/local.defrost.link", caches]), m.cacheRoots)
        check("refuses anything that isn't a cache", bad.refused && bad.freed == 0 && there(home + "/Documents/letter") && there(outside + "/precious"), "")

        // Automatic clearing, in the same made-up home
        put(caches + "/local.defrost.big/file", 12 * 1024); put(caches + "/local.defrost.keep/file", 12 * 1024); put(caches + "/selftest-odd/file", 12 * 1024); put(caches + "/local.defrost.busy/more", 12 * 1024)
        await m.measureCaches()
        var auto = Settings(); auto.autoDefrost = true; auto.keepCaches = Set([item("local.defrost.keep")?.id].compactMap { $0 }); m.settings = auto
        func look() async {
            m.settingsChanged = .distantPast; await m.autopilot(Reading(date: Date()))
            try? await Task.sleep(for: .milliseconds(200)); for _ in 0..<100 where m.clearing != nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        let full = Issue(id: "disk", severity: .critical, title: "Made up", detail: "", fixes: [], since: Date()), busy = Issue(id: "load", severity: .warning, title: "Made up", detail: "", fixes: [], since: Date())
        m.apply([full]); await look()
        check("automatic defrost leaves caches alone unless you include them", there(caches + "/local.defrost.big/file"), "")
        m.settings.clearCaches = true; m.apply([full, busy]); await look()
        check("doesn't clear while the Mac is overloaded", there(caches + "/local.defrost.big/file"), "")
        m.makePlan()
        check("the Defrost plan offers the caches", m.plan?.contains { $0.id == "caches" && $0.on } == true && m.plan?.contains { $0.id == "memory" } == false, m.plan?.first { $0.id == "caches" }?.title ?? "")
        m.plan = nil; m.apply([full]); await look()
        check("clears them when the disk is full", !there(caches + "/local.defrost.big/file"), m.toast?.message ?? "")
        check("but not unknown ones, ones in use, or ones you keep", [caches + "/local.defrost.keep/file", caches + "/selftest-odd/file", caches + "/local.defrost.busy/more"].allSatisfy(there), "")
        let small = Monitor(store: Store(writes: false)); small.cacheRoots = m.cacheRoots; put(caches + "/local.defrost.big/file", 12 * 1024)
        await small.measureCaches(); auto.clearCaches = true; small.settings = auto; small.settingsChanged = .distantPast; await small.autopilot(Reading(date: Date())); try? await Task.sleep(for: .milliseconds(300))
        check("waits until enough can go", small.routineCaches.count == 1 && there(caches + "/local.defrost.big/file"), "")

        // The real ones: measured, never cleared
        let start = Date(), real = await CacheDisk.measure(CacheDisk.roots), took = Date().timeIntervalSince(start), marked = CacheDisk.mark(real, await CacheDisk.running())
        check("measures the caches on this Mac", !real.isEmpty, "\(CulpritEngine.gb(real.map(\.mb).reduce(0, +))) in \(real.count) caches, \(marked.filter { !$0.usedBy.isEmpty }.count) in use, \(String(format: "%.1f", took)) s")
        check("every one it could clear passes the safety check", real.filter { $0.kind != .macOS }.allSatisfy { $0.paths.allSatisfy { Policy.canClear($0, roots: CacheDisk.roots) } }, "")
    }

    /// Builds a tiny app in a temporary folder and restarts it politely.
    private static func throwawayApp(_ check: (String, Bool, String) -> Void) async {
        let app = FileManager.default.temporaryDirectory.appending(path: "DefrostDummy-\(getpid()).app"), bin = app.appending(path: "Contents/MacOS")
        defer { try? FileManager.default.removeItem(at: app) }
        try? FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "local.defrost.dummy", "CFBundleName": "DefrostDummy", "CFBundleExecutable": "DefrostDummy", "CFBundlePackageType": "APPL", "LSUIElement": true]
        try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        guard let me = executablePath(getpid()), (try? FileManager.default.copyItem(atPath: me, toPath: bin.appending(path: "DefrostDummy").path)) != nil else { check("throwaway app", false, "couldn't make one"); return }
        _ = await Shell.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        func running() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: "local.defrost.dummy").first { !$0.isTerminated } }
        func open(_ arguments: [String]) async -> NSRunningApplication? {
            let c = NSWorkspace.OpenConfiguration(); c.activates = false; c.arguments = arguments; c.createsNewApplicationInstance = true
            _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: c)
            for _ in 0..<40 where running() == nil { try? await Task.sleep(for: .milliseconds(100)) }
            return running()
        }
        guard let first = await open(["--dummy"]) else { check("throwaway app", false, "didn't open"); return }
        try? await Task.sleep(for: .seconds(1))
        let path = first.bundleURL?.path
        let usage = AppUsage(id: path ?? "", name: "DefrostDummy", kind: .agent, bundlePath: path), was = first.processIdentifier
        let r = await Actions.restart(usage, force: false)
        check("restarts an app", r.ok && running() != nil && running()?.processIdentifier != was, r.message)
        // The same app again, now as a made-up memory hog for automatic defrost
        if let p = running()?.processIdentifier, let s = await SystemSampler().sample(), let info = s.table[p] {
            let m = Monitor(store: Store(writes: false)); m.settings = Settings(); m.settings.autoDefrost = true
            var a = usage; a.pids = [p]
            let hog = Finding(app: a.id, name: a.name, kind: .memory, serious: true, text: "Made up", since: Date())
            m.loadSample(reading: s.reading, live: [], procs: [], table: [p: info], apps: [a], findings: [hog], issues: [Issue(id: "memory", severity: .warning, title: "Made up", detail: "", fixes: [], since: Date())], held: [], events: [])
            m.settingsChanged = .distantPast; await m.autopilot(Reading(date: Date())); try? await Task.sleep(for: .seconds(1))
            check("leaves memory hogs alone unless you include memory", running()?.processIdentifier == p, "")
            m.settings.clearMemory = true; m.settingsChanged = .distantPast; await m.autopilot(Reading(date: Date()))
            for _ in 0..<80 where m.toast == nil { try? await Task.sleep(for: .milliseconds(100)) }
            check("restarts a helper that hogs memory", running() != nil && running()?.processIdentifier != p, m.toast?.message ?? "nothing happened")
        } else { check("restarts a helper that hogs memory", false, "couldn't find the throwaway app") }
        running()?.forceTerminate()
        for _ in 0..<30 where running() != nil { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

/// `Defrost --snapshot <folder>`: draws the interface to image files, with live data and with a made-up bad day.
@MainActor
enum Snapshots {
    static func write(to folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let live = Monitor(store: Store(writes: false))
        live.viewers = 1
        live.start()
        let t0 = Date(); live.scanDisk()
        await live.measureCaches()
        await live.diskTask?.value
        print("disk searched, with caches, in \(Int(Date().timeIntervalSince(t0))) s")
        try? await Task.sleep(for: .seconds(max(0, 14 - Date().timeIntervalSince(t0))))
        await live.runCheckup()
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(live), CGSize(width: 400, height: 0), folder.appending(path: "panel-live.png"), dark: true)
        for p in Page.allCases {
            live.page = p
            await save(PageView(page: p).background(Color(nsColor: .windowBackgroundColor)).environment(live), CGSize(width: 820, height: p == .caches ? 3600 : [.overview, .stage, .apps, .checkup, .speed, .tabs, .disk].contains(p) ? 1700 : 760),
                       folder.appending(path: "page-\(p.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")).png"), dark: true)
        }
        let busiest = Set(live.weighing.prefix(2).map(\.id))
        await save(ScrollView { AppsPage(open: busiest).padding(20) }.background(Color(nsColor: .windowBackgroundColor)).environment(live), CGSize(width: 820, height: 900), folder.appending(path: "page-apps-open.png"), dark: true)
        await save(ScrollView { AppsPage(range: .week).padding(20) }.background(Color(nsColor: .windowBackgroundColor)).environment(live), CGSize(width: 820, height: 1000), folder.appending(path: "page-apps-week.png"), dark: false)
        live.page = .overview
        await save(DashboardView().environment(live), CGSize(width: 940, height: 660), folder.appending(path: "dashboard-light.png"), dark: false)
        let bad = badDay()
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 400, height: 0), folder.appending(path: "panel-sample-bad-day.png"), dark: true)
        if let i = bad.issues.first {
            await save(BannerView(severity: i.severity, title: i.title, detail: i.detail, fix: i.fixes.first, act: {}, dismiss: {}), CGSize(width: 350, height: 0), folder.appending(path: "alert-sample.png"), dark: true)
        }
        bad.makePlan()
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 400, height: 0), folder.appending(path: "panel-sample-plan.png"), dark: true)
        bad.plan = nil
        await save(PageView(page: .apps).background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 820, height: 820), folder.appending(path: "page-apps-sample.png"), dark: true)
        await save(DashboardView().environment(bad), CGSize(width: 980, height: 700), folder.appending(path: "dashboard-sample.png"), dark: false)
        await save(PageView(page: .caches).environment(\.cachesAreSample, true).background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 820, height: 860), folder.appending(path: "page-caches-sample.png"), dark: true)
        await save(PageView(page: .settings).environment(\.cachesAreSample, true).background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 820, height: 1400), folder.appending(path: "page-settings-sample.png"), dark: true)
        bad.opensAtLogin = false; bad.lastFix = FollowUp(fix: "Calm heavy jobs", verdict: .better, text: "Load went from 148 to 31.")
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 400, height: 0), folder.appending(path: "panel-sample-after-fix.png"), dark: true)
        bad.opensAtLogin = true; bad.lastFix = nil
        let two = twoWeeks()
        await save(PageView(page: .week).environment(\.sampleHistory, two).background(Color(nsColor: .windowBackgroundColor)).environment(stallDay()), CGSize(width: 820, height: 760), folder.appending(path: "page-week-sample.png"), dark: true)
        await save(ScrollView { TimelinePage(search: "stalled wind").padding(20) }.background(Color(nsColor: .windowBackgroundColor)).environment(live), CGSize(width: 820, height: 700), folder.appending(path: "page-timeline-search.png"), dark: true)
        await save(PageView(page: .speed).background(Color(nsColor: .windowBackgroundColor)).environment(speedDay()), CGSize(width: 820, height: 1230), folder.appending(path: "page-speed-sample.png"), dark: true)
        for p in [Page.tabs, .disk] { await save(PageView(page: p).environment(\.cachesAreSample, true).background(Color(nsColor: .windowBackgroundColor)).environment(rescueDay()), CGSize(width: 820, height: p == .tabs ? 520 : 760), folder.appending(path: p == .tabs ? "page-tabs-sample.png" : "page-disk-sample.png"), dark: true) }
        let summary = WeekSummary(two, switches: [], cores: 16, at: Date())
        await save(BannerView(severity: .ok, title: "Your week: \(summary.headline.lowercased())", detail: summary.line, fix: .showWeek, act: {}, dismiss: {}), CGSize(width: 350, height: 0), folder.appending(path: "alert-sample-week.png"), dark: true)
        let stalling = stallDay()
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(stalling), CGSize(width: 400, height: 0), folder.appending(path: "panel-sample-cause.png"), dark: true)
        await save(BannerView(severity: .tip, title: "I wasn't watching for a while", detail: "Defrost wasn't open from Mon 16:07 to Tue 13:55, so nothing was noticed or recorded then.", fix: .openAtLogin, act: {}, dismiss: {}), CGSize(width: 350, height: 0), folder.appending(path: "alert-sample-gap.png"), dark: true)
        bad.request(.restartArk)
        await save(PanelView().background(Color(nsColor: .windowBackgroundColor)).environment(bad), CGSize(width: 400, height: 0), folder.appending(path: "panel-sample-question.png"), dark: false)
    }

    /// Invented apps and numbers, to see how the panel looks when things go wrong.
    private static func badDay() -> Monitor {
        let m = Monitor(store: Store(writes: false)), now = Date()
        m.settings = Settings(); m.settings.autoDefrost = true; m.settings.clearCaches = true; m.settings.clearMemory = true
        var engine = RuleEngine(), culprits = CulpritEngine(), readings: [Reading] = [], issues: [Issue] = [], findings: [Finding] = []
        func proc(_ pid: Int32, _ path: String, _ cpu: Double, _ mem: Double, _ from: Int32 = 1) -> ProcInfo {
            var p = ProcInfo(pid: pid, ppid: from, uid: getuid(), cpuSeconds: 0, rssMB: mem / 2, path: path, cpu: cpu); p.exec = path
            p.totals = ProcInfo.Totals(footprintMB: mem); return p
        }
        let procs = [proc(900, "/Applications/Terminal.app/Contents/MacOS/Terminal", 3, 300), proc(901, "/b/exporter", 846, 2900, 900), proc(902, "/b/trainer", 472, 6100, 900), proc(904, "/usr/local/bin/python3", 98, 700, 900),
                     proc(905, "/x/arkaudiod", 71, 60), proc(906, "/Applications/Photo Studio.app/Contents/MacOS/Photo Studio", 12, 9200), proc(907, "/Applications/Cleaner.app/Contents/Helpers/Cleaner Monitor", 118, 240)]
        let regular: Set<String> = ["/Applications/Terminal.app", "/Applications/Photo Studio.app"]
        var apps: [AppUsage] = []
        for i in 0..<120 {
            var r = Reading(date: now.addingTimeInterval(Double(i - 119) * 10)); let t = Double(i) / 119
            r.cores = 16; r.ramMB = 49152; r.load1 = 18 + 130 * t * t + 6 * sin(Double(i) / 3); r.memFree = 60 - 45 * t; r.swapMB = 900 + 9000 * t; r.gpu = 50 + 20 * sin(Double(i) / 9)
            r.windowServer = 55 + 20 * t; r.coreaudiod = 22 + 10 * sin(Double(i) / 5); r.arkaudiod = 71; r.windows = 812; r.memPressure = t > 0.8 ? 2 : 1
            apps = AppGrouper.group(procs, regular: regular, front: 900, hung: i > 100 ? [906] : [])
            findings = culprits.evaluate(apps, at: r.date, cores: r.cores, ramMB: r.ramMB)
            readings.append(r); issues = engine.evaluate(r, apps: apps, findings: findings)
        }
        let r = readings.last!
        m.loadSample(reading: r, live: readings, procs: procs.sorted { $0.cpu > $1.cpu }, table: Dictionary(uniqueKeysWithValues: procs.map { ($0.pid, $0) }),
                     apps: apps.sorted { $0.impact(cores: 16, ramMB: r.ramMB) > $1.impact(cores: 16, ramMB: r.ramMB) }, findings: findings, issues: issues,
                     held: [HeldProcess(pid: 904, path: "", name: "python3", paused: false, slowed: true)], events: [])
        func cache(_ name: String, _ kind: CacheKind, _ mb: Double, _ note: String? = nil, routine: Bool = true, usedBy: [String] = []) -> CacheItem {
            var i = CacheItem(id: name, name: name, kind: kind, paths: ["/x/" + name], note: note, routine: routine); i.mb = mb; i.usedBy = usedBy; return i
        }
        let caches = [cache("Photo Studio", .app, 6300, usedBy: ["Photo Studio"]), cache("Web Browser", .app, 2150), cache("Music Player", .app, 940), cache("com.example.removed-app", .app, 410),
                      cache("uv (Python packages)", .developer, 9800, "Downloaded again when needed."), cache("Go builds", .developer, 1900, "The next build takes longer."), cache("Hugging Face models", .developer, 14200, "AI models, often many gigabytes to download again.", routine: false),
                      cache("oldthing", .unsure, 120, "Defrost doesn't know what made this. Look inside first.", routine: false)]
        m.loadSample(screenshots: ScreenshotState(instant: false, folder: "/Volumes/Office/Screenshots", verdict: .network))
        let total = caches.map(\.mb).reduce(0, +)
        m.loadSample(caches: caches, samples: (0...56).map { i in
            let part = Double(i) / 56
            return CacheSample(date: now.addingTimeInterval(Double(i - 56) * 6 * 3600), mb: total * (0.62 + 0.38 * part), items: ["Web Browser": 2150 * (0.4 + 0.6 * part), "uv (Python packages)": 9800 * (0.7 + 0.3 * part)])
        })
        return m
    }

    /// Invented tabs and files.
    private static func rescueDay() -> Monitor {
        let m = Monitor(store: Store(writes: false)), now = Date(), b = "com.google.Chrome"
        func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86400 - 60) }
        var r = Reading(date: now); r.cores = 16; r.diskFreeGB = 41; r.diskTotalGB = 494
        m.settings = Settings(); m.settings.watchTabs = true
        m.loadSample(reading: r, live: [r], procs: [], table: [:], apps: [], findings: [], issues: [], held: [], events: [])
        m.loadSample(caches: [], samples: (0...40).map { CacheSample(date: ago(Double(40 - $0) / 4), mb: 9000, items: [:], freeGB: 41 + 2.4 * Double(40 - $0) / 4) })
        let pages: [(String, String, Double)] = [("Cheap flights to Lisbon", "https://flights.example/lisbon", 12), ("Pasta recipes", "https://cooking.example/pasta", 9), ("Quarterly report, draft", "https://docs.example/q", 5), ("Weather", "https://weather.example", 0.2), ("Weather", "https://weather.example", 0.2), ("Inbox", "https://mail.example", 0)]
        let tabs = pages.enumerated().map { i, p in BrowserTab(browser: b, window: "1", tab: "\(i)", index: i + 1, url: p.1, title: p.0, active: p.2 == 0) }
        m.browsers = [BrowserState(id: b, name: "Web Browser", status: .ok, tabs: tabs), BrowserState(id: "org.mozilla.firefox", name: "Other Browser", status: .unsupported)]
        m.tabLog = TabLog(since: ago(14)); for (t, p) in zip(tabs, pages) { m.tabLog.last[t.key] = ago(p.2) }
        m.tabPicks = Set(m.spareTabs.map(\.id).filter { !$0.contains("docs") })
        m.closedTabs = [BrowserTab(browser: b, window: "1", tab: "9", index: 9, url: "https://news.example", title: "Morning news", active: false)]
        let h = NSHomeDirectory()
        func f(_ p: String, _ k: DiskKind, _ gb: Double, _ days: Double, _ note: String? = nil) -> DiskFind { DiskFind(path: (k == .app ? "/Applications/" : h + "/") + p, kind: k, mb: gb * 1024, used: ago(days), note: note, changed: now) }
        m.diskScan = DiskScan.Result(finds: [f("Downloads/Photo Studio 12.dmg", .installer, 2.3, 71), f("Downloads/Printer Driver.pkg", .installer, 0.4, 210), f("Movies/Holiday 2024 raw.mov", .big, 38.2, 402), f("Documents/Old laptop.zip", .big, 21.7, 655, "In iCloud, so it goes from your other devices too."),
                                             f("Puzzle Game.app", .app, 6.1, 320), f("Movies/Interview.mov", .recent, 12.4, 6)], refused: [],
                                     places: [.init(name: "iPhone and iPad backups", path: "/x", mb: 31_000, note: "Delete old ones in the Finder, with the device connected, under Manage Backups.")])
        m.diskPicks = Set(m.diskScan!.finds.filter { $0.kind == .installer || $0.name.hasPrefix("Holiday") }.map(\.id))
        return m
    }

    /// Invented apps, one for each kind of suggestion.
    private static func speedDay() -> Monitor {
        let m = Monitor(store: Store(writes: false))
        m.settings = Settings(); m.settings.autoDefrost = true; m.learned = Date(); m.usageLog = UsageLog(since: Date().addingTimeInterval(-9 * 86400))
        func tip(_ k: SpeedKind, _ t: String, _ d: String, _ f: [Fix]) -> Issue { Issue(id: "\(k.rawValue):\(t)", severity: .tip, title: t, detail: d, fixes: f, since: Date()) }
        m.suggestions = [
            tip(.memory, "Web Browser keeps growing", "Its memory went from 2.1 GB to 7.4 GB in about 9 hours. A restart gives that back.", [.restartApp(key: "b", name: "Web Browser"), .showApps]),
            tip(.unusual, "Notes Sync takes more than usual", "Using 140% CPU for 10 minutes. It normally stays under 15%.", [.restartApp(key: "n", name: "Notes Sync"), .slowApp(key: "n", name: "Notes Sync")]),
            tip(.forgotten, "Photo Studio hasn't been used for 6 days", "It's still open and holds 3.2 GB.", [.quitApp(key: "p", name: "Photo Studio")]),
            tip(.leftover, "Video Chat left something running", "The app is closed, but 2 helpers still run and hold 340 MB.", [.stopLeftover(key: "v", name: "Video Chat")]),
            tip(.windows, "11 Terminal windows not used for 3 days", "Every open window is something more to keep in memory and draw.", [.closeWindows(key: "t", name: "Terminal")]),
        ]
        m.startup = [StartupItem(id: "1", name: "Cleaner: HealthMonitor", cpu: 8.4, memMB: 260, job: "a"), StartupItem(id: "2", name: "Team Chat", cpu: 2.1, memMB: 1300, job: nil), StartupItem(id: "3", name: "Printer Helper", cpu: 0.02, memMB: 38, job: "c")]
        return m
    }

    /// Eight hours a day, with fewer stalls in the second week.
    private static func twoWeeks() -> [Vitals] {
        (0..<14).flatMap { d in (0..<480).map { m in
            let bad = d < 7 ? 120 : 240
            return Vitals(date: Date().addingTimeInterval(Double(d - 14) * 86400 + Double(m) * 60 + 60), load1: m % 480 < (d < 7 ? 40 : 15) ? 60 : 8, windowServer: 50, coreaudiod: m % 100 == 0 ? 90 : 8, fences: m % bad == 60 ? 150 : 0)
        } }
    }

    /// A Mac that is mostly fine, with a stall that has a likely cause and an app that keeps coming back.
    private static func stallDay() -> Monitor {
        let m = Monitor(store: Store(writes: false)), r = { var r = Reading(date: Date()); r.cores = 16; r.ramMB = 49152; r.load1 = 6; r.memFree = 62; r.windowServer = 58; r.coreaudiod = 6; r.windows = 240; r.gpu = 22; return r }()
        m.settings = Settings()
        var game = AppUsage(id: "/Applications/Puzzle Game.app", name: "Puzzle Game", kind: .app), clean = AppUsage(id: "/Applications/Cleaner.app", name: "Cleaner", kind: .agent)
        game.pids = [910]; game.cpu = 76; game.memMB = 900; clean.pids = [911]; clean.cpu = 113; clean.memMB = 240
        let procs = [(Int32(910), "/Applications/Puzzle Game.app/Contents/MacOS/Puzzle Game"), (911, "/Applications/Cleaner.app/Contents/Helpers/Monitor")].map { p in var i = ProcInfo(pid: p.0, ppid: 1, uid: getuid(), cpuSeconds: 0, rssMB: 100, path: p.1); i.exec = p.1; return i }
        var e = RuleEngine(), s = LogSlice(from: r.date.addingTimeInterval(-60), to: r.date); s.fences = 187; e.take(s)
        let issues = e.evaluate(r, apps: [clean, game], pattern: FreezeHistory.Suspect(app: game.id, name: game.name, hits: 7, of: 8, usual: 0.012))
        m.loadSample(reading: r, live: Array(repeating: r, count: 30), procs: procs, table: Dictionary(uniqueKeysWithValues: procs.map { ($0.pid, $0) }), apps: [clean, game], findings: [], issues: issues, held: [], events: [],
                     repeaters: [RepeatOffender(app: clean.id, name: clean.name, times: 9, days: 5, kinds: [.background])])
        return m
    }

    private static func save(_ view: some View, _ size: CGSize, _ url: URL, dark: Bool) async {
        let host = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: max(size.height, 100)), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.setContentSize(size.height > 0 ? size : host.fittingSize)
        try? await Task.sleep(for: .seconds(size.height > 900 || url.lastPathComponent.contains("week") ? 4 : 1))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        w.close()
    }
}
