import AppKit
import Charts
import DefrostCore
import SwiftUI

extension Color {
    init(light: UInt32, dark: UInt32) {
        func c(_ h: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1) }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
    /// The one data color. Every chart here has a single series, so nothing needs a second hue.
    static let data = Color(light: 0x257DE0, dark: 0x338CED)
    static let good = Color(light: 0x008A17, dark: 0x0AAC23)
    static let warn = Color(light: 0xB86200, dark: 0xF2A33A)
    static let bad = Color(light: 0xCC2F30, dark: 0xFF6B6B)
    static let card = Color.primary.opacity(0.055)
    static let hairline = Color.primary.opacity(0.1)
}

extension Severity {
    var color: Color {
        switch self { case .ok: .good; case .tip: .data; case .warning: .warn; case .critical: .bad }
    }
    var symbol: String {
        switch self { case .ok: "snowflake"; case .tip: "lightbulb"; case .warning: "exclamationmark.triangle.fill"; case .critical: "flame.fill" }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct SectionTitle: View {
    var text: String
    var note: String?
    init(_ t: String, note: String? = nil) { text = t; self.note = note }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.headline)
            Spacer()
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct Sparkline: View {
    var values: [Double]
    var floor: Double = 0
    /// The value that fills the full height, unless the data goes above it.
    var ceiling: Double
    var color: Color = .data

    var body: some View {
        Canvas { ctx, size in
            guard values.count > 1 else { return }
            let top = max(ceiling, values.max() ?? 0), span = max(top - floor, 0.0001)
            let pts = values.enumerated().map { i, v in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: 1 + (size.height - 2) * (1 - CGFloat((v - floor) / span)))
            }
            var line = Path(); line.addLines(pts)
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height)); area.addLine(to: CGPoint(x: 0, y: size.height)); area.closeSubpath()
            ctx.fill(area, with: .color(color.opacity(0.12)))
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

/// Buttons for an issue's fixes. The first one is the suggested one.
struct FixButtons: View {
    @Environment(Monitor.self) private var monitor
    var fixes: [Fix]
    var prominent = true

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(fixes.enumerated()), id: \.element) { i, fix in
                let first = i == 0 && prominent && !fix.info.opensPage
                Group {
                    if first { Button { monitor.request(fix) } label: { label(fix) }.buttonStyle(.borderedProminent) }
                    else { Button { monitor.request(fix) } label: { label(fix) }.buttonStyle(.bordered) }
                }
                .controlSize(.small).disabled(monitor.busy.contains(fix))
            }
        }
    }

    private func label(_ fix: Fix) -> some View {
        HStack(spacing: 4) {
            if monitor.busy.contains(fix) { ProgressView().controlSize(.mini) }
            Text(fix.info.title)
            if fix.info.needsPassword { Image(systemName: "lock.fill").imageScale(.small).accessibilityLabel("Needs your password") }
        }
    }
}

struct IssueCard: View {
    @Environment(Monitor.self) private var monitor
    var issue: Issue

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: issue.severity.symbol).foregroundStyle(issue.severity.color).font(.system(size: 14, weight: .semibold)).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(issue.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Text(issue.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                FixButtons(fixes: issue.fixes, prominent: issue.severity >= .warning).padding(.top, 5)
            }
            Spacer(minLength: 0)
            if issue.severity == .tip {
                Button { monitor.hideTip(issue.id) } label: { Image(systemName: "xmark").imageScale(.small) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide this tip").accessibilityLabel("Hide this tip")
            }
        }
        .padding(12)
        .background(issue.severity.color.opacity(issue.severity >= .warning ? 0.13 : 0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// One row of the process list, with everything you can do to it.
struct ProcessRow: View {
    @Environment(Monitor.self) private var monitor
    var p: ProcInfo
    var showMemory = false

    var body: some View {
        let h = monitor.isHeld(p.pid), mine = monitor.canTouch(p)
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(p.name).lineLimit(1).truncationMode(.middle)
                    if let h { Text(h.paused ? "Paused" : "Slowed").font(.caption2.weight(.semibold)).padding(.horizontal, 5).padding(.vertical, 1).background(Color.data.opacity(0.2), in: Capsule()) }
                }
                if let o = p.origin { Text("from \(o)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if showMemory { Text(CulpritEngine.gb(p.memMB)).monospacedDigit().foregroundStyle(.secondary).frame(width: 74, alignment: .trailing) }
            Text("\(Int(p.cpu.rounded()))%").monospacedDigit().frame(width: 48, alignment: .trailing)
            Menu {
                if mine {
                    if h?.slowed == true { Button("Normal speed") { monitor.request(.normal, p) } } else { Button("Slow down") { monitor.request(.slow, p) } }
                    if h?.paused == true { Button("Resume") { monitor.request(.resume, p) } } else { Button("Pause…") { monitor.request(.pause, p) } }
                    Divider()
                    Button("Quit…") { monitor.request(.quit, p) }
                    Button("Force quit…") { monitor.request(.forceQuit, p) }
                    Divider()
                } else {
                    Text(p.uid == getuid() ? "Defrost leaves this one alone" : "Belongs to macOS")
                }
                Button("Copy process ID \(String(p.pid))") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(p.pid), forType: .string) }
                if let e = p.exec { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: e)]) } }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).accessibilityLabel("Actions for \(p.name)")
        }
        .frame(minHeight: 26)
    }
}

/// Jobs Defrost slowed or paused, each with its undo. Helpers of one app share a line.
struct HeldList: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        let groups = Dictionary(grouping: monitor.held) { h in "\(h.app ?? h.name)|\(h.paused)|\(h.app == nil ? h.pid : 0)" }.sorted { $0.key < $1.key }
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Slowed or paused").font(.subheadline.weight(.semibold))
                Spacer()
                if monitor.held.count > 1 { Button("Undo all") { monitor.release(monitor.held) }.controlSize(.small) }
            }
            ForEach(groups, id: \.key) { _, list in
                let h = list[0]
                HStack {
                    Image(systemName: h.paused ? "pause.circle" : "tortoise").foregroundStyle(.secondary)
                    Text(h.app ?? h.name).lineLimit(1)
                    Text((h.paused ? "paused" : "slowed") + (list.count > 1 ? ", \(list.count) processes" : "")).foregroundStyle(.secondary)
                    Spacer()
                    Button("Undo") { monitor.release(list) }.controlSize(.small)
                }
            }
        }
    }
}

/// Asks once whether Defrost should come back after a restart.
struct LoginCard: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        if monitor.asksAboutLogin {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Open Defrost when you log in?").fontWeight(.semibold)
                    Text("Otherwise nothing is watched after a restart, until you open it yourself.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open at login") { monitor.request(.openAtLogin) }.buttonStyle(.borderedProminent)
                        Button("No thanks") { monitor.settings.loginDeclined = true }
                    }.controlSize(.small)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Says whether the last fix changed anything.
/// An app that keeps being the problem, with fixes that last. One at a time, so it stays a suggestion.
struct RepeatCard: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        if let o = monitor.repeaters.first {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(o.name) keeps coming back").fontWeight(.semibold)
                    Text(o.text + " Fix it for good?").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(monitor.lastingFixes(o).enumerated()), id: \.element) { i, fix in
                            let label = Text(i == 0 ? "Keep it slow in the background" : fix.info.title + (fix.info.warning == nil ? "" : "…"))
                            if i == 0 { Button { monitor.request(fix) } label: { label }.buttonStyle(.borderedProminent) } else { Button { monitor.request(fix) } label: { label } }
                        }
                        Button("Leave it alone") { monitor.leaveAlone(o) }
                    }.controlSize(.small)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct FollowUpCard: View {
    @Environment(Monitor.self) private var monitor
    var body: some View {
        if let f = monitor.lastFix, Date().timeIntervalSince(f.date) < 1800 {
            Card {
                HStack(alignment: .top, spacing: 10) {
                    Group {
                        switch f.verdict {
                        case nil: ProgressView().controlSize(.small)
                        case .better: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.good)
                        case .same: Image(systemName: "equal.circle").foregroundStyle(.secondary)
                        case .worse: Image(systemName: "arrow.up.circle.fill").foregroundStyle(Color.warn)
                        }
                    }.frame(width: 18).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.headline).fontWeight(.semibold)
                        Text("\(f.fix): \(f.text)").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    if f.verdict != nil { Button { monitor.lastFix = nil } label: { Image(systemName: "xmark").imageScale(.small) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss") }
                }
            }
        }
    }
}

extension View {
    /// Dims what's behind an open question, so the question is what you see.
    func waitsForAnswer(_ waiting: Bool) -> some View { opacity(waiting ? 0.35 : 1).disabled(waiting) }
}

/// The question, the result of the last action, or the display countdown. Sits at the top of both windows.
struct MessageBar: View {
    @Environment(Monitor.self) private var monitor
    /// The panel shows the plan in place of its list instead, because it has no room to spare.
    var showsPlan = true

    var body: some View {
        VStack(spacing: 8) {
            if showsPlan, let plan = monitor.plan { PlanCard(items: plan, maxHeight: 340) }
            if let t = monitor.trial {
                bar(.data, "display", "Keep this setting for \(t.name)?", "It goes back by itself in \(t.secondsLeft) seconds.") {
                    Button("Go back") { monitor.endTrial(keep: false) }
                    Button("Keep") { monitor.endTrial(keep: true) }.buttonStyle(.borderedProminent)
                }
            }
            if let p = monitor.pending {
                bar(p.destructive ? .bad : .data, "questionmark.circle.fill", p.title, p.message) {
                    Button("Cancel") { monitor.pending = nil }.keyboardShortcut(.cancelAction)
                    Button(p.button) { monitor.pending = nil; p.run() }.buttonStyle(.borderedProminent).tint(p.destructive ? .bad : nil)
                }
            } else if let t = monitor.toast {
                HStack(spacing: 8) {
                    Image(systemName: t.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(t.ok ? Color.good : .bad)
                    Text(t.message).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { monitor.toast = nil } label: { Image(systemName: "xmark").imageScale(.small) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
                }
                .padding(10).background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .task(id: t.id) { try? await Task.sleep(for: .seconds(t.ok ? 6 : 15)); if !Task.isCancelled, monitor.toast?.id == t.id { monitor.toast = nil } }
            }
        }
    }

    private func bar<B: View>(_ tint: Color, _ symbol: String, _ title: String, _ message: String, @ViewBuilder buttons: () -> B) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(.semibold)
                    Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack { Spacer(); buttons() }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.5)))
    }
}

struct ChartPoint: Identifiable { var date: Date; var value: Double; var id: Date { date } }

/// One measure over time, with its warning limit as a dashed line and a readout under the pointer.
struct MetricChart: View {
    var title: String
    var unit: String
    var points: [ChartPoint]
    var limit: Double?
    var domain: ClosedRange<Date>
    /// A longer silence than this is drawn as a gap.
    var gap: Double
    @State private var picked: Date?

    private var hit: ChartPoint? {
        guard let picked else { return nil }
        return points.min { abs($0.date.timeIntervalSince(picked)) < abs($1.date.timeIntervalSince(picked)) }
    }
    private func text(_ v: Double) -> String { (v < 10 && v != v.rounded() ? String(format: "%.1f", v) : Int(v.rounded()).formatted()) + unit }

    /// Splits the line where data is missing, so a gap looks like a gap.
    private var segments: [(Int, ChartPoint)] {
        var n = 0, last: Date?
        return points.map { p in
            if let l = last, p.date.timeIntervalSince(l) > gap { n += 1 }
            last = p.date
            return (n, p)
        }
    }

    var body: some View {
        let long = domain.upperBound.timeIntervalSince(domain.lowerBound) > 100_000
        let peak = points.map(\.value).max() ?? 0
        // The limit is shown when the data gets anywhere near it, or when there's no data to flatten.
        let shownLimit = limit.flatMap { peak == 0 || $0 <= peak * 2 ? $0 : nil }
        let top = max(peak * 1.1, (shownLimit ?? 0) * 1.25, 1)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer()
                    if let hit {
                        Text(hit.date.formatted(long ? .dateTime.month().day().hour().minute() : .dateTime.hour().minute())).font(.caption).foregroundStyle(.secondary)
                        Text(text(hit.value)).font(.subheadline.weight(.semibold)).monospacedDigit()
                    } else if let l = points.last { Text(text(l.value)).font(.subheadline.weight(.semibold)).monospacedDigit() }
                }
                if points.count < 2 {
                    Text("Collecting data…").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 110)
                } else {
                    Chart {
                        ForEach(segments, id: \.1.id) { n, p in
                            AreaMark(x: .value("Time", p.date), y: .value(title, p.value), series: .value("Part", n)).foregroundStyle(Color.data.opacity(0.1))
                            LineMark(x: .value("Time", p.date), y: .value(title, p.value), series: .value("Part", n)).foregroundStyle(Color.data)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        }
                        if let limit = shownLimit {
                            RuleMark(y: .value("Limit", limit)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                                .annotation(position: .top, alignment: .leading, spacing: 2) { Text("warns at \(text(limit))").font(.caption2).foregroundStyle(.secondary) }
                        }
                        if let hit {
                            RuleMark(x: .value("Time", hit.date)).foregroundStyle(Color.hairline)
                            PointMark(x: .value("Time", hit.date), y: .value(title, hit.value)).foregroundStyle(Color.data).symbolSize(64)
                        }
                    }
                    .chartXScale(domain: domain).chartYScale(domain: 0...top)
                    .chartXSelection(value: $picked)
                    .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { AxisGridLine().foregroundStyle(Color.hairline); AxisValueLabel() } }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { AxisValueLabel(format: long ? .dateTime.month().day() : .dateTime.hour().minute()) } }
                    .frame(height: 110)
                }
            }
        }
    }
}
