import Foundation

/// Where screenshots are saved, and whether that place can hold them up. Works from the list of mounted disks,
/// so a server that doesn't answer can't hang the check.
public enum SaveFolder: String, Sendable {
    case fine, network, cloud, missing, readOnly

    public struct Mount: Sendable {
        public var path: String, local: Bool
        public init(_ path: String, local: Bool) { self.path = path; self.local = local }
    }

    /// The folder macOS uses: the one for screenshots alone, else the general one, else the Desktop.
    public static func path(screenshots: String?, general: String?, home: String) -> String {
        let p = [screenshots, general].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "~/Desktop"
        let full = p == "~" ? home : p.hasPrefix("~/") ? home + p.dropFirst() : p
        return full.count > 1 && full.hasSuffix("/") ? String(full.dropLast()) : full
    }

    public static func isNetwork(_ path: String, mounts: [Mount]) -> Bool {
        let on = mounts.filter { $0.path == "/" || path == $0.path || path.hasPrefix($0.path + "/") }.max { $0.path.count < $1.path.count }
        return on.map { !$0.local } ?? false
    }

    /// `look` touches the disk, so it's only asked about folders on this Mac.
    public static func judge(_ path: String, home: String, mounts: [Mount], look: (String) -> (exists: Bool, writable: Bool, cloud: Bool)) -> SaveFolder {
        if isNetwork(path, mounts: mounts) { return .network }
        if path.hasPrefix(home + "/Library/Mobile Documents/") || path.hasPrefix(home + "/Library/CloudStorage/") { return .cloud }
        let l = look(path)
        return !l.exists ? .missing : !l.writable ? .readOnly : l.cloud ? .cloud : .fine
    }

    public var words: String {
        switch self {
        case .fine: "A folder on this Mac, so it isn't what slows screenshots down."
        case .network: "This folder is on a network drive. When the drive is slow or away, saving a screenshot can hang."
        case .cloud: "This folder is synced with a cloud service, which can slow saving down."
        case .missing: "This folder doesn't exist, so screenshots can't be saved there."
        case .readOnly: "This folder can't be written to, so screenshots can't be saved there."
        }
    }
}
