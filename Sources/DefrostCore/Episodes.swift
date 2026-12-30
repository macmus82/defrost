import Foundation

/// Turns the raw list of problems, which can come and go every minute, into episodes. A problem that returns within ten
/// minutes is still the same one: it's written down once, keeps its real start, and only interrupts you when it lasts.
public struct EpisodeTracker: Sendable {
    public struct Ended: Sendable, Equatable {
        public var title: String
        public var from: Date, to: Date
        /// How many separate times it showed up.
        public var times: Int
        public var text: String {
            let d = EpisodeTracker.words(to.timeIntervalSince(from))
            return times > 1 ? "Came and went \(times) times over \(d)." : "Lasted \(d)."
        }
    }
    public struct Step: Sendable {
        /// The current problems, each with the time it really began.
        public var issues: [Issue] = []
        public var began: [Issue] = []
        public var ended: [Ended] = []
        /// Worth interrupting someone for.
        public var announce: [Issue] = []
    }

    private struct Episode: Sendable {
        var title: String
        var start: Date, runStart: Date, last: Date
        var times = 1
        var showing = true
    }

    /// Away for this long, and the problem is over.
    public static let quiet = 600.0
    /// A warning about the same thing interrupts you at most this often. Something critical may do so sooner.
    public static let repeatWarning = 4 * 3600.0, repeatCritical = 1800.0

    private var episodes: [String: Episode] = [:]
    private var announced: [String: (at: Date, severity: Severity)] = [:]
    private var lastLook: Date?
    private var floor = Date.distantPast

    public init() {}

    /// How long a warning has to go on before it interrupts you. The others have already lasted a while when they're reported.
    static func patience(_ id: String) -> Double {
        switch id {
        case "stall", "webgpu", "overload", "stage", "load", "ws": 300
        case "coreaudiod": 120
        default: 0
        }
    }

    public mutating func take(_ now: [Issue], at date: Date) -> Step {
        var step = Step()
        // The Mac slept, so whatever was going on ended when it was last seen.
        if let l = lastLook, date.timeIntervalSince(l) > 120 { step.ended = closeAll(); floor = date }
        lastLook = date
        for i in now {
            if var e = episodes[i.id] {
                if !e.showing { e.times += 1; e.runStart = date }
                e.showing = true; e.last = date; e.title = i.title
                episodes[i.id] = e
            } else {
                let start = max(floor, min(i.since, date))
                episodes[i.id] = Episode(title: i.title, start: start, runStart: start, last: date)
                step.began.append(i)
            }
            var shown = i; shown.since = episodes[i.id]!.start
            step.issues.append(shown)
            if shouldAnnounce(i, episodes[i.id]!, date) { announced[i.id] = (date, i.severity); step.announce.append(shown) }
        }
        let ids = Set(now.map(\.id))
        for (id, var e) in episodes where !ids.contains(id) {
            if date.timeIntervalSince(e.last) >= Self.quiet { step.ended.append(Self.end(e)); episodes[id] = nil }
            else if e.showing { e.showing = false; episodes[id] = e }
        }
        step.ended.sort { ($0.to, $0.title) < ($1.to, $1.title) }
        return step
    }

    /// Ends everything, for when nobody will be watching.
    public mutating func closeAll() -> [Ended] {
        defer { episodes = [:] }
        return episodes.values.map(Self.end).sorted { ($0.to, $0.title) < ($1.to, $1.title) }
    }

    private static func end(_ e: Episode) -> Ended { Ended(title: e.title, from: e.start, to: e.last, times: e.times) }

    private func shouldAnnounce(_ i: Issue, _ e: Episode, _ now: Date) -> Bool {
        guard i.severity >= .warning else { return false }
        if i.severity < .critical, now.timeIntervalSince(e.runStart) < Self.patience(i.id),
           // A stalled screen lasts seconds, not minutes. What makes it a problem is that it keeps happening.
           i.id != "stall" || e.times < 3 { return false }
        guard let a = announced[i.id] else { return true }
        if i.severity > a.severity { return true }
        return now.timeIntervalSince(a.at) >= (i.severity == .critical ? Self.repeatCritical : Self.repeatWarning)
    }

    public static func words(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 1 { return "under a minute" }
        if m < 60 { return "about \(m) min" }
        return m % 60 == 0 ? "about \(m / 60) h" : "about \(m / 60) h \(m % 60) min"
    }
}

/// A stretch in which Defrost wasn't running although the Mac was on.
public enum Watch {
    /// `last` is the last minute on record. Time before the Mac started doesn't count, and neither does a short pause such as an update.
    public static func gap(last: Date?, booted: Date, now: Date) -> (from: Date, to: Date)? {
        guard let last, last < now else { return nil }
        let from = max(last, booted)
        return now.timeIntervalSince(from) >= 900 ? (from, now) : nil
    }
}
