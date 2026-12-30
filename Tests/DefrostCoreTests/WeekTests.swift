import Foundation
import Testing
@testable import DefrostCore

private let end = Date(timeIntervalSince1970: 1_800_000_000)
/// `daysAgo` counts back from the end; one record a minute from there.
private func minutes(_ n: Int, daysAgo: Double, _ make: (Int) -> (load: Double, fences: Double) = { _ in (5, 0) }) -> [Vitals] {
    (0..<n).map { let v = make($0); return Vitals(date: end.addingTimeInterval(-daysAgo * 86400 + Double($0) * 60 + 1), load1: v.load, fences: v.fences) }
}
private func summary(_ v: [Vitals], _ s: [StageSwitch] = []) -> WeekSummary { WeekSummary(v, switches: s, cores: 16, at: end) }

@Suite struct WeekTests {
    @Test func comparesPerHourNotInTotal() {
        // Twice the stalls in twice the time is the same week.
        let w = summary(minutes(1200, daysAgo: 13) { (5, $0 % 100 == 0 ? 9 : 0) } + minutes(2400, daysAgo: 6) { (5, $0 % 100 == 0 ? 9 : 0) })
        #expect(w.before.stalls == 12 && w.now.stalls == 24 && w.stalls == .same)
        #expect(w.headline == "About the same as the week before")
    }
    @Test func seesABetterAndAMixedWeek() {
        let fewer = summary(minutes(1200, daysAgo: 13) { (5, $0 % 50 == 0 ? 9 : 0) } + minutes(1200, daysAgo: 6) { (5, $0 % 400 == 0 ? 9 : 0) })
        #expect(fewer.stalls == .better && fewer.headline == "Better than the week before")
        let mixed = summary(minutes(1200, daysAgo: 13) { (5, $0 % 50 == 0 ? 9 : 0) } + minutes(1200, daysAgo: 6) { ($0 < 200 ? 90 : 5, 0) })
        #expect(mixed.overload == .worse && mixed.now.overloaded == 200 && mixed.headline == "Some things better, some worse")
    }
    @Test func halfTheTroubleIsBetterButAFewMinutesAreNot() {
        func w(_ a: Int, _ b: Int) -> WeekSummary { summary(minutes(6000, daysAgo: 13) { ($0 < a ? 90 : 5, 0) } + minutes(6000, daysAgo: 6) { ($0 < b ? 90 : 5, 0) }) }
        #expect(w(39, 21).overload == .better && w(21, 39).overload == .worse && w(9, 3).overload == .same && w(300, 280).overload == .same)
    }
    @Test func stallsInARowAreOne() { #expect(summary(minutes(700, daysAgo: 6) { (5, (10..<15).contains($0) ? 50 : 0) }).now.stalls == 1) }
    @Test func aShortWeekIsNotCompared() {
        let w = summary(minutes(300, daysAgo: 13) { _ in (90, 0) } + minutes(1200, daysAgo: 6))
        #expect(w.overload == .unknown && w.headline == "Your first week on record" && !w.line.contains("before"))
        #expect(summary([]).headline == "Not enough recorded yet")
    }
    @Test func stageSwitchesNeedAFewToSayAnything() {
        func s(_ n: Int, _ d: Double, _ ms: Int) -> [StageSwitch] { (0..<n).map { StageSwitch(date: end.addingTimeInterval(-d * 86400 + Double($0)), ms: ms) } }
        #expect(summary([], s(30, 10, 900) + s(30, 3, 650)).stage == .better)
        #expect(summary([], s(5, 10, 900) + s(30, 3, 650)).stage == .unknown)
    }
    @Test func shownOnceAWeek() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!; cal.firstWeekday = 2
        func at(_ s: String) -> Date { LogParser.date(s + ":00.000000+0000")! }
        #expect(!WeekSummary.due(last: nil, now: end, calendar: cal))
        #expect(!WeekSummary.due(last: at("2026-12-30 10:00"), now: at("2027-01-03 20:00"), calendar: cal))   // Sunday
        #expect(!WeekSummary.due(last: at("2026-12-30 10:00"), now: at("2027-01-04 08:00"), calendar: cal))   // Monday, too early
        #expect(WeekSummary.due(last: at("2026-12-30 10:00"), now: at("2027-01-04 09:01"), calendar: cal))
        #expect(WeekSummary.due(last: at("2026-12-30 10:00"), now: at("2027-01-06 15:00"), calendar: cal))    // the Mac was off on Monday
        #expect(!WeekSummary.due(last: at("2027-01-04 09:01"), now: at("2027-01-06 15:00"), calendar: cal))
    }
}

@Suite struct OwnHistoryTests {
    @Test func otherLogsOnlyFillGaps() {
        let own = minutes(10, daysAgo: 1) { _ in (1, 0) }, other = minutes(30, daysAgo: 1) { _ in (2, 0) }
        let m = History.merge(own: own, other: other)
        #expect(m.usedOther && m.all.filter { $0.load1 == 1 }.count == 10 && m.all.filter { $0.load1 == 2 }.count == 18)
        #expect(!History.merge(own: own, other: []).usedOther && !History.merge(own: own, other: own).usedOther)
    }
    @Test func searchTakesWordsInAnyOrder() {
        #expect(History.matches("The screen stalled. Busiest: Café 90%", "cafe SCREEN"))
        #expect(!History.matches("The screen stalled", "screen audio"))
        #expect(History.matches("anything", "  "))
    }
}
