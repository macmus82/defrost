import Foundation
import Testing
@testable import DefrostCore

private let t0 = LogParser.date("2026-12-24 06:43:00.000000+0000")!
private func proc(_ pid: Int32, _ path: String, cpu: Double = 0, ppid: Int32 = 1, uid: UInt32 = 501, secs: Double = 0) -> ProcInfo {
    ProcInfo(pid: pid, ppid: ppid, uid: uid, cpuSeconds: secs, rssMB: 10, path: path, cpu: cpu)
}

@Suite struct ParsingTests {
    @Test func cpuTimes() {
        #expect(PS.seconds("425:46.02") == 25546.02)
        #expect(PS.seconds("1:02:03") == 3723)
        #expect(PS.seconds("2-01:00:00") == 176400)
        #expect(PS.seconds("abc") == nil)
    }

    @Test func psLinesKeepSpacesInPaths() {
        let p = PS.parse("  816     1   501  60:37.93  30720 /Library/Audio/Audio Routing Kit (ARK).app/Contents/MacOS/arkaudiod\ngarbage\n")
        #expect(p.count == 1)
        #expect(p[0].name == "arkaudiod")
        #expect(p[0].appName == "Audio Routing Kit (ARK)")
        #expect(p[0].rssMB == 30)
    }

    @Test func cpuPercentHandlesNewAndReusedPids() {
        let old: [Int32: ProcInfo] = [1: proc(1, "/a", secs: 10), 2: proc(2, "/old", secs: 500)]
        let now = PS.addCPU([proc(1, "/a", secs: 15), proc(2, "/new", secs: 2), proc(3, "/c", secs: 1)], previous: old, elapsed: 10)
        #expect(now.map { Int($0.cpu.rounded()) } == [50, 20, 10])
    }

    @Test func originWalksUpToTheApp() {
        let table: [Int32: ProcInfo] = [10: proc(10, "/Applications/Chat.app/Contents/MacOS/Chat"), 11: proc(11, "/bin/zsh", ppid: 10)]
        #expect(PS.origin(of: proc(12, "/usr/bin/python3", ppid: 11), in: table) == "Chat")
        #expect(PS.origin(of: table[10]!, in: table) == nil)
    }

    @Test func spawnCountWraps() {
        #expect(PS.spawned(from: 100, to: 150) == 50)
        #expect(PS.spawned(from: 99990, to: 10) == 19)
    }

    @Test func logDatesKeepFractions() {
        let d = LogParser.date("2026-12-24 06:43:10.459337+0000")!
        #expect(abs(d.timeIntervalSince(t0) - 10.459337) < 0.0001)
    }

    @Test func vitalsLine() {
        let v = Vitals.parse("2026-12-24 07:06:18 load=15.97/14.59/11.95 memfree=67% swap=6670.56M WS=60.4%cpu,189MB disp=5 coreaudiod=16.6 fence=2 cursor=0 audio=7 top=[x:1 ]")!
        #expect(v.load1 == 15.97 && v.windowServer == 60.4 && v.coreaudiod == 16.6 && v.fences == 2 && v.overloads == 7 && v.swapMB == 6670.56)
    }

    @Test func compressedMemoryFromTop() {
        let c = PS.parseCompressed("Processes: 3 total\nPID    CMPRS\n22780  18G  \n5256*  0B   \n99732  35M+ \n12     2048K\n")
        #expect(c == [22780: 18432, 5256: 0, 99732: 35, 12: 2])
    }

    @Test func launchctlOutput() {
        let l = Launchctl.parseList("PID\tStatus\tLabel\n816\t0\tcom.rogueamoeba.arkaudiod\n-\t2\tcom.example.keepalive\n")
        #expect(l["com.rogueamoeba.arkaudiod"]?.pid == 816)
        #expect(l["com.example.keepalive"]?.pid == nil && l["com.example.keepalive"]?.exit == 2)
        #expect(Launchctl.parseDisabled("\t\t\"a.b\" => disabled\n\t\t\"c.d\" => enabled\n") == ["a.b"])
    }
}

@Suite struct LogTests {
    private func line(_ ts: String, _ msg: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: ["timestamp": ts, "eventMessage": msg]), encoding: .utf8)!
    }

    @Test func slowSwitchAcrossTwoSlicesIsMeasured() {
        // FreezeWatch throws away anything of 5 s or more; this is a 7 s switch cut in half by the slice boundary.
        var stage = StageTracker()
        let a = LogParser.parse(line("2026-12-24 06:43:58.000000+0000", "[AA] 'stageTransition' activity did begin"),
                                from: t0, to: t0 + 60, complete: true, stage: &stage)
        let b = LogParser.parse(line("2026-12-24 06:44:05.000000+0000", "[AA] 'stageTransition' activity did complete"),
                                from: t0 + 60, to: t0 + 120, complete: true, stage: &stage)
        #expect(a.switches.isEmpty)
        #expect(b.switches.map(\.ms) == [7000])
    }

    @Test func countsOnlyInsideTheSlice() {
        var stage = StageTracker()
        let text = [line("2026-12-24 06:42:59.900000+0000", "timed out fence 1"), line("2026-12-24 06:43:01.000000+0000", "timed out fence 2"),
                    line("2026-12-24 06:43:02.000000+0000", "pid 42 failed to act on a ping it dequeued before timing out."),
                    line("2026-12-24 06:43:03.000000+0000", " HALS_OverloadMessage.cpp:138    Audio IO Overload thread: 1652e8 inputs: '<private>' outputs: '<private>'"),
                    line("2026-12-24 06:43:03.010000+0000", "Sending message. { message=[\"HostApplicationDisplayID\": com.apple.WebKit.GPU, \"overload_type\": ClientTimeoutStart, \"x\": 1<…> }"),
                    line("2026-12-24 06:43:03.020000+0000", "Sending message. { message=[\"HostApplicationDisplayID\": com.other, \"overload_type\": ClientTimeoutEnd, \"x\": 1<…> }"),
                    "{\"count\":4,\"finished\":1}"].joined(separator: "\n")
        let s = LogParser.parse(text, from: t0, to: t0 + 60, complete: true, stage: &stage)
        #expect(s.fences == 1 && s.pings == 1 && s.pingPids == [42: 1])
        #expect(s.overloads == 1 && s.overloadApps == ["com.apple.WebKit.GPU": 1])
    }
}

@Suite struct RuleTests {
    private func reading(_ s: Double, _ change: (inout Reading) -> Void = { _ in }) -> Reading {
        var r = Reading(date: t0 + s); r.cores = 16; r.arkaudiod = 5; change(&r); return r
    }

    @Test func quietMacHasNoIssues() {
        var e = RuleEngine()
        #expect(e.evaluate(reading(0) { $0.load1 = 14; $0.windowServer = 60; $0.coreaudiod = 20; $0.swapMB = 6000 }, apps: []).isEmpty)
    }

    @Test func overloadNeedsToLastAndThenEscalates() {
        var e = RuleEngine()
        #expect(e.evaluate(reading(0) { $0.load1 = 45 }, apps: []).isEmpty)
        #expect(e.evaluate(reading(60) { $0.load1 = 45 }, apps: []).first?.severity == .warning)
        _ = e.evaluate(reading(70) { $0.load1 = 120 }, apps: [])
        #expect(e.evaluate(reading(101) { $0.load1 = 120 }, apps: []).first?.severity == .critical)
    }

    @Test func issueDoesNotFlickerButDoesClear() {
        var e = RuleEngine()
        _ = e.evaluate(reading(0) { $0.coreaudiod = 90 }, apps: [])
        #expect(e.evaluate(reading(30) { $0.coreaudiod = 90 }, apps: []).map(\.id) == ["coreaudiod"])
        #expect(e.evaluate(reading(40) { $0.coreaudiod = 60 }, apps: []).map(\.id) == ["coreaudiod"])
        #expect(e.evaluate(reading(65) { $0.coreaudiod = 60 }, apps: []).isEmpty)
    }

    @Test func stuckHelperTakesFiveMinutes() {
        var e = RuleEngine()
        for s in stride(from: 0.0, through: 290, by: 10) { #expect(e.evaluate(reading(s) { $0.arkaudiod = 70 }, apps: []).isEmpty) }
        let hit = e.evaluate(reading(300) { $0.arkaudiod = 70 }, apps: [])
        #expect(hit.first?.id == "ark" && hit.first?.fixes.first == .restartArk)
    }

    @Test func sleepDoesNotCountAsHighUsage() {
        var e = RuleEngine()
        _ = e.evaluate(reading(0) { $0.arkaudiod = 70 }, apps: [])
        #expect(e.evaluate(reading(3600) { $0.arkaudiod = 70 }, apps: []).isEmpty)
    }

    @Test func missingHelperOnlyCountsIfItWasThere() {
        var never = RuleEngine()
        _ = never.evaluate(reading(0) { $0.arkaudiod = nil }, apps: [])
        #expect(never.evaluate(reading(60) { $0.arkaudiod = nil }, apps: []).isEmpty)
        var had = RuleEngine()
        _ = had.evaluate(reading(0), apps: [])
        _ = had.evaluate(reading(10) { $0.arkaudiod = nil }, apps: [])
        #expect(had.evaluate(reading(41) { $0.arkaudiod = nil }, apps: []).map(\.id) == ["ark"])
    }

    @Test func swapGrowthNotSwapSize() {
        var e = RuleEngine()
        for s in stride(from: 0.0, through: 290, by: 10) { #expect(e.evaluate(reading(s) { $0.swapMB = 9000 }, apps: []).isEmpty) }
        #expect(e.evaluate(reading(300) { $0.swapMB = 11500 }, apps: []).map(\.id) == ["memory"])
    }

    @Test func oldLogSlicesExpire() {
        var e = RuleEngine()
        var s = LogSlice(from: t0 - 60, to: t0); s.fences = 30
        e.take(s)
        #expect(e.evaluate(reading(5), apps: []).map(\.id) == ["stall"])
        #expect(e.evaluate(reading(200), apps: []).isEmpty)
    }

    @Test func criticalComesFirst() {
        var e = RuleEngine()
        var s = LogSlice(from: t0 - 60, to: t0); s.fences = 30; e.take(s)
        _ = e.evaluate(reading(0) { $0.memPressure = 4 }, apps: [])
        #expect(e.evaluate(reading(10) { $0.memPressure = 4 }, apps: []).map(\.id) == ["memory", "stall"])
    }
}

@Suite struct PolicyTests {
    private func at(_ s: String) -> Date { LogParser.date(s + ".000000+0000")! }

    @Test func quietHours() {
        let day = QuietHours(on: true, from: 540, to: 1020, zone: "GMT")
        #expect(!day.contains(at("2026-12-23 08:59:00")) && day.contains(at("2026-12-23 09:00:00")))
        #expect(day.contains(at("2026-12-23 16:59:00")) && !day.contains(at("2026-12-23 17:00:00")))
        #expect(!day.contains(at("2026-12-26 10:00:00")))  // Saturday
        #expect(!QuietHours(from: 540, to: 1020, zone: "GMT").contains(at("2026-12-23 10:00:00")))  // off until you switch it on
        #expect(QuietHours(on: true, from: 540, to: 1020, zone: "America/New_York").contains(at("2026-12-23 14:00:00")))
    }

    @Test func quietHoursPastMidnight() {
        let night = QuietHours(on: true, from: 22 * 60, to: 6 * 60, zone: "GMT")
        #expect(night.contains(at("2026-12-25 23:00:00")) && night.contains(at("2026-12-26 05:59:00")))  // Friday night, into Saturday
        #expect(!night.contains(at("2026-12-26 06:00:00")) && !night.contains(at("2026-12-26 23:00:00")))
        #expect(!night.contains(at("2026-12-28 05:00:00")))  // Sunday night, into Monday
    }

    @Test func calmLeavesAppsSystemAndProtectedAlone() {
        let procs = [
            proc(10, "/opt/homebrew/bin/python3", cpu: 300), proc(11, "/Users/me/build/trainer", cpu: 480),
            proc(12, "/Applications/Editor.app/Contents/MacOS/Editor", cpu: 90),
            proc(13, "/Applications/Chat.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", cpu: 90),
            proc(14, "/Applications/Stream.app/Contents/MacOS/Stream", cpu: 90),
            proc(15, "/System/Library/CoreServices/WindowManager.app/Contents/MacOS/WindowManager", cpu: 90),
            proc(16, "/usr/libexec/something", cpu: 90), proc(17, "/tmp/root", cpu: 90, uid: 0), proc(18, "/tmp/small", cpu: 5),
        ]
        let c = Policy.calmCandidates(procs, appBundles: ["/Applications/Editor.app", "/Applications/Chat.app"], appPIDs: [12], myUID: 501, myPID: 999, protected: ["Stream"])
        #expect(c.map(\.pid) == [11, 10])
    }

    @Test func disguisedNameDoesNotGetPastTheChecks() {
        var p = proc(20, "worker", cpu: 90)
        p.exec = "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock"
        #expect(!Policy.canTouch(p, myUID: 501, myPID: 1))
        p.exec = "/Applications/Stream.app/Contents/MacOS/Stream"
        #expect(Policy.calmCandidates([p], appBundles: [], appPIDs: [], myUID: 501, myPID: 1, protected: ["Stream"]).isEmpty)
    }
}

@Suite struct RateTests {
    private func own(_ pid: Int32, _ path: String, ppid: Int32 = 1, secs: Double, child: Double = 0, disk: Double = 0, wake: Double = 0, gpu: Double = 0) -> ProcInfo {
        var p = proc(pid, path, ppid: ppid, secs: secs); p.totals = .init(footprintMB: 100, childSeconds: child, diskMB: disk, wakeups: wake, gpuSeconds: gpu); return p
    }

    @Test func ratesComeFromTheDifference() {
        let old = [Int32(1): own(1, "/a", secs: 10, disk: 100, wake: 1000, gpu: 2)]
        let now = PS.addRates([own(1, "/a", secs: 10, disk: 300, wake: 6000, gpu: 7)], previous: old, elapsed: 10)
        #expect(now[0].diskMBs == 20 && now[0].wakeups == 500 && now[0].gpu == 50)
    }

    @Test func helpersThatCameAndWentAreCountedOnce() {
        // The shell gained 12 s from finished children. 8 s of that belong to a compiler that was in the last list with 8 s used.
        let old = [Int32(1): own(1, "/shell", secs: 1, child: 0), Int32(2): own(2, "/cc", ppid: 1, secs: 8)]
        let now = PS.addRates([own(1, "/shell", secs: 1, child: 12)], previous: old, elapsed: 10)
        #expect(abs(now[0].hiddenCPU - 40) < 1)
    }

    @Test func aWholeTreeEndingAtOnceIsCountedOnce() {
        // shell > build > compiler. Both end together, so the shell inherits the compiler's 30 s, which the last list already showed.
        let old = [Int32(1): own(1, "/shell", secs: 1), Int32(2): own(2, "/build", ppid: 1, secs: 2, child: 5), Int32(3): own(3, "/cc", ppid: 2, secs: 30)]
        let now = PS.addRates([own(1, "/shell", secs: 1, child: 38)], previous: old, elapsed: 10)
        #expect(abs(now[0].hiddenCPU - 10) < 1)
    }

    @Test func aReusedPidStartsFromZero() {
        let old = [Int32(1): own(1, "/old", secs: 10, disk: 9000)]
        let now = PS.addRates([own(1, "/new", secs: 0, disk: 50)], previous: old, elapsed: 10)
        #expect(now[0].diskMBs >= 0 && now[0].diskMBs <= 5)
    }
}

@Suite struct GroupTests {
    @Test func helpersBelongToTheOutermostApp() {
        #expect(AppGrouper.bundle("/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper") == "/Applications/Google Chrome.app")
        #expect(AppGrouper.bundle("/usr/bin/python3") == nil)
    }

    @Test func addsUpAndSortsIntoKinds() {
        var web = proc(5, "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent", cpu: 40); web.responsible = 4
        let list = [proc(11, "/Applications/A.app/Contents/MacOS/A", cpu: 10), proc(2, "/Applications/A.app/Contents/Helpers/H.app/Contents/MacOS/H", cpu: 25, ppid: 11),
                    proc(3, "/opt/bin/tool", cpu: 90, ppid: 11), proc(4, "/Applications/Mail2.app/Contents/MacOS/Mail2", cpu: 1), web,
                    proc(6, "/usr/libexec/syspolicyd", cpu: 60, uid: 0), proc(7, "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow", cpu: 1)]
        let by = Dictionary(uniqueKeysWithValues: AppGrouper.group(list, regular: ["/Applications/A.app"], front: 11, hung: [2], windows: [11: 3, 2: 4]).map { ($0.name, $0) })
        #expect(by["A"]?.cpu == 35 && by["A"]?.kind == .app && by["A"]?.windows == 7 && by["A"]?.front == true && by["A"]?.hung == true)
        #expect(by["tool"]?.kind == .tool && by["tool"]?.origin == "A")
        #expect(by["Mail2"]?.cpu == 41 && by["Mail2"]?.kind == .agent)   // its web page helper counts towards it
        #expect(by["syspolicyd"]?.kind == .macOS && by["loginwindow"]?.kind == .macOS)
    }

    @Test func countsCopiesButNotHelpers() {
        let g = "/Applications/G.app/Contents/MacOS/G"
        let one = [proc(20, g, ppid: 1), proc(21, g, ppid: 20), proc(22, "/Applications/G.app/Contents/Frameworks/H.app/Contents/MacOS/H", ppid: 1), proc(23, "/Applications/G.app/Contents/Frameworks/H.app/Contents/MacOS/H", ppid: 1)]
        #expect(AppGrouper.group(one).first?.copies == 1)
        #expect(AppGrouper.group(one + [proc(30, g, ppid: 5), proc(31, g, ppid: 6)]).first?.copies == 3)
    }

    @Test func compressedMemoryWeighsLess() {
        var a = AppUsage(id: "a", name: "a", kind: .app); a.memMB = 18_000; a.compressedMB = 18_000
        var b = a; b.compressedMB = 0; b.residentMB = 3000
        #expect(a.realMB == 6000 && a.graphicsMB == 0 && b.realMB == 18_000 && b.graphicsMB == 15_000)
        #expect(a.impact(cores: 16, ramMB: 49152) < b.impact(cores: 16, ramMB: 49152))
    }
}

@Suite struct CulpritTests {
    /// Runs one app through the engine every 10 seconds and returns what's said at the end.
    private func run(_ minutes: Double, kind: AppKind = .agent, engine: inout CulpritEngine, _ change: (Double, inout AppUsage) -> Void) -> [Finding] {
        var out: [Finding] = []
        for s in stride(from: 0.0, through: minutes * 60, by: 10) {
            var a = AppUsage(id: "x", name: "X", kind: kind); change(s / 60, &a)
            out = engine.evaluate([a], at: t0 + s, cores: 16, ramMB: 49152)
        }
        return out
    }
    private func kinds(_ minutes: Double, kind: AppKind = .agent, _ change: (Double, inout AppUsage) -> Void) -> [Finding.Kind] {
        var e = CulpritEngine(); return run(minutes, kind: kind, engine: &e, change).map(\.kind)
    }

    @Test func quietAppsAreLeftAlone() { #expect(kinds(60) { _, a in a.cpu = 20; a.memMB = 800; a.gpu = 5; a.wakeups = 200; a.diskMBs = 1 }.isEmpty) }
    @Test func aShortBurstIsFine() { #expect(kinds(20) { m, a in a.cpu = m < 2 ? 900 : 5 }.isEmpty) }
    @Test func backgroundCPU() {
        #expect(kinds(4) { _, a in a.cpu = 110 }.isEmpty)
        #expect(kinds(7) { _, a in a.cpu = 110 } == [.cpu])
    }
    @Test func theAppYouAreUsingMayBeBusy() { #expect(kinds(10, kind: .app) { _, a in a.cpu = 150; a.front = true }.isEmpty) }
    @Test func takingAQuarterOfTheMacIsSerious() {
        var e = CulpritEngine()
        let f = run(5, kind: .app, engine: &e) { _, a in a.cpu = 700; a.front = true }
        #expect(f.map(\.kind) == [.cpu] && f[0].serious)
    }
    @Test func hiddenHelpers() { #expect(kinds(5) { _, a in a.hiddenCPU = 90 } == [.bursts]) }
    @Test func bigMemorySaysWhatKind() {
        var e = CulpritEngine()
        let squeezed = run(1, engine: &e) { _, a in a.memMB = 18_432; a.residentMB = 200; a.compressedMB = 18_000 }
        #expect(squeezed.map(\.kind) == [.memory] && !squeezed[0].serious && squeezed[0].text.contains("compressed 18 GB"))
        e = CulpritEngine()
        let graphics = run(1, engine: &e) { _, a in a.memMB = 28_672; a.residentMB = 13_000; a.copies = 15 }
        #expect(graphics[0].serious && graphics[0].text.contains("15 GB is graphics memory") && graphics[0].text.contains("in 15 copies") && !graphics[0].text.contains("compressed"))
        #expect(graphics[0].short == "Holds 28 GB of memory, 58% of this Mac's, in 15 copies")
    }
    @Test func aLeakClimbsButAJumpDoesNot() {
        #expect(kinds(60) { m, a in a.memMB = 500 + m * 50; a.residentMB = a.memMB } == [.leak])
        #expect(kinds(60) { m, a in a.memMB = m < 20 ? 500 : 3000; a.residentMB = a.memMB }.isEmpty)
    }
    @Test func hangs() {
        #expect(kinds(0.1) { _, a in a.hung = true }.isEmpty)
        #expect(kinds(0.5) { _, a in a.hung = true } == [.hung])
    }
    @Test func diskGraphicsAndWakeups() { #expect(Set(kinds(7) { _, a in a.diskMBs = 90; a.gpu = 60; a.wakeups = 3000 }) == [.disk, .gpu, .wakeups]) }
    @Test func sleepForgetsThePast() {
        var e = CulpritEngine()
        _ = run(4.5, engine: &e) { _, a in a.cpu = 110 }
        var a = AppUsage(id: "x", name: "X", kind: .agent); a.cpu = 110
        #expect(e.evaluate([a], at: t0 + 9000, cores: 16, ramMB: 49152).isEmpty)
    }
}

@Suite struct AppIssueTests {
    private func issues(_ a: AppUsage, minutes: Double) -> [DefrostCore.Issue] {
        var c = CulpritEngine(), e = RuleEngine(), out: [DefrostCore.Issue] = []
        for s in stride(from: 0.0, through: minutes * 60, by: 10) {
            var r = Reading(date: t0 + s); r.cores = 16; r.ramMB = 49152
            out = e.evaluate(r, apps: [a], findings: c.evaluate([a], at: r.date, cores: 16, ramMB: r.ramMB))
        }
        return out
    }
    @Test func hungAppOffersARestart() {
        var a = AppUsage(id: "/Applications/A.app", name: "A", kind: .app, bundlePath: "/Applications/A.app"); a.hung = true
        #expect(issues(a, minutes: 1).first?.fixes.first == .restartApp(key: a.id, name: "A"))
        a.kind = .macOS   // never something like loginwindow
        #expect(issues(a, minutes: 1).first?.fixes == [.showApps])
    }
    @Test func onlyBackgroundWorkInterrupts() {
        var a = AppUsage(id: "h", name: "Helper", kind: .agent); a.cpu = 110; a.jobs = ["com.x.helper"]
        #expect(issues(a, minutes: 9).isEmpty)
        #expect(issues(a, minutes: 12).map(\.id) == ["background:h"])
        a.kind = .tool
        #expect(issues(a, minutes: 12).isEmpty)
    }
    @Test func fullDisk() {
        var e = RuleEngine(), r = Reading(date: t0); r.diskFreeGB = 9; r.diskTotalGB = 1000
        #expect(e.evaluate(r, apps: []).map(\.id) == ["disk"])
    }
}

@Suite struct HistoryTests {
    private func minute(_ i: Int, slow: Bool, _ cpu: [String: Double]) -> AppMinute {
        AppMinute(date: t0 + Double(i) * 60, slow: slow, rows: cpu.map { .init(key: $0.key, name: $0.key, cpu: $0.value, mem: 100, gpu: 0, disk: 0) })
    }
    @Test func picksOutWhatIsBusyWhenItIsSlow() {
        let all = (0..<100).map { i in minute(i, slow: i < 20, i < 20 ? ["always": 60, "culprit": 300] : ["always": 60]) }
        let r = LookBack.rank(all)
        #expect(r.slow == 20 && r.calm == 80 && r.suspects.first?.id == "culprit")
        #expect(r.suspects.filter(\.standsOut).map(\.id) == ["culprit"])
        #expect(abs((r.suspects.first { $0.id == "always" }?.coreHours ?? 0) - 1) < 0.001)
    }
    @Test func tooFewSlowMinutesProveNothing() {
        #expect(LookBack.rank((0..<50).map { minute($0, slow: $0 < 3, ["x": $0 < 3 ? 500 : 0]) }).suspects.allSatisfy { !$0.standsOut })
    }
    @Test func systemReports() {
        #expect(SystemReport.parse("Foo Helper_2026-12-24-064300_Mac.cpu_resource.diag")?.kind == .cpu)
        #expect(SystemReport.parse("App-2026-12-24-064300.ips").map { [$0.name, $0.kind.rawValue] } == ["App", "crash"])
        #expect(SystemReport.parse("JetsamEvent-2026-12-24-064300.ips")?.kind == .memory)
        #expect(SystemReport.parse("ExcUserFault_x-2026-12-24-064300.ips") == nil && SystemReport.parse("notes.txt") == nil)
        let o = SystemReport.offenders([.init(name: "A", date: t0, kind: .crash), .init(name: "A", date: t0, kind: .crash), .init(name: "B", date: t0 - 1e6, kind: .cpu)], since: t0 - 10)
        #expect(o.map(\.name) == ["A"] && o[0].words == "crashed 2 times")
    }
}
