import Foundation
import Testing
@testable import DefrostCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func app(_ n: String, cpu: Double = 0, kind: AppKind = .app) -> AppUsage { var a = AppUsage(id: n, name: n, kind: kind); a.cpu = cpu; return a }

@Suite struct StallTests {
    private func issues(_ s: LogSlice, _ apps: [AppUsage], load: Double = 5, pattern: FreezeHistory.Suspect? = nil, handsOff: Bool = false) -> [DefrostCore.Issue] {
        var e = RuleEngine(), r = Reading(date: t0 + 5); r.cores = 16; r.load1 = load
        e.take(s); return e.evaluate(r, apps: apps, pattern: pattern, handsOff: { _ in handsOff })
    }
    private func slice(fences: Int = 0, pings: [Int32: Int] = [:]) -> LogSlice {
        var s = LogSlice(from: t0 - 60, to: t0); s.fences = fences; s.pingPids = pings; s.pings = pings.values.reduce(0, +)
        s.keepVisible { $0 < 100 ? "Notes" : nil }; return s
    }
    @Test func invisibleHelpersAreNotAStall() {
        // A real minute: five macOS helpers without a window, five unanswered questions each.
        #expect(issues(slice(pings: [101: 5, 102: 5, 103: 5, 104: 5, 105: 5]), [app("Notes")]).isEmpty)
    }
    @Test func anAppYouSeeIs() {
        #expect(issues(slice(pings: [7: 2]), [app("Notes")]).isEmpty)
        let i = issues(slice(pings: [7: 5]), [app("Notes")])
        #expect(i.map(\.title) == ["Notes was slow to answer"] && i[0].fixes.first == .restartApp(key: "Notes", name: "Notes") && i[0].app == "Notes")
    }
    @Test func saysSoWhenNothingPointsToOneApp() {
        let i = issues(slice(fences: 180), [app("Busy", cpu: 90)])[0]
        #expect(i.title == "The screen stalled" && i.detail.contains("Nothing points to one app. Busiest: Busy 90%") && i.app == nil && i.fixes == [.showApps])
    }
    @Test func crowdingNeedsARealCrowd() {
        #expect(issues(slice(fences: 9), [app("Xcode", cpu: 830)], load: 97).first { $0.id == "stall" }?.detail.contains("Most likely Xcode: it's using 8.3 of 16 cores") == true)
        #expect(issues(slice(fences: 9), [app("Xcode", cpu: 830)], load: 10)[0].detail.contains("Nothing points"))
        #expect(issues(slice(fences: 9), [app("mds", cpu: 830, kind: .macOS)], load: 30)[0].app == nil)
    }
    @Test func aPatternIsAHintAndProtectedAppsAreNotOffered() {
        let p = FreezeHistory.Suspect(app: "J", name: "J", hits: 7, of: 8, usual: 0.004)
        let i = issues(slice(fences: 180), [app("J", cpu: 60)], pattern: p)[0]
        #expect(i.detail.contains("busy in 7 of the last 8 stalls, but only under 1% of the time otherwise") && i.app == "J" && i.fixes.first == .slowApp(key: "J", name: "J"))
        #expect(issues(slice(fences: 180), [app("J", cpu: 60)], pattern: p, handsOff: true)[0].fixes == [.showApps])
    }
}

@Suite struct FreezeHistoryTests {
    /// A stall every hour for ten hours. `cpu` says how busy each app is, given the minute and whether the screen stalls then.
    private func run(hours: Int = 10, _ cpu: (Int, Bool) -> [String: Double]) -> FreezeHistory {
        var h = FreezeHistory()
        for m in 0..<(hours * 60) { let s = m % 60 == 30; h.add(at: t0 + Double(m) * 60, stalled: s, rows: cpu(m, s).map { .init(key: $0.key, name: $0.key, cpu: $0.value, mem: 0, gpu: 0, disk: 0) }) }
        return h
    }
    @Test func findsTheAppThatIsOnlyBusyThen() {
        let h = run { _, s in s ? ["always": 80, "culprit": 60] : ["always": 80, "culprit": 3] }
        #expect(h.count == 10)
        let s = h.suspect(busyNow: ["always", "culprit"])
        #expect(s?.app == "culprit" && s?.hits == 8 && s?.of == 8)
        #expect(h.suspect(busyNow: ["always"]) == nil)   // it has to be busy now as well
        #expect(h.suspect(busyNow: ["culprit"]) { $0 == "culprit" } == nil)
    }
    @Test func fewStallsProveNothing() { #expect(run(hours: 3) { _, s in s ? ["culprit": 60] : [:] }.suspect(busyNow: ["culprit"]) == nil) }
    @Test func countsAppsBusyJustBefore() { #expect(run { m, _ in m % 60 == 29 ? ["culprit": 60] : [:] }.suspect(busyNow: ["culprit"])?.hits == 8) }
    @Test func stallsInARowAreOne() {
        var h = FreezeHistory(); for m in 0..<5 { h.add(at: t0 + Double(m) * 60, stalled: true, rows: []) }
        #expect(h.count == 1)
    }
}

@Suite struct RepeatTests {
    private func at(_ hours: Double, _ kind: Offense.Kind = .background) -> Offense { Offense(date: t0 + hours * 3600, app: "a", name: "A", kind: kind) }
    private let now = t0 + 6 * 86400
    @Test func threeTimesOnTwoDays() {
        #expect(RepeatOffender.find([at(0), at(2), at(30)], now: now).map(\.times) == [3])
        #expect(RepeatOffender.find([at(0), at(0.2), at(0.9), at(30)], now: now).isEmpty)   // up and down within the hour is once
        #expect(RepeatOffender.find([at(0), at(1.5), at(3)], now: now).isEmpty || Calendar.current.startOfDay(for: t0) != Calendar.current.startOfDay(for: t0 + 3 * 3600))
        #expect(RepeatOffender.find([at(0), at(2), at(30)], now: now + 7 * 86400).isEmpty)
    }
    @Test func decidingStartsTheCountAgain() {
        let all = [at(0), at(24), at(48), at(72), at(96)]
        #expect(RepeatOffender.find(all, now: now, settled: ["a": t0 + 50 * 3600]).isEmpty)
        #expect(RepeatOffender.find(all, now: now, settled: ["a": t0 + 1 * 3600]).first?.times == 4)
        #expect(RepeatOffender.find(all, now: now, settled: ["a": .distantFuture]).isEmpty)
    }
    @Test func readsOlderTimelines() {
        #expect(Offense.read(title: "CleanUp 5 keeps working in the background")?.name == "CleanUp 5")
        #expect(Offense.read(title: "Over: CleanUp 5 keeps working in the background") == nil)
        #expect(Offense.read(title: "The screen stalled") == nil)
    }
    @Test func theWarningOffersTheLastingFix() {
        var a = AppUsage(id: "h", name: "Helper", kind: .agent); a.cpu = 110
        let f = Finding(app: "h", name: "Helper", kind: .cpu, serious: false, text: "Using 110% CPU", since: t0 - 900)
        var e = RuleEngine(), r = Reading(date: t0); r.cores = 16
        #expect(e.evaluate(r, apps: [a], findings: [f], repeaters: ["h"]).first?.fixes.first == .keepSlow(key: "h", name: "Helper"))
        #expect(e.evaluate(r, apps: [a], findings: [f]).first?.fixes.first == .slowApp(key: "h", name: "Helper"))
    }
    @Test func theBusiestJobComesFirst() {
        func p(_ pid: Int32, _ secs: Double) -> ProcInfo { ProcInfo(pid: pid, ppid: 1, uid: 501, cpuSeconds: secs, rssMB: 1, path: "/Applications/C.app/Contents/MacOS/x\(pid)") }
        #expect(AppGrouper.group([p(10, 5), p(11, 900)], jobs: [10: "menu", 11: "monitor"]).first?.jobs == ["monitor", "menu"])
    }
}
