import Foundation

/// macOS files a report when a program crashes, hangs, or breaks its limits for CPU, disk writes or wake-ups.
/// The file names alone say who and when.
public struct SystemReport: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case crash, hang, cpu, disk, wakeups, memory
        public var words: String {
            switch self {
            case .crash: "crashed"; case .hang: "hung"; case .cpu: "used too much CPU"; case .disk: "wrote too much to disk"
            case .wakeups: "woke the processor too often"; case .memory: "ran the Mac out of memory"
            }
        }
    }
    public var name: String
    public var date: Date
    public var kind: Kind

    public static func parse(_ file: String) -> SystemReport? {
        guard let m = file.firstMatch(of: #/^(.+?)[_-](\d{4}-\d{2}-\d{2}-\d{6})(.*)$/#), let d = stamp.date(from: String(m.2)) else { return nil }
        let name = String(m.1), rest = m.3
        let kind: Kind
        if rest.contains("cpu_resource") { kind = .cpu } else if rest.contains("diskwrites_resource") { kind = .disk } else if rest.contains("wakeups_resource") { kind = .wakeups }
        else if rest.hasSuffix(".hang") || rest.hasSuffix(".spin") { kind = .hang }
        else if rest.hasSuffix(".ips") {
            if name == "JetsamEvent" { return SystemReport(name: "macOS", date: d, kind: .memory) }
            // "ExcUserFault" files are notes for developers, not crashes.
            guard !name.hasPrefix("ExcUserFault"), !name.hasPrefix("proactive_event"), !name.hasPrefix("SFA-") else { return nil }
            kind = .crash
        } else { return nil }
        return SystemReport(name: name, date: d, kind: kind)
    }

    public struct Offender: Identifiable, Hashable, Sendable {
        public var name: String
        public var counts: [Kind: Int]
        public var last: Date
        public var id: String { name }
        public var total: Int { counts.values.reduce(0, +) }
        public var words: String { Kind.allCases.compactMap { k in counts[k].map { "\(k.words) \($0 == 1 ? "once" : "\($0) times")" } }.joined(separator: ", ") }
    }

    public static func offenders(_ all: [SystemReport], since: Date) -> [Offender] {
        Dictionary(grouping: all.filter { $0.date >= since }, by: \.name).map { n, r in
            Offender(name: n, counts: Dictionary(r.map { ($0.kind, 1) }, uniquingKeysWith: +), last: r.map(\.date).max()!)
        }.sorted { ($0.total, $1.name) > ($1.total, $0.name) }
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f
    }()
}

/// What the parts of macOS that turn up in a busy list are for, and what you can do about them.
public enum Explain {
    public static func text(_ name: String) -> String? {
        if let t = exact[name] { return t }
        for (prefix, t) in prefixes where name.hasPrefix(prefix) { return t }
        return nil
    }
    private static let spotlight = "Part of Spotlight search. It's busy after you add or change many files and stops by itself. If it never stops, exclude folders that change all the time (System Settings, Spotlight, Search Privacy)."
    private static let photos = "Recognizes people and things in your photos and videos. It works when the Mac isn't busy and stops once it has gone through them."
    private static let siri = "Learns from what you do for Siri and search suggestions. You can switch parts of it off in System Settings under Siri."
    private static let icloud = "Syncs iCloud. Busy while many files are changing or a big upload is running."
    private static let security = "Checks programs for malware the first time they run, or when they change. Starting many new programs in a short time, as builds do, keeps it busy."
    private static let exact: [String: String] = [
        "kernel_task": "The core of macOS. When the Mac gets hot, it takes up CPU time on purpose so that nothing else can heat it further. Check for blocked vents and a hot room.",
        "WindowServer": "Draws everything on your screens. It works harder with more windows, more and sharper displays, and transparency.",
        "coreaudiod": "Plays and mixes all sound. Every program that opens audio has to be connected to every audio device, so virtual audio devices add work.",
        "audioanalyticsd": "Collects statistics about sound for Apple. It should be quiet most of the time.",
        "logd": "Writes the system log. If it's busy, some program is logging far too much.",
        "mds": spotlight, "mds_stores": spotlight, "mdworker": spotlight, "mdworker_shared": spotlight, "corespotlightd": spotlight, "mdbulkimport": spotlight,
        "photoanalysisd": photos, "mediaanalysisd": photos, "photolibraryd": photos,
        "suggestd": siri, "siriactionsd": siri, "duetexpertd": siri, "knowledge-agent": siri, "biomesyncd": siri, "intelligencecontextd": siri, "assistantd": siri,
        "cloudd": icloud, "bird": icloud, "fileproviderd": icloud, "nsurlsessiond": "Downloads and uploads in the background for other apps.",
        "XprotectService": security, "syspolicyd": security, "XProtect": security, "XProtectPluginService": security, "trustd": "Checks certificates for secure connections and signed programs.",
        "backupd": "Time Machine is making a backup. It slows down by itself when you need the Mac.",
        "softwareupdated": "Looks for and prepares macOS updates.", "installd": "Installs software.",
        "ANECompilerService": "Prepares machine learning models for the Neural Engine, usually after an app or macOS was updated.",
        "SetStoreUpdateService": "Keeps the lists behind Spotlight and suggestions up to date.",
        "MTLCompilerService": "Prepares graphics code for an app. Busy when a game or 3D app starts.",
        "WallpaperAerialsExtension": "Plays the moving desktop pictures. Choose a still picture in System Settings, Wallpaper to stop it.",
        "ReportCrash": "Writes a report because a program crashed.", "spindump": "Writes a report because a program hung.",
        "launchd": "Starts and watches every other program.", "sysmond": "Collects numbers for tools like Activity Monitor.",
        "Dock": "The Dock, Mission Control and desktop pictures.", "WindowManager": "Stage Manager and window tiling.",
        "SystemUIServer": "Listens for the screenshot shortcuts and shows some menu bar items.", "screencaptureui": "Shows the screenshot tools and the preview in the corner. It closes by itself after a screenshot.",
        "tccd": "Checks which apps may use your camera, files and so on.", "sharingd": "AirDrop, Handoff and other sharing.", "bluetoothd": "Bluetooth.", "powerd": "Power and sleep.",
    ]
    private static let prefixes: [(String, String)] = [("spotlightknowledged", spotlight), ("com.apple.WebKit", "Runs web pages for Safari and other apps that show them."), ("XProtect", security), ("mdworker", spotlight), ("com.apple.CoreSimulator", "The iPhone and iPad simulator.")]
}
