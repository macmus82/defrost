import CryptoKit
import Foundation

/// Browsers that let other apps list and close their tabs. Firefox and Arc don't, or not in a way that's safe to use.
public enum Browsers {
    public static let safari: Set<String> = ["com.apple.Safari", "com.apple.SafariTechnologyPreview"]
    public static let chromium: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.brave.Browser", "com.microsoft.edgemac", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "ai.perplexity.comet",
    ]
    public static let closed: Set<String> = ["org.mozilla.firefox", "company.thebrowser.Browser"]
    public static func canAsk(_ id: String) -> Bool { safari.contains(id) || chromium.contains(id) }

    /// Lists the tabs of the browser with this process id. Unlike a name, a process id never starts a browser that has just quit.
    public static func listScript(pid: Int32, safari: Bool) -> String {
        """
        const a = Application(\(pid)), out = [];
        for (const id of a.windows.id()) {
          try {
            const w = a.windows.byId(id), urls = w.tabs.url(), names = w.tabs.\(safari ? "name" : "title")(), ids = \(safari ? "urls.map(() => null)" : "w.tabs.id()");
            if (!urls.length || urls.length !== names.length || urls.length !== ids.length) continue;
            out.push({ window: String(id), hidden: \(safari ? "false" : "w.mode() !== 'normal'"), active: \(safari ? "w.currentTab.index()" : "w.activeTabIndex()"),
                       tabs: urls.map((u, i) => ({ id: ids[i] === null ? null : String(ids[i]), url: u || '', title: names[i] || '' })) });
          } catch (e) {}
        }
        JSON.stringify(out)
        """
    }

    /// Closes these tabs. A tab is looked up again right before: it has to show the same page, and must not be the one in view.
    public static func closeScript(pid: Int32, safari: Bool, _ tabs: [BrowserTab]) -> String {
        struct Target: Encodable { var w: String, i: String?, x: Int, u: String }
        // From the last to the first, so that closing one doesn't move the others.
        let list = tabs.sorted { $0.index > $1.index }.map { Target(w: $0.window, i: $0.tab, x: $0.index, u: $0.url) }
        let json = (try? JSONEncoder().encode(list)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        const a = Application(\(pid)), windows = a.windows.id();
        for (const t of \(json)) {
          try {
            const id = windows.find(v => String(v) === t.w); if (id === undefined) continue;
            const w = a.windows.byId(id), urls = w.tabs.url(), now = \(safari ? "w.currentTab.index()" : "w.activeTabIndex()") - 1;
            const at = \(safari ? "urls[t.x - 1] === t.u && t.x - 1 !== now ? t.x - 1 : urls.findIndex((u, k) => u === t.u && k !== now)" : "w.tabs.id().map(String).indexOf(t.i)");
            if (at < 0 || at === now || urls[at] !== t.u) continue;
            w.tabs[at].close();
          } catch (e) {}
        }
        'done'
        """
    }
}

public struct BrowserTab: Identifiable, Hashable, Sendable {
    public var browser: String, window: String
    /// Safari has no ids for tabs.
    public var tab: String?
    /// Counted from 1.
    public var index: Int
    public var url: String, title: String
    public var active: Bool
    public init(browser: String, window: String, tab: String?, index: Int, url: String, title: String, active: Bool) {
        self.browser = browser; self.window = window; self.tab = tab; self.index = index; self.url = url; self.title = title; self.active = active
    }
    public var id: String { "\(browser)|\(window)|\(tab ?? String(index))|\(url)" }
    /// What is written down instead of the address.
    public var key: String { Self.key(browser, url) }
    static func key(_ browser: String, _ url: String) -> String { browser + "|" + SHA256.hash(data: Data(url.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }
    public var host: String { URL(string: url)?.host() ?? (url.hasPrefix("file:") ? "File on this Mac" : url.split(separator: ":").first.map { "\($0) page" } ?? "") }
    /// Internal pages of a browser can't be opened from outside.
    public var canReopen: Bool { ["http", "https", "file"].contains(URL(string: url)?.scheme?.lowercased() ?? "") }

    /// Private windows are left out right here, so nothing else ever sees them.
    public static func parse(_ json: String, browser: String) -> [BrowserTab]? {
        struct W: Decodable { struct T: Decodable { var id: String?; var url: String; var title: String }; var window: String; var hidden: Bool; var active: Int; var tabs: [T] }
        guard let all = try? JSONDecoder().decode([W].self, from: Data(json.utf8)) else { return nil }
        return all.filter { !$0.hidden }.flatMap { w in
            w.tabs.enumerated().filter { !$1.url.isEmpty }.map { i, t in BrowserTab(browser: browser, window: w.window, tab: t.id, index: i + 1, url: t.url, title: t.title, active: i + 1 == w.active) }
        }
    }
}

/// When each page was last the tab in view. Holds fingerprints of addresses and times only.
public struct TabLog: Codable, Sendable, Equatable {
    public var since: Date, saved: Date
    public var last: [String: Date] = [:]
    public init(since: Date) { self.since = since; saved = since }

    public static func resume(_ old: TabLog?, now: Date) -> TabLog {
        guard let old, now.timeIntervalSince(old.saved) < 3600, old.saved <= now else { return TabLog(since: now) }
        return old
    }

    /// `tabs` are all tabs of one browser.
    public mutating func note(_ tabs: [BrowserTab], browser: String, at now: Date) {
        var new: [String: Date] = [:]
        for t in tabs { new[t.key] = max(new[t.key] ?? .distantPast, t.active ? now : last[t.key] ?? now) }
        last = last.filter { !$0.key.hasPrefix(browser + "|") }.merging(new) { _, b in b }
    }

    public func idleDays(_ t: BrowserTab, now: Date) -> Double { t.active ? 0 : last[t.key].map { now.timeIntervalSince($0) / 86400 } ?? 0 }

    public enum Why: Sendable, Equatable { case copy, unused(days: Int) }
    /// Tabs worth closing. The tab in view of each window never is, and one of each page always stays unless it's unused.
    public func spare(_ tabs: [BrowserTab], now: Date) -> [(tab: BrowserTab, why: Why)] {
        var kept: Set<String> = Set(tabs.filter(\.active).map(\.key)), out: [(BrowserTab, Why)] = []
        for t in tabs where !t.active {
            let d = idleDays(t, now: now)
            if d >= UsageLog.idleDays { out.append((t, .unused(days: Int(d)))) }
            else if !kept.insert(t.key).inserted { out.append((t, .copy)) }
        }
        return out
    }
}
