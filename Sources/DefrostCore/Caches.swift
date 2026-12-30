import Foundation

/// The places caches are looked for. Tests and the self-test pass folders of their own.
public struct CacheRoots: Sendable {
    public var home: String
    /// The per-user cache folder macOS hands to programs, mostly filled with compiled graphics code.
    public var system: String?
    public init(home: String, system: String?) { self.home = home; self.system = system }

    public var library: String { home + "/Library/Caches" }
    public var support: String { home + "/Library/Application Support" }
    public var dotCache: String { home + "/.cache" }
}

public enum CacheKind: String, Codable, Sendable, CaseIterable {
    case app, developer, unsure, macOS
}

/// Caches of one app or tool, which can be spread over several folders.
public struct CacheItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: CacheKind
    public var paths: [String]
    /// What clearing costs you, when it's more than a slower start.
    public var note: String?
    /// Safe to tick without a second thought. Everything else has to be ticked by hand.
    public var routine: Bool
    /// Names and identifiers of the app it belongs to, in lower case without spaces or signs.
    public var owners: Set<String>
    /// First words of commands that must not be running.
    public var commands: [String]
    public var mb = 0.0
    /// Who has it open right now.
    public var usedBy: [String] = []

    public init(id: String, name: String, kind: CacheKind, paths: [String], note: String? = nil, routine: Bool = true, owners: Set<String> = [], commands: [String] = []) {
        self.id = id; self.name = name; self.kind = kind; self.paths = paths; self.note = note; self.routine = routine; self.owners = owners; self.commands = commands
    }
    public var canClear: Bool { kind != .macOS && usedBy.isEmpty }
}

/// The total and the biggest items at one moment.
public struct CacheSample: Codable, Sendable {
    public var date: Date
    public var mb: Double
    public var items: [String: Double]
    /// Free space on the disk. Not in samples from before 2.8.
    public var freeGB: Double?
    public init(date: Date, mb: Double, items: [String: Double], freeGB: Double? = nil) { self.date = date; self.mb = mb; self.items = items; self.freeGB = freeGB }

    /// How much each item grew since the oldest sample of the last `days`. Items that weren't there then are left out,
    /// because a small one may simply not have been written down.
    public static func growth(_ samples: [CacheSample], now: [CacheItem], at date: Date, days: Double = 7) -> (since: Date, mb: [String: Double])? {
        guard let old = samples.filter({ date.timeIntervalSince($0.date) <= days * 86400 }).min(by: { $0.date < $1.date }), date.timeIntervalSince(old.date) >= 3600 else { return nil }
        return (old.date, Dictionary(now.compactMap { i in old.items[i.id].map { (i.id, i.mb - $0) } }, uniquingKeysWith: { a, _ in a }))
    }
}

/// Decides what a folder is. It only looks at names, so it can be tested without a disk.
public enum CacheCatalog {
    struct Tool { var name: String, path: String, note: String?, routine = true, commands: [String] = [] }

    static let unknown = "Defrost doesn't know what made this. Look inside first."
    private static let again = "Downloaded again when needed."
    /// Developer tools with a cache outside the usual folder, or with something to say about it. Paths start at the home folder.
    static let tools: [Tool] = [
        Tool(name: "uv (Python packages)", path: ".cache/uv", note: again, commands: ["uv", "uvx"]),
        Tool(name: "pip (Python packages)", path: "Library/Caches/pip", note: again, commands: ["pip", "pip3"]),
        Tool(name: "npm downloads", path: ".npm/_cacache", note: again, commands: ["npm install", "npm ci", "npm i"]),
        Tool(name: "npx tools", path: ".npm/_npx", note: again),
        Tool(name: "node-gyp", path: "Library/Caches/node-gyp", note: again, commands: ["node-gyp"]),
        Tool(name: "Yarn", path: "Library/Caches/Yarn", note: again, commands: ["yarn"]),
        Tool(name: "pnpm", path: "Library/Caches/pnpm", note: again, commands: ["pnpm"]),
        Tool(name: "Bun", path: ".bun/install/cache", note: again, commands: ["bun install", "bun add"]),
        Tool(name: "Deno", path: "Library/Caches/deno", note: again, commands: ["deno"]),
        Tool(name: "Homebrew downloads", path: "Library/Caches/Homebrew", note: again, commands: ["brew"]),
        Tool(name: "Go builds", path: "Library/Caches/go-build", note: "The next build takes longer.", commands: ["go", "compile", "link", "gopls"]),
        Tool(name: "Go modules", path: "go/pkg/mod", note: again, commands: ["go", "gopls"]),
        Tool(name: "Cargo downloads", path: ".cargo/registry/cache", note: again, commands: ["cargo"]),
        Tool(name: "Gradle", path: ".gradle/caches", note: "The next build takes longer.", commands: ["gradle", "gradlew"]),
        Tool(name: "CocoaPods", path: "Library/Caches/CocoaPods", note: again, commands: ["pod"]),
        Tool(name: "Xcode build files", path: "Library/Developer/Xcode/DerivedData", note: "The next build takes longer.", commands: ["Xcode", "xcodebuild"]),
        Tool(name: "Playwright browsers", path: "Library/Caches/ms-playwright", note: "Browser tests fail until you run “npx playwright install”.", routine: false),
        Tool(name: "Puppeteer browsers", path: ".cache/puppeteer", note: "Scripts that use them fail until the browser is installed again.", routine: false),
        Tool(name: "Hugging Face models", path: ".cache/huggingface", note: "AI models, often many gigabytes to download again.", routine: false),
        Tool(name: "PyTorch models", path: ".cache/torch", note: "AI models, often many gigabytes to download again.", routine: false),
        Tool(name: "Whisper models", path: ".cache/whisper", note: "AI models, often many gigabytes to download again.", routine: false),
        Tool(name: "Codex tools", path: ".cache/codex-runtimes", note: "Programs that Codex runs. It has to download them again.", routine: false, commands: ["codex"]),
    ]

    /// Parts of macOS whose folders don't start with com.apple.
    private static let apple: Set<String> = ["animoji", "cloudkit", "familycircle", "familycircled", "gamekit", "geoservices", "passkit", "sirientitycache", "spindump", "ssu", "askpermissiond", "conversationcache", "telemetrysignalcache"]
    /// Folders named after the company instead of the app.
    private static let makers: Set<String> = ["Google", "Microsoft", "NVIDIA", "BraveSoftware", "Adobe", "Mozilla", "Nekki Limited"]

    public static func plain(_ s: String) -> String { String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init)) }

    public static func isApple(_ folder: String) -> Bool {
        let f = folder.lowercased()
        return f.hasPrefix("com.apple.") || f.contains(".com.apple.") || f == "com.apple" || apple.contains(f)
    }

    public static func tool(_ path: String, home: String) -> CacheItem? {
        tools.first { home + "/" + $0.path == path }.map { t in
            CacheItem(id: "tool:" + t.path, name: t.name, kind: .developer, paths: [path], note: t.note, routine: t.routine, owners: [], commands: t.commands)
        }
    }

    /// Every tool with a known place, whether it's there or not.
    public static func tools(home: String) -> [CacheItem] { tools.compactMap { tool(home + "/" + $0.path, home: home) } }

    /// Whether a name reads like an app identifier, such as com.example.app.
    public static func isIdentifier(_ s: String) -> Bool {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        return p.count >= 3 && !s.contains(" ") && p.allSatisfy { !$0.isEmpty }
    }

    /// One folder of ~/Library/Caches, ~/.cache or the per-user system folder. `appName` finds an installed app by its
    /// identifier or its plain name.
    public static func folder(_ folder: String, at path: String, home: String, holdsProjects: Bool, appName: (String) -> String?) -> CacheItem {
        if let t = tool(path, home: home) { return t }
        if isApple(folder) { return CacheItem(id: "macOS", name: "macOS", kind: .macOS, paths: [path], note: "macOS looks after these itself.", routine: false) }
        if folder == "clang" { return CacheItem(id: "tool:clang", name: "Compiler modules", kind: .developer, paths: [path], note: "The next build takes longer.", commands: ["clang", "swift-build", "swift-frontend", "xcodebuild"]) }
        var base = folder
        for end in [".ShipIt", "-updater", ".helper", ".Helper", ".UpdateService"] where base.hasSuffix(end) { base = String(base.dropLast(end.count)) }
        let found = appName(base) ?? appName(folder)
        let name = found ?? base
        // An identifier without an app is what an uninstalled app or a small tool leaves behind.
        let known = found != nil || isIdentifier(base) || makers.contains(folder)
        var item = CacheItem(id: plain(name), name: name, kind: known ? .app : .unsure, paths: [path], routine: known, owners: [plain(name), plain(base), plain(folder)])
        if !known { item.note = unknown }
        if holdsProjects { item.note = "Holds copies of code projects. Check that nothing in them is yours alone."; item.routine = false }
        return item
    }

    /// Folders that browsers, and apps built on one, fill with copies of web files. Website data such as logins, offline
    /// files and settings is kept in other folders, which aren't listed here.
    private static let web: Set<String> = ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "ShaderCache", "GrShaderCache", "GraphiteDawnCache"]
    private static let editor: Set<String> = ["CachedData", "CachedExtensionVSIXs"]
    private static let profileSigns: Set<String> = ["Local Storage", "Preferences", "Cookies", "Local State", "Network", "Session Storage", "LocalPrefs.json"]

    /// Which of a folder's children are caches. Any app may call a folder "Cache" and keep something of yours in it, so
    /// the folder has to look like a browser profile, or like an editor built on one.
    public static func webCaches(in children: Set<String>) -> [String] {
        var out: Set<String> = []
        if !children.isDisjoint(with: profileSigns) { out.formUnion(children.intersection(web)) }
        if children.contains("User"), children.contains("CachedData") { out.formUnion(children.intersection(editor)) }
        return out.sorted()
    }

    /// The app a folder inside Application Support belongs to.
    public static func supportOwner(_ relative: String) -> String {
        let p = relative.split(separator: "/").map(String.init)
        guard let first = p.first else { return relative }
        return p.count > 1 && makers.contains(first) ? first + " " + p[1] : first
    }

    /// Joins folders of the same app into one item.
    public static func merge(_ items: [CacheItem]) -> [CacheItem] {
        var out: [String: CacheItem] = [:], order: [String] = []
        for i in items {
            var i = i
            guard var o = out[i.id] else { out[i.id] = i; order.append(i.id); continue }
            // Once one folder tells whose they are, the other isn't a mystery any more.
            if o.kind != i.kind {
                if o.note == unknown { o.note = nil; o.routine = true }
                if i.note == unknown { i.note = nil; i.routine = true }
            }
            o.paths += i.paths.filter { !o.paths.contains($0) }; o.mb += i.mb; o.owners.formUnion(i.owners)
            o.routine = o.routine && i.routine; o.note = o.note ?? i.note
            if o.kind == .unsure { o.kind = i.kind }
            out[i.id] = o
        }
        return order.compactMap { out[$0] }
    }

    /// Who is using an item: apps that are open, commands that are running, and anything with one of its files open.
    /// `files` are (process name, path) pairs, `apps` maps plain names and identifiers to what the app is called.
    public static func users(of item: CacheItem, apps: [String: String], commands: [String], files: [(String, String)]) -> [String] {
        var out: [String] = []
        func add(_ n: String) { if !out.contains(n) { out.append(n) } }
        for o in item.owners.sorted() { if let n = apps[o] { add(n) } }
        for c in commands {
            let words = c.split(separator: " ", maxSplits: 1), first = words.first.map { String($0.split(separator: "/").last ?? $0) } ?? ""
            let line = words.count > 1 ? first + " " + words[1] : first
            for want in item.commands where line == want || line.hasPrefix(want + " ") { add(String(want.split(separator: " ")[0])) }
            // A script started from inside the cache, which may not keep any file open.
            if item.paths.contains(where: { c.contains($0 + "/") }) { add(first) }
        }
        for (who, path) in files where item.paths.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { add(who) }
        return out
    }
}

extension Policy {
    /// The last check before a folder is emptied. Only folders at known depths inside the known cache places pass, so a
    /// mistake elsewhere can't reach your documents.
    public static func canClear(_ path: String, roots: CacheRoots) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return false }
        if CacheCatalog.tool(path, home: roots.home) != nil { return true }
        for root in [roots.library, roots.dotCache, roots.system].compactMap({ $0 }) where path.hasPrefix(root + "/") {
            let rest = path.dropFirst(root.count + 1)
            return !rest.contains("/") && !CacheCatalog.isApple(String(rest))
        }
        if path.hasPrefix(roots.support + "/") {
            let rest = path.dropFirst(roots.support.count + 1).split(separator: "/").map(String.init)
            return rest.count >= 2 && !CacheCatalog.isApple(rest[0]) && !CacheCatalog.webCaches(in: [rest.last!, "Preferences"]).isEmpty
                || rest.count == 2 && !CacheCatalog.webCaches(in: [rest[1], "User", "CachedData"]).filter({ $0 == rest[1] }).isEmpty
        }
        return false
    }
}
