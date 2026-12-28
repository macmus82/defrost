import AppKit
import DefrostCore

/// macOS's screenshot settings, and restarting the programs behind them.
struct ScreenshotState: Sendable, Equatable {
    var instant: Bool
    var folder: String
    var verdict: SaveFolder
}

enum Screenshots {
    static let domain = "com.apple.screencapture"

    static func read(_ domain: String = domain) -> ScreenshotState {
        let d = domain as CFString
        CFPreferencesAppSynchronize(d)
        func text(_ key: String) -> String? { CFPreferencesCopyAppValue(key as CFString, d) as? String }
        var exists = DarwinBoolean(false)
        let thumbnail = CFPreferencesGetAppBooleanValue("show-thumbnail" as CFString, d, &exists)
        let home = NSHomeDirectory(), folder = SaveFolder.path(screenshots: text("location-screenshot"), general: text("location"), home: home)
        let verdict = SaveFolder.judge(folder, home: home, mounts: mounts()) { p in
            var dir: ObjCBool = false
            let there = FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
            return (there, access(p, W_OK) == 0, there && FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: p)))
        }
        return ScreenshotState(instant: exists.boolValue && !thumbnail, folder: folder, verdict: verdict)
    }

    /// Without the preview in the corner, macOS saves the file at once. Turning this off again removes the setting, which is how macOS comes.
    static func setInstant(_ on: Bool, _ domain: String = domain) -> Bool {
        CFPreferencesSetAppValue("show-thumbnail" as CFString, on ? kCFBooleanFalse : nil, domain as CFString)
        return CFPreferencesAppSynchronize(domain as CFString)
    }

    static func setFolder(_ path: String, _ domain: String = domain) -> Bool {
        let d = domain as CFString
        // The setting for screenshots alone wins over the general one, so change the one that counts.
        let key = CFPreferencesCopyAppValue("location-screenshot" as CFString, d) != nil ? "location-screenshot" : "location"
        CFPreferencesSetAppValue(key as CFString, path as CFString, d)
        return CFPreferencesAppSynchronize(d)
    }

    /// Reads what the system already knows about mounted disks, without asking the disks.
    static func mounts() -> [SaveFolder.Mount] {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo_r_np(&list, MNT_NOWAIT)
        guard n > 0, let list else { return [] }
        defer { free(list) }
        return (0..<Int(n)).map { i in
            let path = withUnsafePointer(to: &list[i].f_mntonname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
            return SaveFolder.Mount(path, local: list[i].f_flags & UInt32(MNT_LOCAL) != 0)
        }
    }

    /// Stops any screenshot under way, then restarts the program that listens for the shortcuts. macOS opens the
    /// other two again with the next screenshot.
    static func restart() async -> ActionResult {
        for name in ["screencapture", "screencaptureui"] {
            guard await stop(name) else { return ActionResult(ok: false, message: "\(name) didn't stop, so screenshots may still be stuck. Logging out and in clears it.") }
        }
        let old = await Actions.pid(of: "SystemUIServer")
        if old != nil { guard await stop("SystemUIServer") else { return ActionResult(ok: false, message: "macOS didn't allow restarting SystemUIServer.") } }
        for i in 0..<30 {
            if let now = await Actions.pid(of: "SystemUIServer"), now != old { return ActionResult(ok: true, message: "Screenshots restarted. Try one now.") }
            // It normally comes back by itself.
            if i == 8 { _ = await Shell.run("/bin/launchctl", ["kickstart", "gui/\(getuid())/com.apple.SystemUIServer.agent"]) }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return ActionResult(ok: false, message: "SystemUIServer hasn't come back. Logging out and in starts it again.")
    }

    /// Asks this user's copies of a program to end, and ends them by force if they are stuck. True when they are gone.
    static func stop(_ name: String) async -> Bool {
        func mine() async -> [Int32] {
            await Shell.run("/usr/bin/pgrep", ["-x", "-U", "\(getuid())", name], timeout: 5).out.split(separator: "\n").compactMap { Int32($0) }
        }
        let first = await mine()
        for signal in [SIGTERM, SIGKILL] {
            // Only the copies seen at the start: a new one means it has already been restarted.
            for p in Set(await mine()).intersection(first) { kill(p, signal) }
            for _ in 0..<10 {
                if Set(await mine()).isDisjoint(with: first) { return true }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        return false
    }
}
