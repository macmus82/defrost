import Foundation
import Testing
@testable import DefrostCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func issue(_ id: String, _ s: Severity = .warning, since: Date) -> DefrostCore.Issue { DefrostCore.Issue(id: id, severity: s, title: id, detail: "", fixes: [], since: since) }

@Suite struct EpisodeTests {
    /// Runs `minutes` of 10-second looks; `active` says what's wrong at each second.
    private func run(_ minutes: Int, _ active: (Double) -> [DefrostCore.Issue]) -> (began: Int, announced: Int, ended: [EpisodeTracker.Ended], last: EpisodeTracker.Step) {
        var t = EpisodeTracker(), b = 0, a = 0, e: [EpisodeTracker.Ended] = [], last = EpisodeTracker.Step()
        for s in stride(from: 0.0, through: Double(minutes) * 60, by: 10) {
            last = t.take(active(s), at: t0 + s); b += last.began.count; a += last.announce.count; e += last.ended
        }
        return (b, a, e, last)
    }

    @Test func aStallThatMovesItsStartKeepsTheRealOne() {
        // The log rule names a new start every minute. That made a long stall "last about 2 min".
        let r = run(60) { s in s <= 1800 ? [issue("stall", since: t0 + (s / 60).rounded(.down) * 60)] : [] }
        #expect(r.began == 1 && r.ended.count == 1)
        #expect(r.ended.first?.text == "Lasted about 30 min.")
    }
    @Test func comingBackSoonIsTheSameProblem() {
        let r = run(60) { s in s < 1800 && Int(s / 120) % 2 == 0 ? [issue("stall", since: t0 + s)] : [] }
        #expect(r.began == 1 && r.ended.count == 1 && r.ended[0].times == 8)
        #expect(r.announced == 1)   // each is short, but the third in a row is worth saying
    }
    @Test func aLongQuietSpellStartsANewOne() {
        let r = run(60) { s in s < 60 || s > 1800 && s < 1860 ? [issue("stall", since: t0 + s)] : [] }
        #expect(r.began == 2 && r.ended.count == 2)
    }
    @Test func lastingProblemsInterruptOnce() {
        #expect(run(200) { _ in [issue("stall", since: t0)] }.announced == 1)
        #expect(run(4) { _ in [issue("stall", since: t0)] }.announced == 0)
        #expect(run(1) { _ in [issue("hung:x", since: t0)] }.announced == 1)
    }
    @Test func gettingWorseInterruptsAgain() {
        #expect(run(20) { s in [issue("load", s < 600 ? .warning : .critical, since: t0)] }.announced == 2)
        #expect(run(1) { _ in [issue("load", .critical, since: t0)] }.announced == 1)
    }
    @Test func sleepEndsWhatWasGoingOn() {
        var t = EpisodeTracker()
        _ = t.take([issue("load", since: t0)], at: t0); _ = t.take([issue("load", since: t0)], at: t0 + 60)
        let s = t.take([issue("load", since: t0)], at: t0 + 8 * 3600)
        #expect(s.ended == [.init(title: "load", from: t0, to: t0 + 60, times: 1)])
        #expect(s.began.count == 1 && s.issues[0].since == t0 + 8 * 3600)
    }
    @Test func durations() {
        #expect(EpisodeTracker.words(20) == "under a minute")
        #expect(EpisodeTracker.words(115 * 60) == "about 1 h 55 min")
        #expect(EpisodeTracker.words(7200) == "about 2 h")
    }
    @Test func timeNotWatched() {
        let boot = t0 + 3600
        #expect(Watch.gap(last: nil, booted: boot, now: t0) == nil)
        #expect(Watch.gap(last: t0, booted: boot, now: boot + 120) == nil)           // opened at login
        #expect(Watch.gap(last: t0, booted: boot, now: boot + 7200)?.from == boot)    // the Mac was off before that
        #expect(Watch.gap(last: boot + 60, booted: boot, now: boot + 7200)?.from == boot + 60)
        #expect(Watch.gap(last: boot, booted: t0, now: boot + 30) == nil)             // an update
    }
}

@Suite struct EffectTests {
    @Test func verdicts() {
        #expect(Effect(.load, before: 42, after: 11).verdict == .better)
        #expect(Effect(.load, before: 42, after: 38).verdict == .same)
        #expect(Effect(.load, before: 4, after: 2).verdict == .same)      // halved, but it was never high
        #expect(Effect(.coreaudiod, before: 20, after: 90).verdict == .worse)
        #expect(Effect.verdict([Effect(.load, before: 5, after: 5), Effect(.helper, before: 80, after: 4)]) == .better)
    }
    @Test func words() {
        #expect(Effect(.load, before: 42, after: 11).text == "Load went from 42 to 11.")
        #expect(Effect(.stageSwitch, before: 700, after: 700.2).text == "Typical Stage Manager switch stayed at 700 ms.")
        #expect(Effect(.appMemory("Slack"), before: 4096, after: 512).text == "Slack's memory went from 4.0 GB to 0.5 GB.")
    }
}
