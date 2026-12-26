import AppKit
import DefrostCore

/// Finds, measures and empties caches. Measuring only reads; `clear` is the one place that deletes.
enum CacheDisk {
    static let roots: CacheRoots = {
        var b = [CChar](repeating: 0, count: Int(PATH_MAX))
        let n = confstr(_CS_DARWIN_USER_CACHE_DIR, &b, b.count)
        let system = n > 0 ? real(String(cString: b)) : nil
        return CacheRoots(home: NSHomeDirectory(), system: system)
    }()

    static func real(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    private static func folders(_ path: String) -> [String] {
        trace?(path)
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { isFolder(path + "/" + $0) }.sorted()
    }
    /// A real folder, not a link to one.
    private static func isFolder(_ path: String) -> Bool { var s = stat(); return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR }

    // MARK: Finding

    /// Installed apps by identifier and by plain name.
    private static func installed() -> [String: String] {
        var out: [String: String] = [:]
        for dir in ["/Applications", NSHomeDirectory() + "/Applications", "/Applications/Utilities"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                let name = String(f.dropLast(4)).replacingOccurrences(of: "_", with: " ")
                out[CacheCatalog.plain(name)] = name
                if let info = NSDictionary(contentsOfFile: dir + "/" + f + "/Contents/Info.plist"), let id = info["CFBundleIdentifier"] as? String { out[id.lowercased()] = name }
            }
        }
        return out
    }

    static func find(_ roots: CacheRoots) -> [CacheItem] {
        let apps = installed()
        func appName(_ s: String) -> String? {
            if CacheCatalog.isIdentifier(s) {
                // Helpers add words to the app's identifier.
                var p = s.lowercased().split(separator: ".").map(String.init)
                while p.count >= 3 { if let n = apps[p.joined(separator: ".")] { return n }; p.removeLast() }
                return nil
            }
            return apps[CacheCatalog.plain(s)]
        }
        var out: [CacheItem] = []
        for root in [roots.library, roots.dotCache, roots.system].compactMap({ $0 }) {
            // Opening some of macOS's own, such as Music's, makes it ask you for permission. They're never cleared anyway.
            for f in folders(root) where !CacheCatalog.isApple(f) {
                let path = root + "/" + f
                out.append(CacheCatalog.folder(f, at: path, home: roots.home, holdsProjects: holdsProjects(path), appName: appName))
            }
        }
        for t in CacheCatalog.tools(home: roots.home) where isFolder(t.paths[0]) && !out.contains(where: { $0.paths.contains(t.paths[0]) }) { out.append(t) }
        // Browser profiles sit at most a few folders deep.
        func look(_ path: String, _ depth: Int) {
            let children = folders(path), all = Set((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            let found = CacheCatalog.webCaches(in: all).filter(children.contains)
            if !found.isEmpty {
                let owner = CacheCatalog.supportOwner(String(path.dropFirst(roots.support.count + 1))), name = appName(owner) ?? owner
                out.append(CacheItem(id: CacheCatalog.plain(name), name: name, kind: .app, paths: found.map { path + "/" + $0 }, owners: [CacheCatalog.plain(name), CacheCatalog.plain(owner)]))
            }
            if depth < 5 { for c in children where !found.contains(c) && !["IndexedDB", "Service Worker", "File System", "Local Storage", "node_modules"].contains(c) { look(path + "/" + c, depth + 1) } }
        }
        for f in folders(roots.support) where !CacheCatalog.isApple(f) { look(roots.support + "/" + f, 1) }
        return CacheCatalog.merge(out)
    }

    private static func holdsProjects(_ path: String) -> Bool {
        func look(_ p: String, _ depth: Int) -> Bool {
            let c = (try? FileManager.default.contentsOfDirectory(atPath: p)) ?? []
            if c.contains(where: { $0.hasSuffix(".git") }) { return true }
            return depth < 3 && c.count < 200 && c.contains { isFolder(p + "/" + $0) && look(p + "/" + $0, depth + 1) }
        }
        return look(path, 1)
    }

    // MARK: Measuring

    /// Set by `--measure`: hears about each folder before it's opened.
    nonisolated(unsafe) static var trace: ((String) -> Void)?

    /// Space on disk in MB. Files with several names inside the folder count once.
    static func size(_ path: String) -> Double {
        var bytes: Int64 = 0, seen: Set<UInt64> = []
        walk(path) { e in
            if let trace, e.pointee.fts_info == UInt16(FTS_D) { trace(String(cString: e.pointee.fts_path)) }
            guard let s = e.pointee.fts_statp, e.pointee.fts_info != UInt16(FTS_DP) else { return }
            if s.pointee.st_nlink > 1, e.pointee.fts_info == UInt16(FTS_F), !seen.insert(s.pointee.st_ino).inserted { return }
            bytes += Int64(s.pointee.st_blocks) * 512
        }
        return Double(bytes) / 1_048_576
    }

    /// Goes through a folder without following links or leaving its disk. Folders come twice: before and after their contents.
    private static func walk(_ path: String, _ visit: (UnsafeMutablePointer<FTSENT>) -> Void) {
        guard let c = strdup(path) else { return }
        defer { free(c) }
        var args: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let f = fts_open(&args, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(f) }
        while let e = fts_read(f) { visit(e) }
    }

    static func measure(_ roots: CacheRoots) async -> [CacheItem] {
        await Task.detached(priority: .background) {
            find(roots).map { i in var i = i; i.mb = i.paths.map(size).reduce(0, +); return i }.filter { $0.mb >= 1 }.sorted { ($0.mb, $1.id) > ($1.mb, $0.id) }
        }.value
    }

    // MARK: In use

    struct Running: Sendable { var apps: [String: String], commands: [String], files: [(String, String)] }

    /// nil when macOS didn't answer. Then nothing counts as free to clear.
    @MainActor
    static func running() async -> Running? {
        var apps: [String: String] = [:]
        for a in NSWorkspace.shared.runningApplications where a.processIdentifier != getpid() {
            let name = a.localizedName ?? a.bundleURL?.deletingPathExtension().lastPathComponent ?? ""
            for k in [a.localizedName, a.bundleIdentifier, a.bundleURL?.deletingPathExtension().lastPathComponent].compactMap({ $0 }) where !k.isEmpty { apps[CacheCatalog.plain(k)] = name }
        }
        async let ps = Shell.run("/bin/ps", ["-U", "\(getuid())", "-o", "args="], timeout: 15)
        async let open = Shell.run("/usr/sbin/lsof", ["-w", "-n", "-P", "-u", "\(getuid())", "-F", "pcn"], timeout: 60)
        let commands = await ps, files = await open
        // lsof ends with an error when it couldn't read one of many processes, so what counts is that it had something to say.
        guard commands.ok, !files.timedOut, files.out.count > 1000 else { return nil }
        var list: [(String, String)] = [], who = "", mine = false
        for l in files.out.split(separator: "\n") {
            switch l.first {
            case "p": mine = Int32(l.dropFirst()) == getpid()
            case "c": who = l.dropFirst().replacingOccurrences(of: "\\x20", with: " ")
            case "n": if !mine, l.dropFirst().first == "/" { list.append((who, String(l.dropFirst()))) }
            default: break
            }
        }
        return Running(apps: apps, commands: commands.out.split(separator: "\n").map(String.init), files: list)
    }

    static func mark(_ items: [CacheItem], _ r: Running?) -> [CacheItem] {
        items.map { i in var i = i; i.usedBy = i.kind == .macOS ? [] : r.map { CacheCatalog.users(of: i, apps: $0.apps, commands: $0.commands, files: $0.files) } ?? ["an unknown program"]; return i }
    }

    // MARK: Clearing

    /// Empties the item's folders and keeps the folders themselves. Returns what was freed and how many files stayed.
    static func clear(_ item: CacheItem, _ roots: CacheRoots) async -> (freed: Double, left: Int, refused: Bool) {
        await Task.detached(priority: .utility) {
            var freed = 0.0, left = 0, refused = false
            for path in item.paths {
                var s = stat()
                guard lstat(path, &s) == 0 else { continue }   // already gone
                // A link anywhere on the way could lead out of the cache, so the path has to be the real one.
                guard Policy.canClear(path, roots: roots), s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid(), real(path) == path else { refused = true; continue }
                let before = size(path)
                walk(path) { e in
                    guard e.pointee.fts_level > 0 else { return }
                    let p = e.pointee.fts_accpath!
                    switch Int32(e.pointee.fts_info) {
                    case FTS_D:
                        // Some tools, such as Go, make their folders read-only.
                        if let m = e.pointee.fts_statp?.pointee.st_mode, m & S_IWUSR == 0 { chmod(p, m & 0o7777 | S_IRWXU) }
                    case FTS_DP: if rmdir(p) != 0, errno != ENOENT { left += 1 }
                    case FTS_DNR, FTS_ERR, FTS_NS, FTS_DC: left += 1
                    default: if unlink(p) != 0, errno != ENOENT { left += 1 }
                    }
                }
                freed += max(0, before - size(path))
            }
            return (freed, left, refused)
        }.value
    }
}
