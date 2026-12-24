import Foundation

/// What Defrost may touch, and when. Every batch or automatic action goes through here.
public enum Policy {
    /// Never slowed, paused or quit by Defrost, not even by hand: doing so would take down the session or the sound.
    public static let untouchable: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "Dock", "WindowManager", "Finder", "SystemUIServer",
        "ControlCenter", "NotificationCenter", "coreaudiod", "arkaudiod", "SoundSource", "loopbackd", "UniversalControl",
        "logd", "launchservicesd", "tccd", "cfprefsd", "distnoted", "Defrost",
    ]

    public static func canTouch(_ p: ProcInfo, myUID: UInt32, myPID: Int32) -> Bool {
        p.uid == myUID && p.pid > 1 && p.pid != myPID && !untouchable.contains(p.name) && !untouchable.contains(p.realName)
    }

    /// Heavy jobs that are safe to slow down together: this user's own processes that aren't windows you're
    /// using. `appBundles` are the bundle paths of the ordinary apps that are open; their helpers are skipped too.
    public static func calmCandidates(_ procs: [ProcInfo], appBundles: [String], appPIDs: Set<Int32>,
                                      myUID: UInt32, myPID: Int32, protected: Set<String>, minimumCPU: Double = 50) -> [ProcInfo] {
        procs.filter { p in
            guard p.cpu >= minimumCPU, canTouch(p, myUID: myUID, myPID: myPID), !appPIDs.contains(p.pid) else { return false }
            if let app = p.appName, protected.contains(app) { return false }
            if protected.contains(p.name) || protected.contains(p.realName) { return false }
            // System services are the guard script's job, and slowing the wrong one can hang an app that waits for it.
            if p.realPath.hasPrefix("/System/") || p.realPath.hasPrefix("/usr/libexec/") { return false }
            return !appBundles.contains { p.realPath.hasPrefix($0 + "/") }
        }.sorted { $0.cpu > $1.cpu }
    }
}

/// Hours in which Defrost does nothing by itself, and says so before you touch a protected app.
public struct QuietHours: Codable, Equatable, Sendable {
    public var on: Bool
    /// Minutes after midnight. When `to` isn't later than `from`, the hours run past midnight.
    public var from: Int, to: Int
    /// Hours that run past midnight belong to the day they start on.
    public var weekdaysOnly: Bool
    /// A time zone such as "Europe/Paris". Without one, the Mac's own clock counts.
    public var zone: String?

    public init(on: Bool = false, from: Int = 9 * 60, to: Int = 17 * 60, weekdaysOnly: Bool = true, zone: String? = nil) {
        self.on = on; self.from = from; self.to = to; self.weekdaysOnly = weekdaysOnly; self.zone = zone
    }

    public func contains(_ date: Date) -> Bool {
        guard on else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone.flatMap(TimeZone.init(identifier:)) ?? .current
        let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
        guard var day = c.weekday, let h = c.hour, let m = c.minute else { return false }
        let now = h * 60 + m
        if from < to { guard (from..<to).contains(now) else { return false } }
        else if now < to { day = day == 1 ? 7 : day - 1 }
        else if now < from { return false }
        return !weekdaysOnly || (2...6).contains(day)
    }
}
