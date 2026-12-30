import DefrostCore
import SwiftUI

extension AppUsage {
    /// Where it comes from, in a few words.
    var origins: String {
        switch kind {
        case .app: "App"
        case .agent: jobs.isEmpty ? "Runs in the background" : "Background job"
        case .macOS: "Part of macOS"
        case .tool: origin.map { "Started from \($0)" } ?? "Command-line program"
        }
    }
    /// The one number that says most about what it costs.
    func mainCost(cores: Int, ramMB: Double) -> String {
        let costs: [(Double, String)] = [
            (allCPU / Double(max(cores, 1) * 100) * 2, "\(Int(allCPU.rounded()))% CPU"), (gpu / 100, "\(Int(gpu.rounded()))% graphics"),
            (realMB / max(ramMB, 1) * 1.5, CulpritEngine.gb(memMB)), (diskMBs / 400, "\(Int(diskMBs)) MB/s disk"),
        ]
        return costs.max { $0.0 < $1.0 }!.1
    }
}

extension Weight {
    var word: String { switch self { case .heavy: "Heavy"; case .medium: "Medium"; case .light: "Light"; case .none: "Tiny" } }
}

struct AppIcon: View {
    var app: AppUsage
    var size: CGFloat = 28
    var body: some View {
        Group {
            if let b = app.bundlePath { Image(nsImage: AppNames.icon(b)).resizable().interpolation(.high) }
            else {
                Image(systemName: app.kind == .macOS ? "gearshape.2.fill" : app.kind == .tool ? "terminal.fill" : "gearshape.fill")
                    .font(.system(size: size * 0.45)).foregroundStyle(.secondary)
                    .frame(width: size - 4, height: size - 4).background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// How much of the Mac an app takes, 0 to 100.
struct ImpactBar: View {
    var impact: Double
    var body: some View {
        GeometryReader { g in
            Capsule().fill(Color.primary.opacity(0.1))
            Capsule().fill(Color.data).frame(width: max(4, g.size.width * min(impact, 100) / 100))
        }
        .frame(height: 5).accessibilityHidden(true)
    }
}

struct Badge: View {
    var text: String
    var color: Color = .data
    init(_ t: String, _ c: Color = .data) { text = t; color = c }
    var body: some View { Text(text).font(.caption2.weight(.semibold)).lineLimit(1).fixedSize().padding(.horizontal, 5).padding(.vertical, 1).background(color.opacity(0.2), in: Capsule()) }
}

/// Everything you can do to an app.
struct AppMenu: View {
    @Environment(Monitor.self) private var monitor
    var app: AppUsage

    var body: some View {
        Menu {
            if monitor.canSlow(app) {
                if monitor.isSlowed(app) { Button("Normal speed") { monitor.unslow(app) } } else { Button("Slow down") { monitor.slow(app) } }
                if app.kind != .tool { Toggle("Slow whenever it isn't in front", isOn: Binding(get: { monitor.settings.calm.contains(app.id) }, set: { monitor.setCalm(app, $0) })) }
                Divider()
                if monitor.canRestart(app) { Button(app.hung ? "Force restart…" : "Restart…") { monitor.request(.restartApp(key: app.id, name: app.name)) } }
                Button("Quit…") { monitor.quit(app, force: false) }
                Button("Force quit…") { monitor.quit(app, force: true) }
                Divider()
            } else {
                Text(app.kind == .macOS ? "Part of macOS, so Defrost leaves it alone" : "Defrost can't change this one")
                Divider()
            }
            if app.kind != .macOS {
                Toggle("Protect from the Defrost button", isOn: Binding(get: { monitor.isProtected(app) }, set: { monitor.setProtected(app, $0) }))
            }
            Toggle("Don't mention it again", isOn: Binding(get: { monitor.settings.ignored.contains(app.id) }, set: { monitor.setIgnored(app, $0) }))
            if !app.jobs.isEmpty { Button("Show its background job") { monitor.openDashboard?(.jobs) } }
            if let b = app.bundlePath { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: b)]) } }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).accessibilityLabel("Actions for \(app.name)")
    }
}

struct Reasons: View {
    var findings: [Finding]
    var body: some View {
        ForEach(findings) { f in
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: f.serious ? "exclamationmark.triangle.fill" : "circle.fill").font(.system(size: f.serious ? 9 : 4)).foregroundStyle(f.serious ? Color.warn : .secondary)
                    .frame(width: 11).accessibilityLabel(f.serious ? "Serious" : "Note")
                Text(f.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One line per app in the panel.
struct CompactAppRow: View {
    @Environment(Monitor.self) private var monitor
    var app: AppUsage

    var body: some View {
        let r = monitor.reading, cores = r?.cores ?? 8, ram = r?.ramMB ?? 16384, why = monitor.findings(for: app)
        HStack(spacing: 9) {
            AppIcon(app: app, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.name).lineLimit(1).truncationMode(.middle)
                    if monitor.isSlowed(app) { Badge("Slowed") }
                }
                Text(why.first?.short ?? app.origins).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(app.mainCost(cores: cores, ramMB: ram)).font(.callout).monospacedDigit().lineLimit(1).fixedSize()
                ImpactBar(impact: app.impact(cores: cores, ramMB: ram)).frame(width: 64)
            }
            AppMenu(app: app)
        }
        .frame(minHeight: 36)
    }
}

/// An app on the Apps page. Opens to show what's behind the numbers.
private struct AppRow: View {
    @Environment(Monitor.self) private var monitor
    var app: AppUsage
    @Binding var open: Set<String>

    var body: some View {
        let r = monitor.reading, cores = r?.cores ?? 8, ram = r?.ramMB ?? 16384, impact = app.impact(cores: cores, ramMB: ram)
        let isOpen = open.contains(app.id), why = monitor.findings(for: app)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { if isOpen { open.remove(app.id) } else { open.insert(app.id) } } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 10)
                        AppIcon(app: app)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(app.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                if app.hung { Badge("Not responding", .bad) }
                                if monitor.isSlowed(app) { Badge("Slowed") }
                                if monitor.isProtected(app) { Image(systemName: "lock.shield").font(.caption).foregroundStyle(.secondary).help("Protected: the Defrost button and automatic defrost skip it").accessibilityLabel("Protected") }
                            }
                            if why.isEmpty { Text(app.origins).font(.callout).foregroundStyle(.secondary).lineLimit(1) } else { Reasons(findings: why) }
                        }
                        Spacer(minLength: 8)
                        Text("\(Int(app.allCPU.rounded()))%").monospacedDigit().frame(width: 54, alignment: .trailing)
                        Text(CulpritEngine.gb(app.memMB)).monospacedDigit().frame(width: 66, alignment: .trailing)
                        Text(app.gpu >= 0.5 ? "\(Int(app.gpu.rounded()))%" : "–").monospacedDigit().foregroundStyle(app.gpu >= 0.5 ? .primary : .secondary).frame(width: 46, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 4) { Text(Weight(impact: impact).word).font(.caption).foregroundStyle(.secondary); ImpactBar(impact: impact) }.frame(width: 70)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(app.name), \(Int(app.allCPU.rounded())) percent CPU, \(CulpritEngine.gb(app.memMB)) memory, \(Weight(impact: impact).word)")
                .accessibilityHint(isOpen ? "Hides details" : "Shows details")
                AppMenu(app: app)
            }
            .padding(.vertical, 7)
            if isOpen { details.padding(.leading, 58).padding(.bottom, 12) }
        }
        .padding(.horizontal, 6)
    }

    private var details: some View {
        let list = app.pids.compactMap { monitor.table[$0] }.sorted { ($0.cpu, $0.memMB) > ($1.cpu, $1.memMB) }
        return VStack(alignment: .leading, spacing: 10) {
            if let t = Explain.text(app.name) { Text(t).fixedSize(horizontal: false, vertical: true) }
            Text(facts).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if monitor.canSlow(app) {
                HStack {
                    if monitor.isSlowed(app) { Button("Normal speed") { monitor.unslow(app) } } else { Button("Slow down") { monitor.slow(app) } }
                    if monitor.canRestart(app) { Button(app.hung ? "Force restart…" : "Restart…") { monitor.request(.restartApp(key: app.id, name: app.name)) } }
                    Button("Quit…") { monitor.quit(app, force: false) }
                }
                .controlSize(.small)
            }
            VStack(spacing: 0) {
                ForEach(list.prefix(12)) { p in ProcessRow(p: p, showMemory: true); Divider().opacity(0.4) }
                if list.count > 12 { Text("and \(list.count - 12) more").font(.callout).foregroundStyle(.secondary).padding(.top, 4).frame(maxWidth: .infinity, alignment: .leading) }
            }
        }
    }

    private var facts: String {
        var f = ["\(app.pids.count) process\(app.pids.count == 1 ? "" : "es")"]
        if app.hiddenCPU >= 1 { f.append("\(Int(app.hiddenCPU))% CPU in short-lived helpers") }
        if app.copies > 1 { f.append("\(app.copies) copies of the app") }
        if app.compressedMB >= 512 { f.append("\(CulpritEngine.gb(app.compressedMB)) of its memory compressed") }
        if app.graphicsMB >= 512 { f.append("about \(CulpritEngine.gb(app.graphicsMB)) of graphics memory") }
        if app.diskMBs >= 0.5 { f.append(String(format: "%.0f MB/s disk", app.diskMBs)) }
        if app.wakeups >= 100 { f.append("\(Int(app.wakeups).formatted()) wake-ups a second") }
        if app.windows > 0 { f.append("\(app.windows) windows, counting hidden ones") }
        if app.intel { f.append("made for Intel Macs") }
        return f.joined(separator: ", ") + "."
    }
}

struct AppsPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var range: Range
    @State private var search = ""
    @State private var system = true
    @State private var open: Set<String>
    @State private var past: (slow: Int, calm: Int, suspects: [Suspect])?

    init(range: Range = .now, open: Set<String> = []) { _range = State(initialValue: range); _open = State(initialValue: open) }

    enum Range: String, CaseIterable, Identifiable { case now = "Now", day = "24 hours", week = "7 days"; var id: String { rawValue }; var seconds: Double { self == .week ? 7 * 86400 : 86400 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("Time", selection: $range) { ForEach(Range.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                TextField("Filter", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 180)
                Toggle("Show macOS", isOn: $system)
                Spacer()
                DefrostButton()
            }
            if range == .now { now } else { lookBack }
        }
        .task(id: range) {
            past = nil
            while !Task.isCancelled, range != .now { past = await monitor.lookBack(range.seconds); try? await Task.sleep(for: .seconds(60)) }
        }
    }

    private func matches(_ n: String) -> Bool { search.isEmpty || n.localizedCaseInsensitiveContains(search) }

    @ViewBuilder private var now: some View {
        if !monitor.held.isEmpty { Card { HeldList() } }
        let list = monitor.weighing.filter { (system || $0.kind != .macOS) && matches($0.name) }.prefix(search.isEmpty ? 40 : 200)
        Text("Every app with all its helpers added up. Impact combines CPU, graphics, memory, disk and wake-ups. 100% CPU is one full core of \(monitor.reading?.cores ?? 0).").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Card(padding: 8) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("App").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 58)
                    Text("CPU").frame(width: 54, alignment: .trailing); Text("Memory").frame(width: 66, alignment: .trailing)
                    Text("GPU").frame(width: 46, alignment: .trailing); Text("Impact").frame(width: 70, alignment: .leading); Color.clear.frame(width: 22, height: 1)
                }
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.bottom, 4)
                Divider()
                if list.isEmpty { Text(monitor.apps.isEmpty ? "Measuring takes a few seconds…" : "No app matches.").foregroundStyle(.secondary).padding(30) }
                ForEach(Array(list)) { a in AppRow(app: a, open: $open); Divider().opacity(0.5) }
            }
        }
    }

    @ViewBuilder private var lookBack: some View {
        if let past {
            let all = past.slow + past.calm, list = past.suspects.filter { matches($0.name) && (system || !isMacOS($0)) }.prefix(40)
            Text(all < 10 ? "There isn't enough history yet. Defrost adds to it every minute."
                 : "The Mac was slow in \(past.slow.formatted()) of \(all.formatted()) recorded minutes. Programs that were much busier in those minutes come first. That's a lead, not proof: some are busy because the Mac is slow.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if all >= 10 {
                Card(padding: 8) {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Text("Program").frame(maxWidth: .infinity, alignment: .leading)
                            Text("CPU when slow").frame(width: 96, alignment: .trailing); Text("CPU otherwise").frame(width: 92, alignment: .trailing)
                            Text("Core hours").frame(width: 74, alignment: .trailing); Text("Most memory").frame(width: 86, alignment: .trailing)
                        }
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.bottom, 4)
                        Divider()
                        ForEach(Array(list)) { s in
                            HStack(spacing: 10) {
                                HStack(spacing: 6) { Text(s.name).lineLimit(1).truncationMode(.middle); if s.standsOut { Badge("Busier when slow", .warn) } }.frame(maxWidth: .infinity, alignment: .leading)
                                    .help(Explain.text(s.name) ?? s.name)
                                Text("\(Int(s.slowCPU.rounded()))%").frame(width: 96, alignment: .trailing); Text("\(Int(s.calmCPU.rounded()))%").foregroundStyle(.secondary).frame(width: 92, alignment: .trailing)
                                Text(s.coreHours < 10 ? String(format: "%.1f", s.coreHours) : Int(s.coreHours).formatted()).frame(width: 74, alignment: .trailing)
                                Text(CulpritEngine.gb(s.peakMemMB)).frame(width: 86, alignment: .trailing)
                            }
                            .monospacedDigit().frame(minHeight: 28).padding(.horizontal, 6)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
        } else { ProgressView("Reading the history…").frame(maxWidth: .infinity, minHeight: 200) }
    }

    private func isMacOS(_ s: Suspect) -> Bool { s.id.hasPrefix("macos:") || s.id.hasPrefix("/System/") }
}

// MARK: The Defrost button and its plan

struct DefrostButton: View {
    @Environment(Monitor.self) private var monitor
    var wide = false
    var body: some View {
        Button { monitor.makePlan() } label: {
            HStack(spacing: 6) {
                if monitor.defrosting { ProgressView().controlSize(.small) } else { Image(systemName: "snowflake") }
                Text(monitor.defrosting ? "Defrosting…" : "Defrost")
            }
            .frame(maxWidth: wide ? .infinity : nil)
        }
        .buttonStyle(.borderedProminent).controlSize(wide ? .large : .regular)
        .disabled(monitor.defrosting || monitor.apps.isEmpty)
        .help("Finds what's stuck or too busy and shows what it would do. Nothing changes until you say so.")
    }
}

/// The switch under the Defrost button, with what it includes in a menu next to it.
struct AutoDefrostRow: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        @Bindable var monitor = monitor
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Defrost automatically")
                Text(monitor.autoStatus).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Menu {
                Section("Defrosting includes") {
                    Toggle("Clear caches", isOn: $monitor.settings.clearCaches)
                    Toggle("Free up memory", isOn: $monitor.settings.clearMemory)
                }
                Button("More options…") { monitor.openDashboard?(.settings) }
            } label: { Text("Options") }.menuStyle(.borderlessButton).fixedSize()
            Toggle("Defrost automatically", isOn: $monitor.settings.autoDefrost).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct PlanCard: View {
    @Environment(Monitor.self) private var monitor
    var items: [PlanItem]
    var maxHeight: CGFloat

    var body: some View {
        let n = items.filter(\.on).count
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Defrost your Mac").font(.headline)
                Text("Tick what should happen. Things that can cost you work start unticked.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(items) { i in
                        Toggle(isOn: Binding(get: { monitor.plan?.first { $0.id == i.id }?.on ?? false }, set: { on in if let k = monitor.plan?.firstIndex(where: { $0.id == i.id }) { monitor.plan?[k].on = on } })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.title).fontWeight(.medium)
                                Text(i.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.leading, 4).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: maxHeight).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { monitor.plan = nil }.keyboardShortcut(.cancelAction)
                Button(n == 0 ? "Nothing ticked" : "Do \(n == 1 ? "this" : "these \(n)")") { monitor.runPlan() }.buttonStyle(.borderedProminent).disabled(n == 0)
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.data.opacity(0.5)))
    }
}

// MARK: Checkup

struct CheckupPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var running = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(monitor.checkedAt.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet").foregroundStyle(.secondary)
                Spacer()
                if running { ProgressView().controlSize(.small) }
                Button("Check again") { Task { await check() } }.disabled(running)
            }
            RepeatCard()
            if !monitor.checkup.isEmpty {
                Card(padding: 8) {
                    VStack(spacing: 0) {
                        ForEach(monitor.checkup) { c in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: c.severity == .ok ? "checkmark.circle.fill" : c.severity.symbol).foregroundStyle(c.severity.color).frame(width: 20).padding(.top, 1)
                                    .accessibilityLabel(c.severity == .ok ? "Fine" : c.severity == .tip ? "Tip" : "Needs attention")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).fontWeight(.medium)
                                    Text(c.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                if !c.fixes.isEmpty { FixButtons(fixes: c.fixes, prominent: false) }
                            }
                            .padding(8)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
            if !monitor.offenders.isEmpty {
                SectionTitle("Reported by macOS", note: "last 7 days")
                Text("macOS writes a report when a program crashes, hangs, or breaks its limits for CPU, disk or wake-ups.").font(.callout).foregroundStyle(.secondary)
                Card(padding: 8) {
                    VStack(spacing: 0) {
                        ForEach(monitor.offenders.prefix(20)) { o in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(o.name).fontWeight(.medium)
                                    Text(o.words.prefix(1).uppercased() + o.words.dropFirst() + ".").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                                    if o.total >= 3, let t = Explain.text(o.name) { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                                }
                                Spacer(minLength: 12)
                                Text(o.last.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary)
                            }
                            .padding(8)
                            Divider().opacity(0.5)
                        }
                    }
                }
                Button("Show the reports in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")) }.controlSize(.small)
            }
        }
        .task { if monitor.checkedAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await check() } }
    }

    private func check() async { running = true; await monitor.runCheckup(); running = false }
}
