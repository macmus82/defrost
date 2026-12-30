import Foundation

/// The app a stall most likely comes from, and what that is based on.
public struct StallCause: Sendable, Equatable {
    public enum Basis: Sendable { case notAnswering, crowding, pattern }
    public var app: String, name: String
    public var basis: Basis
    public var text: String

    /// The strongest evidence wins. Without any there is no answer, because naming the busiest app would often blame the wrong one.
    public static func find(stuck: [String: Int], apps: [AppUsage], loadPerCore: Double, cores: Int, pattern: FreezeHistory.Suspect?) -> StallCause? {
        let byID = Dictionary(apps.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if let s = stuck.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), let a = byID[s.key] {
            return StallCause(app: a.id, name: a.name, basis: .notAnswering, text: "\(a.name) stopped answering macOS.")
        }
        if loadPerCore >= 1.5, let a = apps.filter({ $0.kind != .macOS && $0.allCPU >= Double(cores) * 25 }).max(by: { $0.allCPU < $1.allCPU }) {
            return StallCause(app: a.id, name: a.name, basis: .crowding, text: "Most likely \(a.name): it's using \(CulpritEngine.cores(a.allCPU)) of \(cores) cores, and more is waiting than the Mac can do.")
        }
        if let p = pattern {
            let otherwise = p.usual < 0.01 ? "under 1%" : "\(Int((p.usual * 100).rounded()))%"
            return StallCause(app: p.app, name: p.name, basis: .pattern, text: "Most likely \(p.name): it was busy in \(p.hits) of the last \(p.of) stalls, but only \(otherwise) of the time otherwise. That's a strong hint, not proof.")
        }
        return nil
    }
}

/// Remembers which apps were busy when the screen stalled, and how often they are busy when it doesn't.
public struct FreezeHistory: Sendable {
    public struct Suspect: Sendable, Equatable {
        public var app: String, name: String
        public var hits: Int, of: Int
        /// The share of stall-free minutes in which it was busy too.
        public var usual: Double
        public init(app: String, name: String, hits: Int, of: Int, usual: Double) { self.app = app; self.name = name; self.hits = hits; self.of = of; self.usual = usual }
    }
    /// Percent of one core at which an app counts as busy.
    public static let busy = 25.0

    private var recent: [(at: Date, busy: Set<String>)] = []
    private var stalls: [(at: Date, last: Date, busy: Set<String>)] = []
    private var calm = 0
    private var calmBusy: [String: Int] = [:]
    private var names: [String: String] = [:]
    public init() {}
    public var count: Int { stalls.count }

    /// One recorded minute. The log is read a little later than it's written, so the two minutes before count as well.
    public mutating func add(at: Date, stalled: Bool, rows: [AppMinute.Row]) {
        let mine = rows.filter { $0.cpu >= Self.busy }
        for r in mine { names[r.key] = r.name }
        recent.removeAll { at.timeIntervalSince($0.at) >= 200 }
        recent.append((at, Set(mine.map(\.key))))
        let who = busyLately
        if stalled {
            // Stalls right after each other are one.
            if let l = stalls.last, at.timeIntervalSince(l.last) < 180 { stalls[stalls.count - 1].busy.formUnion(who); stalls[stalls.count - 1].last = at }
            else { stalls.append((at, at, who)) }
            stalls.removeAll { at.timeIntervalSince($0.at) > 7 * 86400 }
        } else {
            calm += 1
            for k in who { calmBusy[k, default: 0] += 1 }
        }
    }
    private var busyLately: Set<String> { recent.reduce(into: []) { $0.formUnion($1.busy) } }

    /// An app that is busy now, was busy in most of the last eight stalls, and rarely is otherwise.
    public func suspect(busyNow: Set<String>, except: (String) -> Bool = { _ in false }) -> Suspect? {
        let last = stalls.suffix(8), now = busyNow.union(busyLately)
        guard last.count >= 4, calm >= 100 else { return nil }
        return now.filter { !except($0) }.compactMap { k -> Suspect? in
            let hits = last.filter { $0.busy.contains(k) }.count, share = Double(hits) / Double(last.count), usual = Double(calmBusy[k] ?? 0) / Double(calm)
            guard share >= 0.6, usual <= share / 5 else { return nil }
            return Suspect(app: k, name: names[k] ?? k, hits: hits, of: last.count, usual: usual)
        }.max { (Double($0.hits) - $0.usual, $1.app) < (Double($1.hits) - $1.usual, $0.app) }
    }
}

/// One time an app was the problem.
public struct Offense: Sendable, Equatable {
    public enum Kind: String, Sendable { case background, hung, stall }
    public var date: Date, app: String, name: String, kind: Kind
    public init(date: Date, app: String, name: String, kind: Kind) { self.date = date; self.app = app; self.name = name; self.kind = kind }

    /// Before 2.5 the timeline didn't note which app an entry was about, but its title says so.
    public static func read(title: String) -> (name: String, kind: Kind)? {
        for (end, kind) in [(" keeps working in the background", Kind.background), (" isn't responding", .hung)] where title.hasSuffix(end) && !title.hasPrefix("Over: ") {
            return (String(title.dropLast(end.count)), kind)
        }
        return nil
    }
}

/// An app that keeps coming back as a problem, so that fixing it once more doesn't help much.
public struct RepeatOffender: Identifiable, Sendable, Equatable {
    public var app: String, name: String
    public var times: Int, days: Int
    public var kinds: Set<Offense.Kind>
    public var id: String { app }
    public init(app: String, name: String, times: Int, days: Int, kinds: Set<Offense.Kind>) { self.app = app; self.name = name; self.times = times; self.days = days; self.kinds = kinds }
    public var text: String {
        let what = [(Offense.Kind.background, "kept working in the background"), (.hung, "stopped responding"), (.stall, "was the likely cause of screen stalls")].filter { kinds.contains($0.0) }.map(\.1)
        return "It \(what.joined(separator: " or ")), \(times) times on \(days) days this week."
    }

    /// `settled` holds when you last decided about an app. Only what happened after that counts.
    public static func find(_ all: [Offense], now: Date, settled: [String: Date] = [:]) -> [RepeatOffender] {
        let fresh = all.filter { now.timeIntervalSince($0.date) < 7 * 86400 && $0.date > settled[$0.app] ?? .distantPast }.sorted { $0.date < $1.date }
        return Dictionary(grouping: fresh, by: \.app).compactMap { key, list -> RepeatOffender? in
            // Within an hour it's the same time, however often it went up and down.
            var times = 0, last = Date.distantPast
            for o in list { if o.date.timeIntervalSince(last) >= 3600 { times += 1 }; last = o.date }
            let days = Set(list.map { Calendar.current.startOfDay(for: $0.date) }).count
            guard times >= 3, days >= 2 else { return nil }
            return RepeatOffender(app: key, name: list.last!.name, times: times, days: days, kinds: Set(list.map(\.kind)))
        }.sorted { ($0.times, $1.name) > ($1.times, $0.name) }
    }
}
