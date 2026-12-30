import AppKit
import DefrostCore

struct ActionResult: Sendable {
    var ok: Bool
    var message: String
}

/// How each fix is named and what it costs you. `warning` is shown before the fix runs; nil means it just runs.
struct FixInfo {
    var title: String
    var symbol: String
    var warning: String?
    var needsPassword = false
    var opensPage = false
}

extension Fix {
    var info: FixInfo {
        switch self {
        case .restartArk: FixInfo(title: "Restart audio helper", symbol: "waveform", warning: "Restarts arkaudiod, the helper behind SoundSource and Loopback. Sound will probably cut out for a few seconds.")
        case .restartCoreAudio: FixInfo(title: "Restart macOS audio", symbol: "speaker.wave.2", warning: "Restarts coreaudiod. All sound stops for a few seconds, and some apps need a pause and play to come back.", needsPassword: true)
        case .restartAllAudio: FixInfo(title: "Restart all audio", symbol: "speaker.badge.exclamationmark", warning: "Restarts coreaudiod, then arkaudiod. All sound stops for a few seconds, and some apps need a pause and play to come back.", needsPassword: true)
        case .restartSoundSource: FixInfo(title: "Restart SoundSource", symbol: "slider.horizontal.3", warning: "Quits SoundSource and opens it again. Per-app volumes and effects pause until it's back.")
        case .restartWindowManager: FixInfo(title: "Restart Stage Manager", symbol: "squares.leading.rectangle", warning: "Windows stay open, but may be grouped differently. This helps when Stage Manager is stuck; it hasn't made it faster in your logs.")
        case .restartDock: FixInfo(title: "Restart Dock", symbol: "dock.rectangle", warning: "The Dock, Mission Control and desktop pictures disappear for a second or two. Windows stay open.")
        case .restartScreenshots: FixInfo(title: "Restart screenshots", symbol: "camera.viewfinder", warning: "For screenshots that are stuck or don't start. Stops a screen recording under way, and a screenshot still showing in the corner may be lost. Some menu bar icons disappear for a moment.")
        case .openAtLogin: FixInfo(title: "Open at login", symbol: "power")
        case .keepSlow(_, let name): FixInfo(title: "Keep \(name) slow in the background", symbol: "tortoise")
        case .showLoginItems: FixInfo(title: "See login items", symbol: "person.badge.key", opensPage: true)
        case .calmHeavyJobs: FixInfo(title: "Calm heavy jobs", symbol: "tortoise")
        case .turnOffJob(let label, let name): FixInfo(title: "Turn off \(name)", symbol: "stop.circle", warning: "Stops the background job \(label) and keeps it off after a restart. What it does for you stops too. You can turn it back on under Background jobs.")
        case .restartApp(_, let name): FixInfo(title: "Restart \(name)", symbol: "arrow.clockwise", warning: "Quits \(name) and opens it again.")
        case .slowApp(_, let name): FixInfo(title: "Slow down \(name)", symbol: "tortoise")
        case .showApps: FixInfo(title: "See apps", symbol: "square.grid.2x2", opensPage: true)
        case .showWeek: FixInfo(title: "See your week", symbol: "calendar", opensPage: true)
        case .showSpeed: FixInfo(title: "See all", symbol: "hare", opensPage: true)
        case .quitApp(_, let name): FixInfo(title: "Quit \(name)", symbol: "xmark.circle", warning: "")
        case .stopLeftover: FixInfo(title: "Stop it", symbol: "stop.circle", warning: "")
        case .closeWindows: FixInfo(title: "Close them", symbol: "macwindow.badge.minus", warning: "")
        case .showCaches: FixInfo(title: "See caches", symbol: "archivebox", opensPage: true)
        case .showTabs: FixInfo(title: "See tabs", symbol: "rectangle.stack", opensPage: true)
        case .showDisk: FixInfo(title: "Find space", symbol: "internaldrive", opensPage: true)
        case .showStorage: FixInfo(title: "Open Storage settings", symbol: "internaldrive", opensPage: true)
        case .setRate48(_, let name): FixInfo(title: "Set \(name) to 48 kHz", symbol: "waveform.path", warning: "Anything using \(name) may click or pause for a moment.")
        case .showProcesses: FixInfo(title: "See processes", symbol: "list.bullet", opensPage: true)
        case .showAudio: FixInfo(title: "See audio", symbol: "waveform", opensPage: true)
        case .showStage: FixInfo(title: "See windows", symbol: "macwindow.on.rectangle", opensPage: true)
        case .showDisplays: FixInfo(title: "See displays", symbol: "display.2", opensPage: true)
        }
    }
}

enum Actions {
    static let uid = getuid()
    private static var domain: String { "gui/\(uid)" }

    // MARK: Restarts. Each one waits for a new process id, so "Restarted" means it was seen to come back.

    static func pid(of name: String) async -> Int32? {
        let r = await Shell.run("/usr/bin/pgrep", ["-x", name], timeout: 5)
        return r.out.split(separator: "\n").first.flatMap { Int32($0) }
    }

    private static func confirmRestart(_ name: String, was old: Int32?, label: String, within seconds: Double = 12) async -> ActionResult {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(400))
            if let now = await pid(of: name), now != old { return ActionResult(ok: true, message: "\(label) restarted.") }
        }
        return ActionResult(ok: false, message: "\(label) hasn't come back after \(Int(seconds)) seconds.")
    }

    static func restartArk() async -> ActionResult {
        let old = await pid(of: "arkaudiod")
        let r = await Shell.run("/bin/launchctl", ["kickstart", "-k", "\(domain)/com.rogueamoeba.arkaudiod"])
        guard r.ok else { return ActionResult(ok: false, message: "Couldn't restart the audio helper: \(r.err.isEmpty ? "launchctl error \(r.code)" : r.err)") }
        return await confirmRestart("arkaudiod", was: old, label: "Audio helper")
    }

    static func restartCoreAudio() async -> ActionResult {
        let old = await pid(of: "coreaudiod")
        let script = "do shell script \"/usr/bin/killall coreaudiod\" with prompt \"Defrost wants to restart macOS audio.\" with administrator privileges"
        let r = await Shell.run("/usr/bin/osascript", ["-e", script], timeout: 120)
        guard r.ok else {
            if r.err.contains("-128") { return ActionResult(ok: false, message: "Cancelled. Nothing was restarted.") }
            return ActionResult(ok: false, message: r.timedOut ? "No password was entered, so nothing was restarted." : "Couldn't restart macOS audio: \(r.err)")
        }
        return await confirmRestart("coreaudiod", was: old, label: "macOS audio")
    }

    /// Empties the copies of files macOS keeps in memory. Only an administrator may do this, so it's never automatic.
    static func purgeMemory() async -> ActionResult {
        let before = fileCacheMB()
        let script = "do shell script \"/usr/sbin/purge\" with prompt \"Defrost wants to clear file copies from memory.\" with administrator privileges"
        let r = await Shell.run("/usr/bin/osascript", ["-e", script], timeout: 120)
        guard r.ok else {
            if r.err.contains("-128") { return ActionResult(ok: false, message: "Memory wasn't cleared, because you cancelled.") }
            return ActionResult(ok: false, message: r.timedOut ? "Memory wasn't cleared, because no password was entered." : "Couldn't clear memory: \(r.err)")
        }
        return ActionResult(ok: true, message: "Cleared \(CulpritEngine.gb(max(0, before - fileCacheMB()))) of file copies from memory.")
    }

    static func fileCacheMB() -> Double {
        var v = vm_statistics64(), n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &v) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        return ok == KERN_SUCCESS ? Double(v.external_page_count) * Double(getpagesize()) / 1_048_576 : 0
    }

    static func restartAllAudio() async -> ActionResult {
        let first = await restartCoreAudio()
        guard first.ok else { return first }
        // arkaudiod can get stuck when coreaudiod restarts under it, so give it a fresh start too.
        try? await Task.sleep(for: .seconds(2))
        let second = await restartArk()
        return second.ok ? ActionResult(ok: true, message: "macOS audio and the audio helper restarted.") : second
    }

    /// For programs macOS starts again by itself.
    static func bounce(_ name: String, label: String) async -> ActionResult {
        guard let old = await pid(of: name) else { return ActionResult(ok: false, message: "\(label) isn't running.") }
        guard kill(old, SIGTERM) == 0 else { return ActionResult(ok: false, message: "macOS didn't allow restarting \(label).") }
        return await confirmRestart(name, was: old, label: label)
    }

    @MainActor
    static func restartApp(bundleID: String, label: String) async -> ActionResult {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first, let url = app.bundleURL
        else { return ActionResult(ok: false, message: "\(label) isn't running.") }
        app.terminate()
        for _ in 0..<40 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(250)) }
        guard app.isTerminated else { return ActionResult(ok: false, message: "\(label) didn't quit, so it was left running.") }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: c); return ActionResult(ok: true, message: "\(label) restarted.") }
        catch { return ActionResult(ok: false, message: "\(label) quit but didn't open again: \(error.localizedDescription)") }
    }

    /// Quits an app and opens it again. `force` stops one that no longer responds, and loses what it hasn't saved.
    @MainActor
    static func restart(_ a: AppUsage, force: Bool) async -> ActionResult {
        // Some parts of macOS, such as loginwindow, end your whole session when they stop.
        guard a.kind != .macOS else { return ActionResult(ok: false, message: "\(a.name) is part of macOS, so Defrost leaves it running.") }
        let running = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == a.bundlePath && a.bundlePath != nil }
        guard let app = running.first(where: { $0.activationPolicy == .regular }) ?? running.first, let url = app.bundleURL else {
            if let j = a.jobs.first {
                let r = await Shell.run("/bin/launchctl", ["kickstart", "-k", "\(domain)/\(j)"])
                return ActionResult(ok: r.ok, message: r.ok ? "\(a.name) restarted." : "Couldn't restart \(a.name): \(r.err)")
            }
            return ActionResult(ok: false, message: "\(a.name) can't be restarted from here, because it isn't an app that can be opened again.")
        }
        _ = force ? app.forceTerminate() : app.terminate()
        for _ in 0..<60 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(250)) }
        guard app.isTerminated else { return ActionResult(ok: false, message: "\(a.name) didn't quit, so it was left running. It may be asking you to save.") }
        let c = NSWorkspace.OpenConfiguration(); c.activates = false
        // Something else, such as launchd, may have brought it back already.
        try? await Task.sleep(for: .seconds(1))
        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: c); return ActionResult(ok: true, message: "\(a.name) restarted.") }
        catch { return ActionResult(ok: false, message: "\(a.name) quit but didn't open again: \(error.localizedDescription)") }
    }

    // MARK: Single processes

    /// Background priority, the same switch as `taskpolicy -b`. Unlike `renice`, it can be undone without a password.
    static func setSlow(_ pid: Int32, _ slow: Bool) -> Bool { setpriority(PRIO_DARWIN_PROCESS, id_t(pid), slow ? PRIO_DARWIN_BG : 0) == 0 }
    static func setPaused(_ pid: Int32, _ paused: Bool) -> Bool { kill(pid, paused ? SIGSTOP : SIGCONT) == 0 }

    // MARK: Background jobs

    /// Better words for a few jobs. Everything else is described from its own launchd file.
    private static let known: [String: (name: String, about: String)] = [
        "local.freezewatch": ("FreezeWatch logger", "Records the numbers every minute. The longer history charts here need it."),
        "local.freezewatch.guard": ("FreezeWatch guard", "Slows down hungry macOS background services every 10 minutes."),
        "local.freezewatch.maint": ("FreezeWatch maintenance", "Restarts background parts of macOS, and the apps you listed in its settings, at 03:30 and 13:30 when its rules match."),
        "local.freezewatch.report": ("FreezeWatch daily report", "Writes a summary at 23:55."),
        "com.macpaw.CleanMyMac5.HealthMonitor": ("CleanMyMac HealthMonitor", "CleanMyMac's always-on monitor."),
        "com.rogueamoeba.arkaudiod": ("Rogue Amoeba audio helper", "Needed by SoundSource, Loopback and Audio Hijack."),
    ]

    struct JobState: Identifiable, Sendable {
        var id: String, name: String, about: String
        var on: Bool, running: Bool
        /// Belongs to the whole Mac, so changing it takes an administrator.
        var system: Bool
        var file: String?
        var pid: Int32?
        var lastExit: Int?
        var program: String?
        /// Starts when you log in, or is always kept running.
        var atLogin = false
        /// Starts again right after it ends, and the last time it ended with an error.
        var failing: Bool { !running && (lastExit ?? 0) > 0 }
    }

    /// Every background job that doesn't come with macOS.
    static func jobStates() async -> [JobState] {
        async let listed = Shell.run("/bin/launchctl", ["list"])
        async let disabled = Shell.run("/bin/launchctl", ["print-disabled", domain])
        let list = Launchctl.parseList(await listed.out), off = Launchctl.parseDisabled(await disabled.out)
        var out: [String: JobState] = [:]
        for (folder, system) in [(NSHomeDirectory() + "/Library/LaunchAgents", false), ("/Library/LaunchAgents", false), ("/Library/LaunchDaemons", true)] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where f.hasSuffix(".plist") {
                let path = folder + "/" + f
                guard let d = FileManager.default.contents(atPath: path), let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any], let label = p["Label"] as? String, !isApple(label) else { continue }
                let program = p["Program"] as? String ?? (p["ProgramArguments"] as? [String])?.first { !["/bin/bash", "/bin/sh", "/bin/zsh", "/usr/bin/env", "-c", "-l", "-lc"].contains($0) }
                let e = list[label]
                out[label] = JobState(id: label, name: known[label]?.name ?? name(label, program), about: known[label]?.about ?? about(p), on: system ? true : e != nil, running: e?.pid != nil,
                                      system: system, file: path, pid: e?.pid, lastExit: e?.exit, program: program, atLogin: (p["RunAtLoad"] as? Bool) == true || (p["KeepAlive"] as? Bool) == true || p["KeepAlive"] is [String: Any])
            }
        }
        // Login helpers that apps register themselves have no file in those folders.
        for (label, e) in list where out[label] == nil && !isApple(label) && !label.hasPrefix("application.") {
            out[label] = JobState(id: label, name: known[label]?.name ?? name(label, e.pid.flatMap(executablePath)), about: known[label]?.about ?? "Registered by its app.", on: true, running: e.pid != nil, system: false, file: nil, pid: e.pid, lastExit: e.exit, program: e.pid.flatMap(executablePath), atLogin: true)
        }
        for label in off where out[label] == nil && known[label] != nil { out[label] = JobState(id: label, name: known[label]!.name, about: known[label]!.about, on: false, running: false, system: false) }
        return out.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func isApple(_ label: String) -> Bool { label.hasPrefix("com.apple.") || label.hasPrefix("com.openssh.") || label.contains(".com.apple.") }

    private static func name(_ label: String, _ program: String?) -> String {
        if let program, let b = AppGrouper.bundle(program + "/") {
            let app = String((b.split(separator: "/").last ?? "").dropLast(4)).replacingOccurrences(of: "_", with: " "), last = label.split(separator: ".").last.map(String.init) ?? ""
            return last.lowercased() == app.lowercased() || app.lowercased().contains(last.lowercased()) ? app : "\(app): \(last)"
        }
        // Many labels are an app's identifier with a word added, such as com.example.app.Updater.
        var id = label.split(separator: ".").map(String.init), rest: [String] = []
        while id.count >= 3 {
            if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id.joined(separator: ".")) {
                let app = u.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
                return rest.isEmpty ? app : "\(app): \(rest.joined(separator: " "))"
            }
            rest.insert(id.removeLast(), at: 0)
        }
        let parts = label.split(separator: ".").map(String.init).filter { !["com", "org", "net", "io", "ai", "app", "local", "homebrew", "mxcl", "plist", "launchd", "launchagent", "agent"].contains($0.lowercased()) }
        return parts.isEmpty ? label : parts.suffix(2).joined(separator: " ")
    }

    private static func about(_ p: [String: Any]) -> String {
        var when: [String] = []
        if let s = p["StartInterval"] as? Int { when.append(s < 120 ? "Runs every \(s) seconds" : s < 3600 ? "Runs every \(s / 60) minutes" : s < 7200 ? "Runs every hour" : "Runs every \(s / 3600) hours") }
        if p["StartCalendarInterval"] != nil { when.append("Runs at set times") }
        if (p["KeepAlive"] as? Bool) == true || p["KeepAlive"] is [String: Any] { when.append("Is kept running") }
        else if (p["RunAtLoad"] as? Bool) == true { when.append("Starts when you log in") }
        return (when.isEmpty ? "Starts when it's needed" : when.joined(separator: ". ")) + "."
    }

    private static func plist(_ label: String) -> String { NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist" }

    static func setJob(_ label: String, on: Bool, plistPath: String? = nil) async -> ActionResult {
        let target = "\(domain)/\(label)", file = plistPath ?? [plist(label), "/Library/LaunchAgents/\(label).plist"].first { FileManager.default.fileExists(atPath: $0) } ?? plist(label)
        let name = known[label]?.name ?? label
        if on {
            _ = await Shell.run("/bin/launchctl", ["enable", target])
            guard FileManager.default.fileExists(atPath: file) else {
                return ActionResult(ok: true, message: "\(name) is allowed again. It starts at your next login, or when its app opens.")
            }
            let r = await Shell.run("/bin/launchctl", ["bootstrap", domain, file])
            return ActionResult(ok: r.ok, message: r.ok ? "\(name) is on." : "Couldn't turn on \(name): \(r.err)")
        }
        let d = await Shell.run("/bin/launchctl", ["disable", target])
        guard d.ok else { return ActionResult(ok: false, message: "Couldn't turn off \(name): \(d.err)") }
        _ = await Shell.run("/bin/launchctl", ["bootout", target])
        for _ in 0..<10 {
            if !(await Shell.run("/bin/launchctl", ["print", target], timeout: 5)).ok { return ActionResult(ok: true, message: "\(name) is off.") }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return ActionResult(ok: false, message: "\(name) is set to stay off, but it's still running until you log out.")
    }
}
