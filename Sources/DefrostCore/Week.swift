import Foundation

/// The last seven days next to the seven before.
public struct WeekSummary: Sendable, Equatable {
    public enum Change: Sendable { case better, same, worse, unknown }

    public struct Side: Sendable, Equatable {
        /// Minutes on record. The Mac may have been off, or asleep, for the rest.
        public var minutes = 0
        public var stalls = 0
        public var overloaded = 0, audio = 0
        public var typicalSwitch: Int?
        public var hours: Double { Double(minutes) / 60 }
        /// Weeks differ in how long the Mac was on, so they're compared per ten hours.
        public var stallsPer10h: Double { minutes > 0 ? Double(stalls) / hours * 10 : 0 }
        public func share(_ n: Int) -> Double { minutes > 0 ? Double(n) / Double(minutes) * 100 : 0 }
    }

    public var now = Side(), before = Side()
    /// With less than this on record, a week says too little to be compared.
    public static let enough = 600

    public init(_ all: [Vitals], switches: [StageSwitch], cores: Int, at end: Date, limits: Limits = Limits()) {
        let middle = end.addingTimeInterval(-7 * 86400), start = end.addingTimeInterval(-14 * 86400)
        func side(_ from: Date, _ to: Date) -> Side {
            var s = Side(), last = Date.distantPast
            for v in all where v.date > from && v.date <= to {
                s.minutes += 1
                if v.load1 / Double(max(cores, 1)) >= limits.loadPerCoreWarning { s.overloaded += 1 }
                if v.coreaudiod >= limits.coreaudiodCPU { s.audio += 1 }
                // Stalls right after each other are one.
                if v.fences >= limits.fencesPerMinute { if v.date.timeIntervalSince(last) >= 180 { s.stalls += 1 }; last = v.date }
            }
            let ms = switches.filter { $0.date > from && $0.date <= to }.map(\.ms).sorted()
            if ms.count >= 20 { s.typicalSwitch = ms[ms.count / 2] }
            return s
        }
        now = side(middle, end); before = side(start, middle)
    }

    /// In percent of the time on record: 12 minutes in 100 hours.
    static let minuteNoise = 0.2

    public var comparable: Bool { now.minutes >= Self.enough && before.minutes >= Self.enough }

    /// A fifth more or less, and more than `noise`. Lower is better for all of them.
    static func change(_ a: Double, _ b: Double, noise: Double) -> Change {
        let d = b - a
        guard abs(d) >= noise, abs(d) >= a * 0.2 else { return .same }
        return d < 0 ? .better : .worse
    }
    public var stalls: Change { comparable ? Self.change(before.stallsPer10h, now.stallsPer10h, noise: 0.5) : .unknown }
    public var overload: Change { comparable ? Self.change(before.share(before.overloaded), now.share(now.overloaded), noise: Self.minuteNoise) : .unknown }
    public var audio: Change { comparable ? Self.change(before.share(before.audio), now.share(now.audio), noise: Self.minuteNoise) : .unknown }
    public var stage: Change {
        guard let a = before.typicalSwitch, let b = now.typicalSwitch else { return .unknown }
        return Self.change(Double(a), Double(b), noise: 80)
    }

    public var headline: String {
        guard now.minutes >= 60 else { return "Not enough recorded yet" }
        guard comparable else { return "Your first week on record" }
        let all = [stalls, overload, audio, stage], up = all.contains(.better), down = all.contains(.worse)
        return up && down ? "Some things better, some worse" : up ? "Better than the week before" : down ? "Worse than the week before" : "About the same as the week before"
    }

    /// The week in one line.
    public var line: String {
        let n = "\(now.stalls) screen stall\(now.stalls == 1 ? "" : "s"), overloaded for \(Self.words(minutes: now.overloaded)) of \(Self.words(minutes: now.minutes))."
        return comparable ? n + " The week before: \(before.stalls) in \(Self.words(minutes: before.minutes))." : n
    }

    public static func words(minutes: Int) -> String {
        minutes < 1 ? "none" : minutes < 60 ? "\(minutes) min" : minutes < 600 ? "\(minutes / 60) h \(minutes % 60) min" : "\(Int((Double(minutes) / 60).rounded())) h"
    }

    /// True once per calendar week, on its first day from 9:00, or later when the Mac was off then.
    public static func due(last: Date?, now: Date, calendar: Calendar = .current) -> Bool {
        guard let last, let week = calendar.dateInterval(of: .weekOfYear, for: now)?.start else { return false }
        return last < week && now >= week.addingTimeInterval(9 * 3600)
    }
}

public enum History {
    /// Defrost's own minutes, with another source only where Defrost has nothing for the two minutes around.
    public static func merge(own: [Vitals], other: [Vitals]) -> (all: [Vitals], usedOther: Bool) {
        let have = Set(own.map { Int(($0.date.timeIntervalSince1970 / 60).rounded(.down)) })
        let fill = other.filter { v in let m = Int((v.date.timeIntervalSince1970 / 60).rounded(.down)); return !(m - 2...m + 2).contains(where: have.contains) }
        return ((own + fill).sorted { $0.date < $1.date }, !fill.isEmpty)
    }
    /// Every word has to be in there somewhere, in any order, whatever the case or accents.
    public static func matches(_ text: String, _ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }
}
