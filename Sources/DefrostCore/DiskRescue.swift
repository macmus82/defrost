import Foundation

public enum DiskKind: String, Sendable, CaseIterable { case installer, big, recent, app }

/// Something that could go to the Trash.
public struct DiskFind: Identifiable, Hashable, Sendable {
    public var path: String, kind: DiskKind, mb: Double
    /// Last opened, changed or added, whichever is latest.
    public var used: Date
    public var note: String?
    /// To see right before whether it's still the same file.
    public var changed: Date
    public var id: String { path }
    public var name: String { let n = (path as NSString).lastPathComponent; return kind == .app ? String(n.dropLast(4)) : n }
    public init(path: String, kind: DiskKind, mb: Double, used: Date, note: String? = nil, changed: Date) { self.path = path; self.kind = kind; self.mb = mb; self.used = used; self.note = note; self.changed = changed }
}

public enum DiskRescue {
    public static let bigMB = 500.0, installerDays = 14.0, bigDays = 90.0, appDays = 180.0
    /// Files that only serve to install something, and can be downloaded again.
    static let installers: Set<String> = ["dmg", "pkg", "mpkg", "xip", "ipsw"]

    /// Whether a file is worth a closer look. Cheap, because it runs for every file.
    public static func candidate(_ path: String, mb: Double) -> Bool { mb >= bigMB || mb >= 5 && isInstaller(path) }
    static func isInstaller(_ path: String) -> Bool { installers.contains((path as NSString).pathExtension.lowercased()) }

    /// Installers only count in the places downloads end up. Elsewhere someone may have put them on purpose.
    public static func kind(_ path: String, mb: Double, used: Date, home: String, now: Date) -> DiskKind? {
        let days = now.timeIntervalSince(used) / 86400
        if isInstaller(path), days >= installerDays, ["/Downloads/", "/Desktop/"].contains(where: { path.hasPrefix(home + $0) }) { return .installer }
        return mb < bigMB ? nil : days >= bigDays ? .big : .recent
    }

    /// Only installers start ticked. Whether a big file or an app can go is for you to say.
    public static func startsTicked(_ f: DiskFind) -> Bool { f.kind == .installer }

    /// Folders that aren't looked into: hidden ones, the Library, what a package manager put there, and the media of the Music
    /// and TV apps, which would miss a file that's gone.
    public static func skips(folder name: String, depth: Int) -> Bool { name.hasPrefix(".") || name == "node_modules" || name == "Media.localized" || name == "iTunes Media" || depth == 1 && (name == "Library" || name == "Applications") }

    /// Folders another service keeps the same on all your devices.
    public static func syncs(_ path: String, home: String) -> String? {
        let top = path.dropFirst(home.count + 1).split(separator: "/").first.map { $0.lowercased() } ?? ""
        return [("dropbox", "Dropbox"), ("onedrive", "OneDrive"), ("google drive", "Google Drive"), ("googledrive", "Google Drive")].first { top.hasPrefix($0.0) }?.1
    }
}

extension Policy {
    /// The last check before something goes to the Trash: a visible file of yours outside the Library, or an app.
    public static func canTrash(_ path: String, kind: DiskKind, home: String, appFolders: [String]) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard path.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") }) else { return false }
        if kind == .app { return path.hasSuffix(".app") && appFolders.contains((path as NSString).deletingLastPathComponent) && (path as NSString).lastPathComponent != "Defrost.app" }
        guard path.hasPrefix(home + "/") else { return false }
        let rest = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        return rest[0] != "Library" && rest[0] != "Applications"
    }
}

public enum DiskForecast {
    /// Days until only `floor` GB is left if things go on like in the last two weeks. Needs three days of numbers, and both
    /// halves have to point down, so one big download isn't taken for a trend.
    public static func daysLeft(_ samples: [CacheSample], now: Date, floor: Double = 15) -> Double? {
        let s = samples.filter { now.timeIntervalSince($0.date) <= 14 * 86400 && $0.date <= now }.compactMap { x in x.freeGB.map { (d: x.date.timeIntervalSince(now) / 86400, gb: $0) } }.sorted { $0.d < $1.d }
        guard s.count >= 8, let a = s.first, let z = s.last, z.d - a.d >= 3 else { return nil }
        func slope(_ p: ArraySlice<(d: Double, gb: Double)>) -> Double {
            let n = Double(p.count), mx = p.map(\.d).reduce(0, +) / n, my = p.map(\.gb).reduce(0, +) / n
            let v = p.map { ($0.d - mx) * ($0.d - mx) }.reduce(0, +)
            return v == 0 ? 0 : p.map { ($0.d - mx) * ($0.gb - my) }.reduce(0, +) / v
        }
        let all = slope(s[...]), h = s.count / 2, one = slope(s[..<h]), two = slope(s[h...])
        guard all < -0.1, one < all / 4, two < all / 4 else { return nil }
        return max(0, (z.gb - floor) / -all)
    }
}
