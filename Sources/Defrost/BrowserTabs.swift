import AppKit
import DefrostCore
import SwiftUI

/// Asks a running browser for its tabs with AppleScript. macOS asks you first, once for each browser.
enum TabReader {
    enum Answer: Sendable { case tabs([BrowserTab]), denied, failed }

    static func list(_ pid: Int32, _ browser: String) async -> Answer {
        // The first time, this waits for your answer to the question from macOS.
        let r = await Shell.run("/usr/bin/osascript", ["-l", "JavaScript", "-"], timeout: 120, input: Browsers.listScript(pid: pid, safari: Browsers.safari.contains(browser)))
        if r.err.contains("-1743") { return .denied }
        guard r.ok, let t = BrowserTab.parse(r.out, browser: browser) else { return .failed }
        return .tabs(t)
    }

    /// The script goes in through a pipe, because other programs can read the arguments of a command, and addresses can hold secrets.
    static func close(_ tabs: [BrowserTab], _ pid: Int32, _ browser: String) async {
        _ = await Shell.run("/usr/bin/osascript", ["-l", "JavaScript", "-"], timeout: 60, input: Browsers.closeScript(pid: pid, safari: Browsers.safari.contains(browser), tabs))
    }
}

struct BrowserState: Identifiable {
    enum Status { case ok, denied, failed, unsupported }
    var id: String, name: String
    var status: Status
    var tabs: [BrowserTab] = []
    var asked = Date.distantPast
}

struct SpareTab: Identifiable {
    var tab: BrowserTab, why: TabLog.Why
    var id: String { tab.id }
}

extension Monitor {
    var spareTabs: [SpareTab] { let now = Date(); return browsers.flatMap { b in tabLog.spare(b.tabs, now: now).map { SpareTab(tab: $0.tab, why: $0.why) } } }

    func watchTabs(_ on: Bool) {
        settings.watchTabs = on
        if on { tabLog = TabLog(since: Date()); Task { await refreshTabs(all: true) } }
        else { browsers = []; tabPicks = []; knownSpares = []; tabLog = TabLog(since: Date()); store.forgetTabs(); refreshSpeed() }
    }

    /// The browser in front is asked every minute, the others every 10, because asking costs something too.
    func refreshTabs(all: Bool = false) async {
        guard settings.watchTabs, !askingTabs else { return }
        askingTabs = true; defer { askingTabs = false }
        let running = NSWorkspace.shared.runningApplications.filter { a in a.bundleIdentifier.map { Browsers.canAsk($0) || Browsers.closed.contains($0) } ?? false }
        var out: [BrowserState] = []
        for a in running where !out.contains(where: { $0.id == a.bundleIdentifier }) {
            let id = a.bundleIdentifier!, name = a.localizedName ?? id
            guard Browsers.canAsk(id) else { out.append(BrowserState(id: id, name: name, status: .unsupported)); continue }
            var s = browsers.first { $0.id == id } ?? BrowserState(id: id, name: name, status: .ok)
            if all || a.isActive || Date().timeIntervalSince(s.asked) >= 600 {
                switch await TabReader.list(a.processIdentifier, id) {
                case .tabs(let t): s.status = .ok; s.tabs = t; tabLog.note(t, browser: id, at: Date())
                case .denied: s.status = .denied; s.tabs = []
                case .failed: s.status = .failed; s.tabs = []
                }
                s.asked = Date()
            }
            out.append(s)
        }
        guard settings.watchTabs else { return }   // switched off while waiting
        browsers = out.sorted { $0.name < $1.name }
        // New ones start ticked. What you unticked stays that way.
        let spare = Set(spareTabs.map(\.id))
        tabPicks = tabPicks.intersection(spare).union(spare.subtracting(knownSpares)); knownSpares = spare
        tabLog.saved = Date()
        store.saveTabs(tabLog)
        refreshSpeed()
    }

    func requestCloseTabs() {
        let list = spareTabs.filter { tabPicks.contains($0.id) }.map(\.tab)
        guard !list.isEmpty, !closingTabs else { return }
        let lost = list.filter { !$0.canReopen }.count
        pending = Pending(title: "Close \(list.count) tab\(list.count == 1 ? "" : "s")?", message: "Something you typed into a page and didn't send is lost. You can open the pages again from here until Defrost quits." + (lost > 0 ? " That doesn't work for \(lost) of the browser's own pages." : ""), button: "Close") { [weak self] in
            Task { await self?.closeTabs(list) }
        }
    }

    func closeTabs(_ list: [BrowserTab]) async {
        closingTabs = true; defer { closingTabs = false }
        var gone: [BrowserTab] = []
        for (id, tabs) in Dictionary(grouping: list, by: \.browser) {
            guard let pid = tabPID(id), case .tabs(let before) = await TabReader.list(pid, id) else { continue }
            await TabReader.close(tabs, pid, id)
            try? await Task.sleep(for: .seconds(1))
            guard case .tabs(let after) = await TabReader.list(pid, id) else { continue }
            // Counted by what is really gone.
            for (key, same) in Dictionary(grouping: tabs, by: { $0.window + "|" + $0.url }) {
                func count(_ l: [BrowserTab]) -> Int { l.filter { $0.window + "|" + $0.url == key }.count }
                gone += same.prefix(max(0, count(before) - count(after)))
            }
        }
        closedTabs = Array((gone + closedTabs).prefix(200))
        await refreshTabs(all: true)
        finish("Close browser tabs", ActionResult(ok: gone.count == list.count, message: gone.count == list.count ? "Closed \(gone.count) tab\(gone.count == 1 ? "" : "s")." : "Closed \(gone.count) of \(list.count). The others had changed, or the page asked whether to leave."))
    }

    private func tabPID(_ browser: String) -> Int32? { tabTestPID ?? NSRunningApplication.runningApplications(withBundleIdentifier: browser).first?.processIdentifier }

    func reopen(_ tabs: [BrowserTab]) {
        for (id, list) in Dictionary(grouping: tabs.filter(\.canReopen), by: \.browser) {
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { continue }
            let c = NSWorkspace.OpenConfiguration(); c.activates = false
            NSWorkspace.shared.open(list.compactMap { URL(string: $0.url) }, withApplicationAt: app, configuration: c)
        }
        let back = Set(tabs.map(\.id)); closedTabs.removeAll { back.contains($0.id) }
    }
}

struct TabsPage: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.cachesAreSample) private var sample
    var body: some View {
        let spare = monitor.spareTabs, picked = spare.filter { monitor.tabPicks.contains($0.id) }.count, total = monitor.browsers.map(\.tabs.count).reduce(0, +)
        VStack(alignment: .leading, spacing: 12) {
            if !monitor.settings.watchTabs {
                Text("Find tabs you can close").font(.title2.weight(.semibold))
                Text("Every open tab can hold memory and keep working in the background. Defrost can find the ones that are open twice, and the ones you haven't looked at for 3 days. You choose which to close.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text("macOS will ask whether Defrost may control each browser. Addresses never leave this Mac and aren't written down, only a fingerprint of each and when you last saw it. Private windows are left out where the browser says which they are; Safari doesn't.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Look at my tabs") { monitor.watchTabs(true) }.buttonStyle(.borderedProminent)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(spare.isEmpty ? "No tabs to close right now" : "\(spare.count) of \(total) tabs could go").font(.title2.weight(.semibold))
                    Spacer()
                    if monitor.askingTabs { ProgressView().controlSize(.small) }
                    Button("Look again") { Task { await monitor.refreshTabs(all: true) } }.disabled(monitor.askingTabs)
                }
                if !spare.isEmpty {
                    HStack {
                        Button(monitor.closingTabs ? "Closing…" : picked == 0 ? "Close" : "Close \(picked) tab\(picked == 1 ? "" : "s")…") { monitor.requestCloseTabs() }.buttonStyle(.borderedProminent).disabled(picked == 0 || monitor.closingTabs)
                        Button("Tick none") { monitor.tabPicks = [] }.disabled(picked == 0)
                    }
                }
                ForEach(monitor.browsers) { b in
                    let mine = spare.filter { $0.tab.browser == b.id }
                    SectionTitle(b.name, note: b.status == .ok ? "\(b.tabs.count) tab\(b.tabs.count == 1 ? "" : "s")" : nil)
                    switch b.status {
                    case .denied:
                        HStack { note("macOS doesn't let Defrost talk to \(b.name)."); Button("Open Automation settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!) }.controlSize(.small) }
                    case .failed: note("\(b.name) didn't answer. Defrost tries again in a few minutes.")
                    case .unsupported: note("\(b.name) doesn't let other apps see its tabs safely.")
                    case .ok where mine.isEmpty: note("Nothing to close.")
                    case .ok: Card(padding: 8) { LazyVStack(spacing: 0) { ForEach(mine) { s in row(s); if s.id != mine.last?.id { Divider().opacity(0.5) } } } }
                    }
                }
                if monitor.browsers.isEmpty { note(monitor.askingTabs ? "Asking your browsers…" : "No browser is open.") }
                if !monitor.closedTabs.isEmpty {
                    SectionTitle("Closed from here", note: "until Defrost quits")
                    Card(padding: 8) {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(monitor.closedTabs.enumerated()), id: \.offset) { _, t in
                                HStack { Text(t.title.isEmpty ? t.host : t.title).lineLimit(1); Spacer(minLength: 8); if t.canReopen { Button("Open again") { monitor.reopen([t]) }.controlSize(.small) } }.padding(6)
                            }
                        }
                    }
                }
                let days = Date().timeIntervalSince(monitor.tabLog.since) / 86400
                note((days < UsageLog.idleDays ? "Unused tabs show up after 3 days of watching. \(days < 1 ? "It began today." : "\(Int(days)) of 3 days done.") " : "") + "The tab in view is never closed. A tab you only glance at for less than a minute can count as unused. Pinned tabs can't be told apart.")
                Button("Stop looking at my tabs") { monitor.watchTabs(false) }.controlSize(.small)
            }
        }
        .task { if !sample, monitor.settings.watchTabs { await monitor.refreshTabs(all: true) } }
    }
    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func row(_ s: SpareTab) -> some View {
        HStack(spacing: 10) {
            Toggle("Close \(s.tab.title)", isOn: Binding(get: { monitor.tabPicks.contains(s.id) }, set: { if $0 { monitor.tabPicks.insert(s.id) } else { monitor.tabPicks.remove(s.id) } })).labelsHidden().toggleStyle(.checkbox)
            VStack(alignment: .leading, spacing: 1) { Text(s.tab.title.isEmpty ? s.tab.url : s.tab.title).lineLimit(1); Text(s.tab.host).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 8)
            Text(why(s.why)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }.padding(6)
    }
    private func why(_ w: TabLog.Why) -> String { switch w { case .copy: "Open twice"; case .unused(let d): "Unused for \(d) days" } }
}
