import Foundation
import Testing
@testable import DefrostCore

@Suite struct CacheTests {
    let roots = CacheRoots(home: "/Users/me", system: "/private/var/folders/a/b/C")
    private func folder(_ f: String, projects: Bool = false, app: String? = nil) -> CacheItem {
        CacheCatalog.folder(f, at: "/Users/me/Library/Caches/" + f, home: "/Users/me", holdsProjects: projects) { _ in app }
    }

    @Test func onlyCacheFoldersCanBeCleared() {
        for p in ["/Users/me/Library/Caches/com.example.app", "/Users/me/.cache/uv", "/Users/me/.npm/_cacache", "/Users/me/go/pkg/mod", "/private/var/folders/a/b/C/com.example.app",
                  "/Users/me/Library/Application Support/Chat/Cache", "/Users/me/Library/Application Support/Chat/Partitions/x/Code Cache", "/Users/me/Library/Application Support/Editor/CachedData"] {
            #expect(Policy.canClear(p, roots: roots), "\(p)")
        }
        for p in ["", "/", "/Users/me", "/Users/me/Documents", "/Users/me/Library/Caches", "/Users/me/Library/Caches/", "/Users/me/Library/Caches/../../Documents", "/Users/me/Library/Caches/a/b", "/Users/me/.cache", "/Users/me/.npm",
                  "/Users/me/Library/Caches/com.apple.Safari", "/Users/me/Library/Caches/CloudKit", "/private/var/folders/a/b/C", "/private/var/folders/a/b/C/com.apple.metal", "/private/var/folders/a/b/T/x",
                  "/Users/me/Library/Application Support/Chat", "/Users/me/Library/Application Support/Cache", "/Users/me/Library/Application Support/Chat/Local Storage", "/Users/me/Library/Application Support/Chat/Cookies",
                  "/Users/me/Library/Application Support/Chat/User", "/Users/me/Library/Application Support/com.apple.x/Cache", "/Users/other/Library/Caches/x", "/Users/me2/.cache/uv"] {
            #expect(!Policy.canClear(p, roots: roots), "\(p)")
        }
    }

    @Test func aFolderNamedCacheIsNotEnough() {
        #expect(CacheCatalog.webCaches(in: ["Cache", "Saves"]).isEmpty)
        #expect(CacheCatalog.webCaches(in: ["Cache", "GPUCache", "Preferences", "Cookies", "Local Storage"]) == ["Cache", "GPUCache"])
        #expect(CacheCatalog.webCaches(in: ["CachedData", "User", "logs"]) == ["CachedData"])
        #expect(CacheCatalog.webCaches(in: ["CachedData"]).isEmpty)
    }

    @Test func sortsFoldersByWhoMadeThem() {
        #expect(folder("com.apple.helpd").kind == .macOS && folder("GeoServices").kind == .macOS)
        #expect(!folder("com.apple.helpd").canClear)
        #expect(folder("pip").kind == .developer)
        let left = folder("com.example.gone")
        #expect(left.kind == .app && left.routine && left.name == "com.example.gone")
        #expect(folder("com.example.chat.ShipIt", app: "Chat").id == "chat")
        let odd = folder("run")
        #expect(odd.kind == .unsure && !odd.routine && odd.note != nil)
        #expect(!folder("com.example.git", projects: true).routine)
        #expect(!folder("ms-playwright").routine)
    }

    @Test func joinsFoldersOfOneApp() {
        var a = folder("com.example.chat", app: "Chat"), b = CacheItem(id: "chat", name: "Chat", kind: .app, paths: ["/x"], owners: ["chatbeta"])
        a.mb = 10; b.mb = 5
        let m = CacheCatalog.merge([a, folder("pip"), b])
        #expect(m.count == 2 && m[0].mb == 15 && m[0].paths.count == 2 && m[0].owners.contains("chatbeta"))
        let profile = CacheItem(id: "studio", name: "studio", kind: .app, paths: ["/y"])
        for pair in [[folder("studio"), profile], [profile, folder("studio")]] { let j = CacheCatalog.merge(pair); #expect(j.count == 1 && j[0].routine && j[0].note == nil && j[0].kind == .app) }
        #expect(!CacheCatalog.merge([folder("studio", projects: true), profile])[0].routine)
        #expect(CacheCatalog.supportOwner("Google/Chrome/Default") == "Google Chrome")
        #expect(CacheCatalog.supportOwner("Editor/Partitions/x") == "Editor")
    }

    @Test func seesWhatIsInUse() {
        let uv = CacheCatalog.tool("/Users/me/.cache/uv", home: "/Users/me")!, chat = folder("com.example.chat", app: "Chat")
        func users(_ i: CacheItem, apps: [String: String] = [:], _ commands: [String] = [], _ files: [(String, String)] = []) -> [String] { CacheCatalog.users(of: i, apps: apps, commands: commands, files: files) }
        #expect(users(uv).isEmpty)
        #expect(users(uv, ["/opt/bin/uvx some-server"]) == ["uvx"])
        #expect(users(uv, ["/usr/bin/uvular x", "python uv"]).isEmpty)
        #expect(users(uv, ["/usr/bin/python3 /Users/me/.cache/uv/archive-v0/a/bin/server"]) == ["python3"])
        #expect(users(uv, [], [("python3", "/Users/me/.cache/uv/archive-v0/a.so"), ("vim", "/Users/me/.cache/uv2/a")]) == ["python3"])
        #expect(users(chat, apps: ["comexamplechat": "Chat", "other": "Other"]) == ["Chat"])
        let npm = CacheCatalog.tool("/Users/me/.npm/_cacache", home: "/Users/me")!
        #expect(users(npm, ["npm install left"]) == ["npm"] && users(npm, ["npm exec server"]).isEmpty)
        var busy = chat; busy.usedBy = ["Chat"]
        #expect(!busy.canClear)
    }

    @Test func growthComparesWithTheOldestOfTheWeek() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func s(_ days: Double, _ mb: Double) -> CacheSample { CacheSample(date: now.addingTimeInterval(-days * 86400), mb: mb, items: ["a": mb]) }
        var a = CacheItem(id: "a", name: "A", kind: .app, paths: []), b = a; a.mb = 500; b.id = "b"; b.mb = 9
        let g = CacheSample.growth([s(20, 1), s(6, 200), s(1, 400)], now: [a, b], at: now)
        #expect(g?.mb == ["a": 300])
        #expect(CacheSample.growth([s(0.01, 1)], now: [a], at: now) == nil)
    }

    @Test func automaticClearingLeavesTheDoubtfulAlone() {
        func item(_ id: String, _ mb: Double = 500, kind: CacheKind = .app, routine: Bool = true, usedBy: [String] = []) -> CacheItem {
            var i = CacheItem(id: id, name: id, kind: kind, paths: ["/x/" + id], routine: routine); i.mb = mb; i.usedBy = usedBy; return i
        }
        let all = [item("fine"), item("small", 3), item("models", routine: false), item("open", usedBy: ["Open"]), item("mac", kind: .macOS), item("kept"), item("protected")]
        #expect(Policy.routineCaches(all, keep: ["kept"]) { $0.id == "protected" }.map(\.id) == ["fine"])
    }

    @Test func judgesTheScreenshotFolder() {
        #expect(SaveFolder.path(screenshots: nil, general: nil, home: "/Users/me") == "/Users/me/Desktop")
        #expect(SaveFolder.path(screenshots: "", general: "~/Shots/", home: "/Users/me") == "/Users/me/Shots")
        #expect(SaveFolder.path(screenshots: "/a", general: "/b", home: "/Users/me") == "/a")
        let mounts = [SaveFolder.Mount("/", local: true), .init("/Volumes/NAS", local: false), .init("/Volumes/Disk", local: true)]
        var looked = 0
        func judge(_ p: String, _ l: (Bool, Bool, Bool) = (true, true, false)) -> SaveFolder { SaveFolder.judge(p, home: "/Users/me", mounts: mounts) { _ in looked += 1; return l } }
        #expect(judge("/Volumes/NAS/shots") == .network && judge("/Volumes/NAS") == .network && looked == 0)
        #expect(judge("/Volumes/NASTY") == .fine && judge("/Volumes/Disk/x") == .fine && judge("/Users/me/Desktop") == .fine)
        #expect(judge("/Users/me/Library/CloudStorage/Dropbox/x") == .cloud && judge("/Users/me/Desktop", (true, true, true)) == .cloud)
        #expect(judge("/gone", (false, false, false)) == .missing && judge("/locked", (true, false, false)) == .readOnly)
    }

    @Test func onlyQuietHelpersAreRestartedForMemory() {
        var p = ProcInfo(pid: 50, ppid: 1, uid: 501, cpuSeconds: 0, rssMB: 1, path: "/Applications/Helper.app/Contents/MacOS/Helper", cpu: 0); p.exec = p.path
        var good = AppUsage(id: "/Applications/Helper.app", name: "Nice Helper", kind: .agent, bundlePath: "/Applications/Helper.app"); good.pids = [50]
        let hog = Finding(app: good.id, name: good.name, kind: .memory, serious: true, text: "", since: Date())
        func may(_ a: AppUsage, _ f: [Finding]? = nil, _ ps: [ProcInfo]? = nil, hosts: Set<String> = [], protected: Bool = false) -> Bool {
            Policy.mayRestartAlone(a, findings: f ?? [hog], processes: ps ?? [p], hosts: hosts, isProtected: protected, myUID: 501, myPID: 9)
        }
        #expect(may(good))
        #expect(!may(good, []) && !may(good, nil, []) && !may(good, hosts: ["Helper"]) && !may(good, protected: true))
        for change in [{ $0.kind = .app }, { $0.kind = .macOS }, { $0.front = true }, { $0.hung = true }, { $0.copies = 2 }, { $0.bundlePath = nil }] as [(inout AppUsage) -> Void] { var a = good; change(&a); #expect(!may(a)) }
        var other = p; other.uid = 0; #expect(!may(good, nil, [other]))
        var sound = p; sound.path = "/Applications/SoundSource.app/Contents/MacOS/SoundSource"; sound.exec = sound.path; #expect(!may(good, nil, [sound]))
    }
}
