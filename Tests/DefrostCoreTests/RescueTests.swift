import Foundation
import Testing
@testable import DefrostCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let day = 86400.0
private func tab(_ i: Int, _ url: String, active: Bool = false, window: String = "1") -> BrowserTab { BrowserTab(browser: "com.google.Chrome", window: window, tab: "\(window)\(i)", index: i, url: url, title: url, active: active) }

@Suite struct TabTests {
    @Test func readsAListAndLeavesOutPrivateWindows() throws {
        let j = #"[{"window":"7","hidden":false,"active":2,"tabs":[{"id":"70","url":"https://a.example/x","title":"A"},{"id":null,"url":"https://b.example","title":""},{"id":"72","url":"","title":"Empty"}]},{"window":"8","hidden":true,"active":1,"tabs":[{"id":"80","url":"https://secret.example","title":"S"}]}]"#
        let t = try #require(BrowserTab.parse(j, browser: "b"))
        #expect(t.map(\.url) == ["https://a.example/x", "https://b.example"])
        #expect(t.map(\.active) == [false, true] && t[0].host == "a.example" && t[1].index == 2)
        #expect(BrowserTab.parse("nonsense", browser: "b") == nil)
    }
    @Test func findsCopiesButKeepsOne() {
        var l = TabLog(since: now)
        let t = [tab(1, "https://a"), tab(2, "https://a", active: true), tab(3, "https://b"), tab(4, "https://b"), tab(5, "https://c")]
        l.note(t, browser: "com.google.Chrome", at: now)
        // The one in view is kept even though it comes second.
        #expect(l.spare(t, now: now).map(\.tab.index) == [1, 4])
        #expect(l.spare(t, now: now).allSatisfy { $0.why == .copy })
    }
    @Test func findsUnusedTabsButNeverTheOneInView() {
        var l = TabLog(since: now)
        let t = [tab(1, "https://a"), tab(2, "https://b", active: true), tab(3, "https://c")]
        l.note(t, browser: "com.google.Chrome", at: now)
        #expect(l.spare(t, now: now.addingTimeInterval(2.9 * day)).isEmpty)
        // Tab 3 was looked at in between.
        l.note([tab(1, "https://a"), tab(2, "https://b"), tab(3, "https://c", active: true)], browser: "com.google.Chrome", at: now.addingTimeInterval(day))
        let late = l.spare(t, now: now.addingTimeInterval(3.5 * day))
        #expect(late.map(\.tab.index) == [1] && late[0].why == .unused(days: 3))
    }
    @Test func onlyFingerprintsAreWrittenDown() throws {
        var l = TabLog(since: now)
        l.note([tab(1, "https://private.example/token=1")], browser: "com.google.Chrome", at: now)
        let s = String(decoding: try JSONEncoder().encode(l), as: UTF8.self)
        #expect(!s.contains("private") && !s.contains("token") && l.last.count == 1)
        // Another browser's tabs stay; closed ones are forgotten.
        l.note([], browser: "com.brave.Browser", at: now); #expect(l.last.count == 1)
        l.note([], browser: "com.google.Chrome", at: now); #expect(l.last.isEmpty)
    }
    @Test func startsAgainAfterABreak() {
        var l = TabLog(since: now.addingTimeInterval(-9 * day)); l.saved = now.addingTimeInterval(-1800)
        #expect(TabLog.resume(l, now: now).since == l.since)
        l.saved = now.addingTimeInterval(-7200); #expect(TabLog.resume(l, now: now).since == now)
        #expect(TabLog.resume(nil, now: now).last.isEmpty)
    }
    @Test func addressesCantBreakOutOfTheScript() {
        let s = Browsers.closeScript(pid: 5, safari: false, [tab(1, #"https://a/"];evil();["\"#), tab(9, "https://b")])
        #expect(s.contains(#"\"];evil();[\"\\"#))
        #expect(s.range(of: "/b")!.lowerBound < s.range(of: "evil")!.lowerBound)   // from the last to the first
    }
    @Test func onlyWebPagesAndFilesCanBeReopened() { #expect(tab(1, "https://a").canReopen && !tab(1, "chrome://settings").canReopen && !tab(1, "javascript:x()").canReopen) }
}

@Suite struct DiskRescueTests {
    private func kind(_ p: String, _ mb: Double, _ days: Double) -> DiskKind? { DiskRescue.kind("/Users/me/" + p, mb: mb, used: now.addingTimeInterval(-days * day), home: "/Users/me", now: now) }
    @Test func sortsWhatItFinds() {
        #expect(kind("Downloads/App.dmg", 80, 20) == .installer)
        #expect(kind("Downloads/App.dmg", 80, 3) == nil)
        #expect(kind("Downloads/App.DMG", 900, 3) == .recent)
        #expect(kind("Archive/App.dmg", 80, 400) == nil)       // kept on purpose
        #expect(kind("Archive/App.dmg", 800, 400) == .big)
        #expect(kind("Movies/trip.mov", 3000, 200) == .big && kind("Movies/trip.mov", 3000, 20) == .recent && kind("Movies/clip.mov", 90, 900) == nil)
        #expect(DiskRescue.candidate("/a/x.pkg", mb: 6) && !DiskRescue.candidate("/a/x.mov", mb: 6))
    }
    @Test func onlyInstallersStartTicked() { for k in DiskKind.allCases { #expect(DiskRescue.startsTicked(DiskFind(path: "/x", kind: k, mb: 1, used: now, changed: now)) == (k == .installer)) } }
    @Test func staysOutOfPlacesThatArentYours() {
        #expect(DiskRescue.skips(folder: "Library", depth: 1) && !DiskRescue.skips(folder: "Library", depth: 2) && DiskRescue.skips(folder: ".git", depth: 3) && DiskRescue.skips(folder: "node_modules", depth: 4) && DiskRescue.skips(folder: "Media.localized", depth: 3) && !DiskRescue.skips(folder: "Movies", depth: 1))
        func ok(_ p: String, _ k: DiskKind = .big) -> Bool { Policy.canTrash(p, kind: k, home: "/Users/me", appFolders: ["/Applications", "/Users/me/Applications"]) }
        #expect(ok("/Users/me/Movies/a.mov") && ok("/Users/me/a.mov") && ok("/Applications/Old.app", .app))
        for p in ["/Users/me", "/Users/me/", "/Users/me/Library/x", "/Users/me/.ssh/id", "/Users/me/Movies/../Library/x", "/Users/me/a/.git/pack", "/Users/you/a.mov", "/System/x", "Movies/a.mov", "/Users/me//a"] { #expect(!ok(p), "\(p)") }
        for p in ["/Applications", "/Applications/Defrost.app", "/System/Applications/Mail.app", "/Applications/Suite/Tool.app", "/Applications/notes.txt"] { #expect(!ok(p, .app), "\(p)") }
    }
    @Test func knowsSyncedFolders() { #expect(DiskRescue.syncs("/Users/me/Dropbox (Work)/a", home: "/Users/me") == "Dropbox" && DiskRescue.syncs("/Users/me/Movies/Dropbox", home: "/Users/me") == nil) }
    @Test func seesAFillingDisk() throws {
        func s(_ days: Int, _ free: (Double) -> Double) -> [CacheSample] { (0...(days * 4)).map { let d = Double($0) / 4 - Double(days); return CacheSample(date: now.addingTimeInterval(d * day), mb: 0, items: [:], freeGB: free(d)) } }
        #expect(abs(try #require(DiskForecast.daysLeft(s(7) { 65 - 5 * $0 }, now: now)) - 10) < 0.5)
        #expect(DiskForecast.daysLeft(s(7) { _ in 65 }, now: now) == nil)
        #expect(DiskForecast.daysLeft(s(2) { 65 - 5 * $0 }, now: now) == nil)            // too short
        #expect(DiskForecast.daysLeft(s(7) { $0 < -1 ? 100 : 40 }, now: now) == nil)      // one big download
        #expect(DiskForecast.daysLeft(s(7) { 65 + 5 * $0 }, now: now) == nil)            // getting emptier
        #expect(DiskForecast.daysLeft([CacheSample(date: now, mb: 1, items: [:])], now: now) == nil)
    }
    @Test func oldSamplesStillRead() throws { #expect(try JSONDecoder().decode(CacheSample.self, from: Data(#"{"date":1,"mb":2,"items":{}}"#.utf8)).freeGB == nil) }
}
