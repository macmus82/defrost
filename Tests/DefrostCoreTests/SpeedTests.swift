import Foundation
import Testing
@testable import DefrostCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func app(_ id: String, _ mem: Double = 100, _ kind: AppKind = .app) -> AppUsage { var a = AppUsage(id: id, name: id, kind: kind); a.memMB = mem; return a }

@Suite struct DemandTests {
    /// How long until it's noticed, with the load average macOS would show for this much waiting work.
    private func noticed(_ perCore: Double, step: Double = 15, seconds: Int = 400) -> (seen: Int?, average: Int?) {
        var d = DemandTracker(), load = 8.0, seen: Int?, crossed: Int?
        d.take(load: load, at: t0, cores: 16)
        for s in stride(from: 5, through: seconds, by: 5) {
            let k = exp(-5.0 / 60); load = load * k + perCore * 16 * (1 - k)
            if load / 16 >= 2.5, crossed == nil { crossed = s }
            if s % Int(step) == 0 { d.take(load: load, at: t0.addingTimeInterval(Double(s)), cores: 16) }
            if d.ahead, seen == nil { seen = s }
        }
        return (seen, crossed)
    }
    @Test func seesItBeforeTheAverageDoes() {
        for n in [2.7, 3, 4, 5] { let r = noticed(n); #expect(r.seen == 30 && r.average! > 35) }
        #expect(noticed(2).seen == nil && noticed(1).seen == nil)
    }
    @Test func closeLooksAreFine() { #expect(noticed(4, step: 5).seen! <= 30) }
    @Test func oneSpikeIsNotEnough() {
        var d = DemandTracker(); d.take(load: 8, at: t0, cores: 16)
        d.take(load: 30, at: t0.addingTimeInterval(15), cores: 16); #expect(!d.ahead)
        d.take(load: 24, at: t0.addingTimeInterval(30), cores: 16); #expect(!d.ahead)
    }
    @Test func endsWhenItEasesAndAfterSleep() {
        var d = DemandTracker(), load = 8.0; d.take(load: load, at: t0, cores: 16)
        func go(_ n: Double, _ from: Int, _ looks: Int) { for i in 1...looks { load = load * exp(-0.25) + n * (1 - exp(-0.25)); d.take(load: load, at: t0.addingTimeInterval(Double(from + i) * 15), cores: 16) } }
        go(80, 0, 4); #expect(d.ahead)
        go(30, 4, 4); #expect(d.ahead)      // eased a little, so not over yet
        go(4, 8, 2); #expect(!d.ahead)
        go(80, 10, 3); #expect(d.ahead)
        d.take(load: 90, at: t0.addingTimeInterval(9000), cores: 16); #expect(!d.ahead)
    }
}

@Suite struct MemoryRushTests {
    @Test func namesTheAppThatGrows() {
        var m = MemoryRush(), last: MemoryRush.Grower?
        for i in 0...10 { last = m.take([app("a", 1000 + Double(i) * 400), app("b", 9000)], at: t0.addingTimeInterval(Double(i) * 30)) }
        #expect(last == .init(app: "a", name: "a", grewMB: 4000, minutes: 5))
    }
    @Test func aFreshlyOpenedAppDoesNotCount() {
        var m = MemoryRush(); _ = m.take([app("b")], at: t0); _ = m.take([app("b"), app("a", 6000)], at: t0.addingTimeInterval(60))
        #expect(m.take([app("b"), app("a", 6500)], at: t0.addingTimeInterval(100)) == nil)
    }
    @Test func theWarningComesBeforeMacOSRunsShort() {
        var e = RuleEngine(), out: [DefrostCore.Issue] = []
        for i in 0...12 {
            var r = Reading(date: t0.addingTimeInterval(Double(i) * 30)); r.cores = 16; r.ramMB = 32768
            var a = app("/Applications/Big.app", 4000 + Double(i) * 500); a.bundlePath = a.id; a.name = "Big"
            out = e.evaluate(r, apps: [a, app("rest", 20000)])
        }
        let m = out.first { $0.id == "memory" }
        #expect(m?.title == "Memory is filling up fast" && m?.detail.contains("Big grew by 5.9 GB in 6 min") == true)
        #expect(m?.fixes.first == .restartApp(key: "/Applications/Big.app", name: "Big"))
    }
}

@Suite struct HabitTests {
    private func week(days: Int = 5, cpu: Double = 10, mem: Double = 800) -> [AppMinute] {
        (0..<days).flatMap { d in (0..<120).map { m in AppMinute(date: t0.addingTimeInterval(Double(-d) * 86400 - 7200 - Double(m) * 60), slow: false, rows: [.init(key: "a", name: "a", cpu: cpu, mem: mem, gpu: 0, disk: 0)]) } }
    }
    @Test func comparesAnAppWithItself() {
        let h = Habits(week(), now: t0)
        #expect(h.unusual(app("a", 900), recentCPU: 95) == "Using 95% CPU for 10 minutes. It normally stays under 15%.")
        #expect(h.unusual(app("a", 900), recentCPU: 25) == nil)
        #expect(h.unusual(app("a", 4096), recentCPU: 5)?.contains("4.0 GB") == true)
        #expect(Habits(week(cpu: 80), now: t0).unusual(app("a", 900), recentCPU: 95) == nil)   // always this busy
        #expect(h.unusual(app("new", 9000), recentCPU: 300) == nil && h.unusual(app("a", 9000, .macOS), recentCPU: 300) == nil)
    }
    @Test func twoDaysSayTooLittle() { #expect(Habits(week(days: 2), now: t0).usual.isEmpty) }
    @Test func todayDoesNotBecomeNormal() {
        let now = (0..<59).map { AppMinute(date: t0.addingTimeInterval(-Double($0) * 60), slow: false, rows: [.init(key: "a", name: "a", cpu: 900, mem: 800, gpu: 0, disk: 0)]) }
        #expect(Habits(week() + now, now: t0).usual["a"]?.cpu == 10)
    }
    @Test func findsAClimbButNotAJump() {
        func h(_ f: (Int) -> Double) -> Habits.Climb? { Habits.climb(Dictionary(uniqueKeysWithValues: (0...10).map { ($0, f($0)) }), lastHour: 10) }
        #expect(h { 1000 + Double($0) * 200 } == .init(from: 1000, to: 3000, hours: 10))
        #expect(h { $0 < 5 ? 1000 : 3000 } == nil && h { _ in 3000 } == nil)
        #expect(h { $0 < 7 ? 5000 : 1000 + Double($0) * 300 } == nil)   // restarted three hours ago
        #expect(Habits.climb([0: 1000, 1: 1500, 2: 2000, 3: 2500, 4: 3000, 5: 3500, 6: 4000], lastHour: 20) == nil)
    }
}

@Suite struct UsageTests {
    private let day = 86400.0
    @Test func countsDaysSinceLastUse() {
        var u = UsageLog(since: t0); u.note(front: "a", window: 1, alive: [1, 2], at: t0); u.note(front: "b", window: 2, alive: [1, 2], at: t0.addingTimeInterval(4 * day))
        let now = t0.addingTimeInterval(4 * day)
        #expect(u.idleDays("a", launched: nil, now: now) == 4 && u.idleDays("b", launched: nil, now: now) == 0 && u.idleDays("never", launched: nil, now: now) == 4)
        #expect(u.idleDays("never", launched: t0.addingTimeInterval(3 * day), now: now) == 1)
        #expect(u.oldWindows(now: now) == ["a": [1]])
        u.note(front: "b", window: 2, alive: [2], at: now); #expect(u.oldWindows(now: now).isEmpty)
        u.note(front: "b", window: nil, alive: [], at: now); #expect(u.windows.count == 1)
    }
    @Test func startsAgainAfterABreak() {
        var u = UsageLog(since: t0); u.note(front: "a", window: 7, alive: [7], at: t0.addingTimeInterval(day))
        let soon = t0.addingTimeInterval(day + 600), late = t0.addingTimeInterval(day + 7200)
        #expect(UsageLog.resume(u, now: soon) == u && UsageLog.resume(u, now: late) == UsageLog(since: late) && UsageLog.resume(nil, now: late).since == late)
        #expect(try! JSONDecoder().decode(UsageLog.self, from: JSONEncoder().encode(u)) == u)
    }
}

@Suite struct LeftoverTests {
    private func p(_ pid: Int32, _ path: String, _ parent: Int32 = 1, uid: UInt32 = 501) -> ProcInfo { var i = ProcInfo(pid: pid, ppid: parent, uid: uid, cpuSeconds: 0, rssMB: 50, path: path); i.exec = path; return i }
    private func find(_ all: [ProcInfo], managed: Set<Int32> = [], missing: Set<String> = [], young: Set<Int32> = []) -> [Leftover] {
        Leftover.find(Dictionary(uniqueKeysWithValues: all.map { ($0.pid, $0) }), managed: managed, myUID: 501, myPID: 1000, old: { !young.contains($0) }, exists: { !missing.contains($0) })
    }
    private let helper = "/Applications/Chat.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"
    @Test func findsHelpersWithoutTheirApp() {
        let l = find([p(10, helper), p(11, helper, 10)])
        #expect(l.count == 1 && l[0].name == "Chat" && l[0].pids == [10, 11] && l[0].memMB == 100 && !l[0].deleted)
        #expect(find([p(10, helper), p(12, "/Applications/Chat.app/Contents/MacOS/Chat")]).isEmpty)
        #expect(find([p(10, helper)], managed: [10]).isEmpty && find([p(10, helper)], young: [10]).isEmpty && find([p(10, helper, uid: 0)]).isEmpty)
    }
    @Test func leavesWidgetsAndToolsAlone() {
        let c = "/Applications/Chat.app/Contents/"
        #expect(find([p(1, "/x"), p(20, c + "PlugIns/W.appex/Contents/MacOS/W"), p(21, c + "XPCServices/S.xpc/Contents/MacOS/S"), p(22, c + "Library/LoginItems/L.app/Contents/MacOS/L"), p(23, "/usr/local/bin/server"), p(24, "/System/Applications/Mail.app/Contents/Helpers/h")]).isEmpty)
    }
    @Test func noticesADeletedApp() {
        let main = "/Applications/Gone.app/Contents/MacOS/Gone"
        #expect(find([p(30, main)], missing: [main]).first?.deleted == true && find([p(30, main)]).isEmpty)
    }
}

@Suite struct StartupTests {
    @Test func addsUpEverythingItStarted() {
        func p(_ pid: Int32, _ parent: Int32, _ s: Double) -> ProcInfo { ProcInfo(pid: pid, ppid: parent, uid: 501, cpuSeconds: s, rssMB: 100, path: "/x") }
        let t = Dictionary(uniqueKeysWithValues: [p(5, 1, 30), p(6, 5, 20), p(7, 6, 10), p(8, 1, 999)].map { ($0.pid, $0) })
        let c = StartupItem.cost(of: [5], in: t) { _ in 600 }
        #expect(c.cpu == 10 && c.memMB == 300)
        #expect(StartupItem.cost(of: [5], in: t) { _ in 20 }.cpu == 0)
        #expect(StartupItem(id: "a", name: "a", cpu: 0, memMB: 30, job: nil).cost == "Hardly any CPU, 30 MB")
    }
}
