import Charts
import DefrostCore
import SwiftUI

struct DashboardView: View {
    @Environment(Monitor.self) private var monitor

    var body: some View {
        @Bindable var monitor = monitor
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { monitor.page }, set: { if let p = $0 { monitor.page = p } })) { p in
                Label(p.rawValue, systemImage: p.symbol).tag(p)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            PageView(page: monitor.page)
                .waitsForAnswer(monitor.pending != nil)
                .safeAreaInset(edge: .top, spacing: 0) { MessageBar().frame(maxWidth: 560).padding(.horizontal, 12).padding(.top, monitor.pending == nil && monitor.toast == nil && monitor.trial == nil && monitor.plan == nil ? 0 : 12) }
                .navigationTitle(monitor.page.rawValue)
        }
    }
}

struct PageView: View {
    var page: Page
    var body: some View {
        ScrollView {
            Group {
                switch page {
                case .overview: OverviewPage()
                case .speed: SpeedPage()
                case .week: WeekPage()
                case .apps: AppsPage()
                case .checkup: CheckupPage()
                case .processes: ProcessesPage()
                case .audio: AudioPage()
                case .stage: StagePage()
                case .displays: DisplaysPage()
                case .timeline: TimelinePage()
                case .jobs: JobsPage()
                case .caches: CachesPage()
                case .tabs: TabsPage()
                case .disk: DiskPage()
                case .settings: SettingsPage()
                }
            }
            .padding(20).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
        }
    }
}

// MARK: Overview

private struct OverviewPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var range = Range.hour
    @State private var past: [Vitals] = []
    @State private var source = ""
    @Environment(\.sampleHistory) private var sample

    enum Range: String, CaseIterable, Identifiable {
        case hour = "1 hour", day = "24 hours", weeks = "14 days"
        var id: String { rawValue }
        var seconds: Double { switch self { case .hour: 3600; case .day: 86400; case .weeks: 14 * 86400 } }
        /// Points are grouped so that a chart never has more than a few hundred.
        var bucket: Double { switch self { case .hour: 60; case .day: 300; case .weeks: 3600 } }
        var gap: Double { switch self { case .hour: 240; case .day: 900; case .weeks: 10800 } }
        var caption: String { switch self { case .hour: "Every minute"; case .day: "Worst minute in every 5"; case .weeks: "Worst minute in every hour" } }
    }

    var body: some View {
        let end = Date(), domain = end.addingTimeInterval(-range.seconds)...end
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                if monitor.issues.isEmpty { Label("No problems right now", systemImage: "snowflake").font(.title3.weight(.semibold)) }
                else { Label { Text(monitor.issues.count == 1 ? "One thing needs a look" : "\(monitor.issues.count) things need a look") } icon: { Image(systemName: monitor.worst.symbol).foregroundStyle(monitor.worst.color) }.font(.title3.weight(.semibold)) }
                Spacer()
                DefrostButton()
            }
            LoginCard()
            FollowUpCard()
            ForEach(monitor.issues) { IssueCard(issue: $0) }
            HStack { Text("Weighing on your Mac").font(.headline); Spacer(); Button("All apps") { monitor.page = .apps }.buttonStyle(.link) }
            Card { VStack(spacing: 4) { ForEach(monitor.weighing.prefix(5)) { CompactAppRow(app: $0) } } }
            HStack {
                Picker("Time range", selection: $range) { ForEach(Range.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text("\(range.caption)\(source)").font(.caption).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                MetricChart(title: "Load", unit: "", points: series(\.load1), limit: 2.5 * Double(monitor.reading?.cores ?? 16), domain: domain, gap: range.gap)
                MetricChart(title: "Screen stalls per minute", unit: "", points: series(\.fences), limit: 4, domain: domain, gap: range.gap)
                MetricChart(title: "Drawing (WindowServer CPU)", unit: "%", points: series(\.windowServer), limit: 100, domain: domain, gap: range.gap)
                MetricChart(title: "Audio (coreaudiod CPU)", unit: "%", points: series(\.coreaudiod), limit: 80, domain: domain, gap: range.gap)
            }
            SpeedTips(limit: 3)
        }
        .task(id: range) {
            while !Task.isCancelled {
                if let sample { past = sample; return }
                let v = await monitor.store.vitals(since: Date().addingTimeInterval(-range.seconds))
                past = v.all; source = v.usedOther ? ". Gaps filled from FreezeWatch's logs" : ""
                try? await Task.sleep(for: .seconds(range == .weeks ? 300 : 60))
            }
        }
    }

    private func series(_ key: KeyPath<Vitals, Double>) -> [ChartPoint] {
        var best: [Int: Double] = [:]
        for v in past { let b = Int(v.date.timeIntervalSince1970 / range.bucket); best[b] = max(best[b] ?? 0, v[keyPath: key]) }
        return best.sorted { $0.key < $1.key }.map { ChartPoint(date: Date(timeIntervalSince1970: (Double($0.key) + 0.5) * range.bucket), value: $0.value) }
    }
}

// MARK: Processes

private struct ProcessesPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var byMemory = false
    @State private var search = ""

    var body: some View {
        let list = monitor.procs.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || ($0.origin ?? "").localizedCaseInsensitiveContains(search) }
        VStack(alignment: .leading, spacing: 14) {
            if !monitor.held.isEmpty { Card { HeldList() } }
            HStack {
                TextField("Filter", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
                Picker("Sort", selection: $byMemory) { Text("CPU").tag(false); Text("Memory").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button { monitor.request(.calmHeavyJobs) } label: { Label("Calm heavy jobs", systemImage: "tortoise") }
            }
            if let r = monitor.reading {
                Text("The 60 busiest processes. About \(Int(r.spawnsPerMinute).formatted()) new ones start each minute. 100% is one full core of \(r.cores).").font(.callout).foregroundStyle(.secondary)
            }
            Card(padding: 8) {
                LazyVStack(spacing: 0) {
                    ForEach(byMemory ? list.sorted { $0.memMB > $1.memMB } : list) { p in ProcessRow(p: p, showMemory: true).padding(.horizontal, 6); Divider().opacity(0.5) }
                }
            }
        }
    }
}

// MARK: Audio

private struct AudioPage: View {
    @Environment(Monitor.self) private var monitor

    var body: some View {
        let a = monitor.audio, virtual = a.devices.filter(\.virtual).count
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) { FixButtons(fixes: [.restartArk, .restartCoreAudio, .restartAllAudio, .restartSoundSource], prominent: false) }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Stat("macOS audio", monitor.reading.map { "\(Int($0.coreaudiod))%" } ?? "–", "coreaudiod CPU, warns at 80%")
                    Stat("Audio helper", monitor.reading?.arkaudiod.map { "\(Int($0))%" } ?? "Not running", "arkaudiod CPU, warns at 50% for 5 min")
                    Stat("Skips", monitor.lastLog.map { $0.complete ? "\($0.overloads)" : "?" } ?? "–", "missed deadlines in the last log check")
                }
            }
            if let apps = monitor.lastLog?.overloadApps, !apps.isEmpty {
                Text("Late in the last check: " + apps.sorted { $0.value > $1.value }.prefix(4).map { "\($0.key) (\($0.value))" }.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary)
            }
            SectionTitle("Devices", note: "\(a.devices.count) devices, \(virtual) virtual. Output: \(a.output)")
            Text("Every program that opens audio is set up on nearly all of these, so each virtual device adds a little work each time.").font(.callout).foregroundStyle(.secondary)
            Card(padding: 8) {
                VStack(spacing: 0) {
                    ForEach(a.devices) { d in
                        HStack {
                            Image(systemName: d.running ? "speaker.wave.2.fill" : "speaker").foregroundStyle(d.running ? Color.data : .secondary).frame(width: 22)
                                .accessibilityLabel(d.running ? "In use" : "Idle")
                            Text(d.name)
                            if d.virtual { Text("virtual").font(.caption).foregroundStyle(.secondary) }
                            Spacer()
                            if d.virtual && d.rate > 96_000 { Button("Set to 48 kHz…") { monitor.request(.setRate48(uid: d.uid, name: d.name)) }.controlSize(.small) }
                            Text("\((d.rate / 1000).formatted(.number.precision(.fractionLength(0...1)))) kHz").monospacedDigit().frame(width: 70, alignment: .trailing)
                        }
                        .frame(minHeight: 26).padding(.horizontal, 6)
                        Divider().opacity(0.5)
                    }
                }
            }
            if !a.players.isEmpty { Text("Playing now: " + a.players.joined(separator: ", ")).font(.callout).foregroundStyle(.secondary) }
            SectionTitle("Installed audio drivers", note: "\(a.drivers.count)")
            Text(a.drivers.map { $0.replacingOccurrences(of: ".driver", with: "") }.joined(separator: ", ")).font(.callout)
            HStack {
                Text("Remove ones you don't use with their own uninstaller.").font(.callout).foregroundStyle(.secondary)
                Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Library/Audio/Plug-Ins/HAL")) }.controlSize(.small)
            }
        }
        .task { await monitor.refreshAudio() }
    }
}

struct Stat: View {
    var title: String, value: String, note: String
    init(_ t: String, _ v: String, _ n: String) { title = t; value = v; note = n }
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline).foregroundStyle(.secondary)
                Text(value).font(.title2.weight(.semibold)).monospacedDigit()
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Stage Manager

private struct StagePage: View {
    @Environment(Monitor.self) private var monitor
    @State private var test = SmoothnessTest()

    var body: some View {
        let week = monitor.switches.filter { $0.date > Date().addingTimeInterval(-7 * 86400) }
        VStack(alignment: .leading, spacing: 16) {
            FixButtons(fixes: [.restartWindowManager, .restartDock], prominent: false)
            Grid(horizontalSpacing: 12) {
                GridRow {
                    Stat("Typical switch", monitor.recentSwitchMedian.map { "\($0) ms" } ?? "–", "median of the last 20")
                    Stat("Slow switches", "\(week.filter { $0.ms >= 800 }.count) of \(week.count)", "800 ms or more, last 7 days")
                    Stat("Windows", "\(monitor.windows.total)", "\(monitor.windows.onScreen) on screen, listed in \(Int(monitor.windows.answerMs)) ms")
                }
            }
            SectionTitle("Each switch", note: "last \(min(week.count, 300))")
            Card {
                if week.count < 2 { Text("Switch between a few stages and they'll show up here within a minute.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120) } else {
                    Chart {
                        ForEach(Array(week.suffix(300).enumerated()), id: \.offset) { _, s in
                            PointMark(x: .value("Time", s.date), y: .value("Milliseconds", s.ms)).foregroundStyle(Color.data.opacity(0.75)).symbolSize(50)
                        }
                        RuleMark(y: .value("Slow", 800)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                            .annotation(position: .top, alignment: .leading, spacing: 2) { Text("slow from 800 ms").font(.caption2).foregroundStyle(.secondary) }
                    }
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { AxisGridLine().foregroundStyle(Color.hairline); AxisValueLabel() } }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { AxisValueLabel() } }
                    .frame(height: 170)
                }
            }
            SectionTitle("Smoothness test")
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Counts frames each display skips for 10 seconds. Start it, then switch stages the way you normally do. Run it before and after a change to see if the change helped.").fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(test.running ? "Testing… \(test.secondsLeft)" : "Start test") { test.start() }.disabled(test.running)
                        if test.running { Text("Switch stages now").foregroundStyle(.secondary) }
                    }
                    ForEach(test.results) { r in
                        HStack {
                            Text(r.name); Spacer()
                            Text("\(r.missed) of \(r.expected) frames skipped (\(String(format: "%.1f", r.percent))%), longest gap \(Int(r.worstMs)) ms").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
            SectionTitle("Windows by app", note: "including hidden ones")
            Card(padding: 8) {
                VStack(spacing: 0) {
                    ForEach(monitor.windows.owners.prefix(12), id: \.name) { o in
                        HStack { Text(o.name); Spacer(); Text("\(o.count)").monospacedDigit() }.frame(minHeight: 24).padding(.horizontal, 6)
                        Divider().opacity(0.5)
                    }
                }
            }
            Text("In your logs, WindowServer used about 28% CPU with 500–599 windows and 54% with 800–899. Closing windows is the surest way to bring it down.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Listens to every display's refresh signal and counts the ones that didn't arrive in time.
@MainActor @Observable
final class SmoothnessTest: NSObject {
    struct Result: Identifiable { var name: String; var expected: Int; var missed: Int; var worstMs: Double; var id: String { name }; var percent: Double { expected > 0 ? Double(missed) / Double(expected) * 100 : 0 } }
    private(set) var running = false
    private(set) var secondsLeft = 0
    private(set) var results: [Result] = []
    @ObservationIgnored private var links: [(name: String, hz: Double, link: CADisplayLink)] = []
    @ObservationIgnored private var stamps: [ObjectIdentifier: [CFTimeInterval]] = [:]

    func start(seconds: Int = 10) {
        guard !running else { return }
        running = true; secondsLeft = seconds; results = []; stamps = [:]
        links = NSScreen.screens.map { s in
            let l = s.displayLink(target: self, selector: #selector(frame(_:)))
            let hz = Double(s.maximumFramesPerSecond)
            l.preferredFrameRateRange = CAFrameRateRange(minimum: Float(hz), maximum: Float(hz), preferred: Float(hz))
            l.add(to: .main, forMode: .common)
            return (s.localizedName, hz, l)
        }
        Task {
            while secondsLeft > 0 { try? await Task.sleep(for: .seconds(1)); secondsLeft -= 1 }
            finish()
        }
    }

    @objc private func frame(_ l: CADisplayLink) { stamps[ObjectIdentifier(l), default: []].append(l.timestamp) }

    private func finish() {
        results = links.map { name, hz, link in
            let t = stamps[ObjectIdentifier(link)] ?? [], period = 1 / hz
            // The first frames after starting are uneven and say nothing about the display.
            let gaps = zip(t.dropFirst(6), t.dropFirst(7)).map { $1 - $0 }
            let missed = gaps.map { max(0, Int(($0 / period).rounded()) - 1) }.reduce(0, +)
            link.invalidate()
            return Result(name: name, expected: gaps.count + missed, missed: missed, worstMs: (gaps.max() ?? 0) * 1000)
        }
        links = []; stamps = [:]; running = false
    }
}

// MARK: Displays

private struct DisplaysPage: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        let total = monitor.displays.map(\.megapixels).reduce(0, +)
        VStack(alignment: .leading, spacing: 16) {
            Text("Your displays draw \(Int(total.rounded())) megapixels for each full redraw. Drawing at 1x needs a quarter of the pixels at the same window sizes, but text looks less smooth. A change undoes itself after 15 seconds unless you keep it.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach(monitor.displays) { d in
                Card {
                    HStack(spacing: 12) {
                        Image(systemName: d.height > d.width ? "rectangle.portrait" : "display").font(.title2).foregroundStyle(Color.data).frame(width: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).fontWeight(.semibold)
                            Text("Looks like \(String(d.width)) × \(String(d.height)), draws \(String(d.pixelWidth)) × \(String(d.pixelHeight)) at \(Int(d.hz.rounded())) Hz").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(String(format: "%.1f", d.megapixels)) MP").monospacedDigit().foregroundStyle(.secondary)
                        if d.sharp { Button("Try 1x") { monitor.setSharp(d, false) }.disabled(!d.canLower || monitor.trial != nil) }
                        else if d.canRaise { Button("Back to 2x") { monitor.setSharp(d, true) }.disabled(monitor.trial != nil) }
                    }
                }
            }
        }
    }
}

// MARK: Timeline

struct TimelinePage: View {
    @Environment(Monitor.self) private var monitor
    @State private var show = Show.all
    @State private var search = ""
    @State private var limit = 200

    enum Show: String, CaseIterable, Identifiable {
        case all = "Everything", problems = "Problems", fixes = "Fixes"
        var id: String { rawValue }
        func has(_ k: TimelineEvent.Kind) -> Bool { switch self { case .all: true; case .problems: k == .problem; case .fixes: k == .action } }
    }
    init(search: String = "") { _search = State(initialValue: search) }

    var body: some View {
        let found = monitor.events.reversed().filter { show.has($0.kind) && History.matches($0.title + " " + $0.detail, search) }, shown = found.prefix(limit)
        let days = Dictionary(grouping: shown) { Calendar.current.startOfDay(for: $0.date) }.sorted { $0.key > $1.key }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Picker("Show", selection: $show) { ForEach(Show.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if Monitor.canMarkLag {
                    Button("Mark lag now") { monitor.markLag() }
                    Button("Open FreezeWatch folder") { NSWorkspace.shared.open(Store.freezeWatch) }
                }
            }
            if !search.isEmpty, !found.isEmpty { Text("\(found.count.formatted()) found, the oldest from \(found.last!.date.formatted(.dateTime.month().day())).").font(.callout).foregroundStyle(.secondary) }
            if shown.isEmpty { Text(monitor.events.isEmpty ? "Nothing yet. Problems, fixes and audio restarts show up here as they happen." : "Nothing matches.").foregroundStyle(.secondary).padding(.vertical, 30) }
            ForEach(days, id: \.key) { day, list in
                Text(day.formatted(.dateTime.weekday(.wide).month().day())).font(.headline)
                Card(padding: 8) {
                    VStack(spacing: 0) {
                        ForEach(list) { e in
                            HStack(alignment: .top, spacing: 10) {
                                Text(e.date.formatted(.dateTime.hour().minute())).monospacedDigit().foregroundStyle(.secondary).frame(width: 66, alignment: .trailing)
                                icon(e.kind).frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) { Text(e.title); if !e.detail.isEmpty { Text(e.detail).font(.callout).foregroundStyle(.secondary) } }
                                Spacer(minLength: 0)
                            }
                            .padding(6)
                            Divider().opacity(0.5)
                        }
                    }
                }
            }
            if found.count > limit { Button("Show \(min(300, found.count - limit)) more") { limit += 300 } }
        }
        .onChange(of: search) { limit = 200 }
    }

    @ViewBuilder private func icon(_ k: TimelineEvent.Kind) -> some View {
        switch k {
        case .problem: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warn).accessibilityLabel("Problem")
        case .cleared: Image(systemName: "checkmark.circle").foregroundStyle(Color.good).accessibilityLabel("Cleared")
        case .action: Image(systemName: "wrench.adjustable").foregroundStyle(Color.data).accessibilityLabel("Fix")
        case .note: Image(systemName: "flag").foregroundStyle(.secondary).accessibilityLabel("Note")
        }
    }
}

// MARK: Your week

private struct WeekPage: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.sampleHistory) private var sample
    @State private var week: WeekSummary?
    @State private var busiest: [Suspect] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let w = week {
                VStack(alignment: .leading, spacing: 2) {
                    Text(w.headline).font(.title2.weight(.semibold))
                    Text("The last 7 days, \(WeekSummary.words(minutes: w.now.minutes)) on record." + (w.comparable ? " The 7 days before had \(WeekSummary.words(minutes: w.before.minutes))." : " It takes two weeks with 10 hours each to compare them.")).font(.callout).foregroundStyle(.secondary)
                }
                Card(padding: 8) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                        GridRow { Text(""); Text("This week").gridColumnAlignment(.trailing); Text("Week before").gridColumnAlignment(.trailing); Text("") }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 4)
                        row("Screen stalls", "\(w.now.stalls)", "\(w.before.stalls)", w, w.stalls, w.comparable ? "\(rate(w.now)) per 10 hours, was \(rate(w.before))" : "\(rate(w.now)) per 10 hours")
                        row("Overloaded", WeekSummary.words(minutes: w.now.overloaded), WeekSummary.words(minutes: w.before.overloaded), w, w.overload, "More waiting than the Mac could do")
                        row("Audio working too hard", WeekSummary.words(minutes: w.now.audio), WeekSummary.words(minutes: w.before.audio), w, w.audio, "coreaudiod at 80% or more")
                        row("Typical stage switch", w.now.typicalSwitch.map { "\($0) ms" } ?? "–", w.before.typicalSwitch.map { "\($0) ms" } ?? "–", w, w.stage, "Stage Manager")
                    }.padding(.horizontal, 8)
                }
                if !busiest.isEmpty {
                    SectionTitle("Worked the hardest", note: "hours of one core")
                    Card(padding: 8) {
                        VStack(spacing: 0) {
                            ForEach(busiest) { s in
                                HStack { Text(s.name).lineLimit(1); Spacer(); Text(s.coreHours < 10 ? String(format: "%.1f h", s.coreHours) : "\(Int(s.coreHours)) h").monospacedDigit().foregroundStyle(.secondary) }.padding(8)
                                if s.id != busiest.last?.id { Divider().opacity(0.5) }
                            }
                        }
                    }
                }
                Text(happened).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                RepeatCard()
            } else { ProgressView("Adding up your week…").frame(maxWidth: .infinity, minHeight: 200) }
        }
        .task {
            if let sample {
                week = WeekSummary(sample, switches: monitor.switches, cores: 16, at: Date())
                busiest = [("Photo Studio", 31.0), ("Web Browser", 14), ("Cleaner", 8.4)].map { Suspect(id: $0.0, name: $0.0, slowCPU: 0, calmCPU: 0, coreHours: $0.1, peakMemMB: 0, minutes: 0, standsOut: false) }
                return
            }
            week = await monitor.week()
            busiest = Array(await monitor.lookBack(7 * 86400).suspects.filter { !$0.id.hasPrefix("macos:") && !$0.id.hasPrefix("/System/") && $0.coreHours >= 0.1 }.sorted { $0.coreHours > $1.coreHours }.prefix(5))
        }
    }

    private func rate(_ s: WeekSummary.Side) -> String { String(format: "%.1f", s.stallsPer10h) }

    @ViewBuilder private func row(_ title: String, _ now: String, _ before: String, _ w: WeekSummary, _ c: WeekSummary.Change, _ note: String) -> some View {
        Divider().opacity(0.5)
        GridRow {
            VStack(alignment: .leading, spacing: 1) { Text(title); Text(note).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
            Text(now).fontWeight(.semibold).monospacedDigit()
            Text(w.before.minutes == 0 ? "–" : before).monospacedDigit().foregroundStyle(.secondary)
            Group {
                switch c {
                case .better: Label("Better", systemImage: "arrow.down.right").foregroundStyle(Color.good)
                case .worse: Label("Worse", systemImage: "arrow.up.right").foregroundStyle(Color.warn)
                case .same: Text("Same").foregroundStyle(.secondary)
                case .unknown: Text("")
                }
            }.font(.callout).frame(width: 80, alignment: .leading)
        }.padding(.vertical, 7)
    }

    private var happened: String {
        let since = Date().addingTimeInterval(-7 * 86400), week = monitor.events.filter { $0.date > since }
        let fixes = week.filter { $0.kind == .action }.count, helped = week.filter { $0.kind == .note && $0.title.hasPrefix("Better since then") }.count
        return "Fixes and changes in the timeline this week: \(fixes)." + (helped > 0 ? " Measured as an improvement afterwards: \(helped)." : "")
    }
}

extension EnvironmentValues {
    /// Made-up history for the pictures.
    @Entry var sampleHistory: [Vitals]?
}

// MARK: Background jobs

private struct JobsPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var search = ""

    var body: some View {
        let all = monitor.jobs.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) }
        // What's running or failing is what you came to look at.
        let mine = all.filter { !$0.system && ($0.running || $0.failing) } + all.filter { !$0.system && !$0.running && !$0.failing }, system = all.filter(\.system)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Filter", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
                Spacer()
                Text("\(monitor.jobs.filter(\.running).count) running, \(monitor.jobs.filter(\.failing).count) ended with an error").foregroundStyle(.secondary)
            }
            Text("Programs that start by themselves, apart from macOS's own. Turning one off keeps it off after a restart. Nothing is deleted, so you can turn it back on here.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !mine.isEmpty { SectionTitle("Yours", note: "\(mine.filter(\.on).count) of \(mine.count) on"); list(mine) }
            if !system.isEmpty {
                SectionTitle("For the whole Mac", note: "\(system.count)")
                HStack {
                    Text("These need an administrator, so change them in System Settings or with the app's own uninstaller.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Open Login Items settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!) }.controlSize(.small)
                }
                list(system)
            }
        }
        .task { await monitor.refreshJobs() }
    }

    private func list(_ jobs: [Actions.JobState]) -> some View {
        Card(padding: 8) {
            LazyVStack(spacing: 0) {
                ForEach(jobs) { j in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) { Text(j.name).fontWeight(.medium).lineLimit(1); if j.failing { Badge("Ended with error \(j.lastExit ?? 0)", .warn) } }
                            Text(j.about).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                            Text(j.id).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                        Spacer(minLength: 8)
                        Text(status(j)).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        if !j.system { Toggle(j.name, isOn: Binding(get: { j.on }, set: { monitor.setJob(j, on: $0) })).labelsHidden().toggleStyle(.switch).controlSize(.small) }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 6)
                    Divider().opacity(0.5)
                }
            }
        }
    }

    private func status(_ j: Actions.JobState) -> String {
        if j.system { return "" }
        guard j.on else { return "Off" }
        guard let p = j.pid.flatMap({ monitor.table[$0] }) else { return j.running ? "Running" : "Waiting" }
        return "\(Int((p.cpu + p.hiddenCPU).rounded()))%, \(CulpritEngine.gb(p.memMB))"
    }
}

// MARK: Settings

private struct SettingsPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var loginError: String?
    @Environment(\.cachesAreSample) private var sample

    var body: some View {
        @Bindable var monitor = monitor
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { monitor.opensAtLogin }, set: { let r = monitor.setLogin($0); loginError = r.ok ? nil : r.message; if r.ok, !$0 { monitor.settings.loginDeclined = true } }))
                if let loginError { Text(loginError).font(.callout).foregroundStyle(Color.bad) }
                Toggle("Show a summary once a week", isOn: $monitor.settings.weekly)
                Toggle("Show an alert when a problem lasts or gets serious", isOn: $monitor.settings.notify)
                Toggle("Show the load next to the menu bar icon", isOn: $monitor.settings.showLoad)
                Toggle("Open the panel with ⌃⌥⌘D", isOn: $monitor.settings.hotkey)
            }
            Section {
                Toggle(isOn: $monitor.settings.autoDefrost) { Text("Defrost automatically"); Text(monitor.autoStatus) }
                Group {
                    Toggle("Slow heavy background jobs when the Mac is overloaded, hot or about to be", isOn: $monitor.settings.autoCalm)
                    Toggle("Restart the audio helper when it's stuck for 5 minutes", isOn: $monitor.settings.autoRestartArk)
                }.disabled(!monitor.settings.autoDefrost)
                Toggle("Do nothing automatically during quiet hours", isOn: $monitor.settings.quiet.on)
                if monitor.settings.quiet.on {
                    DatePicker("From", selection: clock(\.from), displayedComponents: .hourAndMinute)
                    DatePicker("To", selection: clock(\.to), displayedComponents: .hourAndMinute)
                    Toggle("Only on weekdays", isOn: $monitor.settings.quiet.weekdaysOnly)
                    if let zone = monitor.settings.quiet.zone { Text("Times are in the \(zone) time zone.").font(.callout).foregroundStyle(.secondary) }
                }
            } header: { Text("Automatic defrost") } footer: {
                note("Each rule acts at most once every 30 minutes and is noted in the timeline. Slowed jobs go back to normal when the overload ends. Protected apps are never touched automatically. Changes here start to count after 2 minutes.")
            }
            Section {
                Toggle(isOn: $monitor.settings.clearCaches) {
                    Text("Also clear caches")
                    Text("Adds them to the Defrost button's plan. Automatic defrost clears them at most once a day, when the Mac is calm. Caches in use, unknown folders and AI models are left alone.")
                }
                if monitor.settings.clearCaches {
                    Picker(selection: $monitor.settings.cacheLimitGB) { ForEach(Array(Set([5, 10, 20, 50, monitor.settings.cacheLimitGB])).sorted(), id: \.self) { Text("\($0) GB").tag($0) } } label: {
                        Text("Automatically once this much can go")
                        Text(monitor.cachesAt == nil ? "Not measured yet." : "\(CulpritEngine.gb(monitor.routineCaches.map(\.mb).reduce(0, +))) could go now. A nearly full disk doesn't wait for this limit.")
                    }
                }
                Toggle(isOn: $monitor.settings.clearMemory) {
                    Text("Also free up memory")
                    Text("When memory is tight, automatic defrost restarts background helpers that hold a lot of it. The Defrost button also offers to clear file copies from memory, which needs your password each time.")
                }
            } header: { Text("What defrosting includes") }
            Section {
                if let s = monitor.screenshots {
                    Toggle(isOn: Binding(get: { s.instant }, set: { monitor.setInstantScreenshots($0) })) {
                        Text("Save screenshots right away")
                        Text("macOS normally waits about 5 seconds, while a preview shows in the corner. Without the preview you can't drag or mark up a screenshot from there.")
                    }
                    LabeledContent {
                        if s.verdict == .fine { Button("Show") { NSWorkspace.shared.open(URL(fileURLWithPath: s.folder)) } } else { Button("Save to Pictures instead") { monitor.saveScreenshotsToPictures() } }
                    } label: {
                        Text("Saved in \((s.folder as NSString).abbreviatingWithTildeInPath)")
                        Text(s.verdict.words)
                    }
                } else { Text("Checking…").foregroundStyle(.secondary) }
                LabeledContent {
                    Button("Restart…") { monitor.request(.restartScreenshots) }.disabled(monitor.busy.contains(.restartScreenshots))
                } label: {
                    Text("Restart screenshots")
                    Text("For when they are stuck or don't start.")
                }
            } header: { Text("Screenshots") } footer: { note("These are macOS's own settings, the same as in the Options menu of the screenshot tools (⇧⌘5).") }
            Section {
                AppList(names: monitor.settings.protected.sorted().map { ($0, $0) }, empty: "No app is protected.", verb: "Remove") { monitor.settings.protected.remove($0) }
            } header: { Text("Protected apps") } footer: { note("The Defrost button and automatic defrost leave these alone. Add one from its menu on the Apps page.") }
            if !monitor.settings.calm.isEmpty {
                Section("Slow whenever they aren't in front") {
                    AppList(names: monitor.settings.calm.map { ($0, monitor.appName($0)) }.sorted { $0.1 < $1.1 }, empty: "", verb: "Stop") { monitor.settings.calm.remove($0); monitor.followCalmRules() }
                }
            }
            if !monitor.settings.ignored.isEmpty {
                Section("Apps you don't want to hear about") {
                    AppList(names: monitor.settings.ignored.map { ($0, monitor.appName($0)) }.sorted { $0.1 < $1.1 }, empty: "", verb: "Mention again") { monitor.settings.ignored.remove($0) }
                }
            }
            Section("Defrost itself") {
                LabeledContent("CPU used by Defrost", value: monitor.ownCPU > 0 ? String(format: "%.1f%% of one core", monitor.ownCPU) : "Measuring…")
                if !monitor.settings.hiddenTips.isEmpty { Button("Show hidden tips again") { monitor.settings.hiddenTips = [] } }
                if monitor.settings.settled.values.contains(where: { $0 > Date() }) { Button("Ask again about apps I left alone") { monitor.settings.settled = monitor.settings.settled.filter { $0.value <= Date() } } }
                Button("Open Defrost's data folder") { NSWorkspace.shared.open(Store.folder) }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
        .task { if !sample { monitor.refreshLogin(); await monitor.refreshScreenshots() } }
    }

    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }

    /// Quiet hours are stored as minutes after midnight; the picker wants a date.
    private func clock(_ key: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        Binding {
            let m = monitor.settings.quiet[keyPath: key]
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            monitor.settings.quiet[keyPath: key] = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }
    }

}

private struct AppList: View {
    var names: [(id: String, name: String)]
    var empty: String, verb: String
    var remove: (String) -> Void
    var body: some View {
        if names.isEmpty { Text(empty).foregroundStyle(.secondary) }
        ForEach(names, id: \.id) { n in LabeledContent(n.name) { Button(verb) { remove(n.id) }.controlSize(.small) } }
    }
}
