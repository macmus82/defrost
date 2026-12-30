import DefrostCore
import SwiftUI

/// What opens from the menu bar: what's wrong, how to fix it, and what's using the Mac.
struct PanelView: View {
    @Environment(Monitor.self) private var monitor

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
            // Questions and results go above the list: at the bottom they were missed, and it looked as if a button did nothing.
            MessageBar(showsPlan: false).padding(.horizontal, 12).padding(.bottom, monitor.pending == nil && monitor.toast == nil && monitor.trial == nil ? 0 : 10)
            Group {
            if let plan = monitor.plan {
                VStack { PlanCard(items: plan, maxHeight: 440).padding(.horizontal, 12); Spacer(minLength: 0) }.frame(height: 560)
            } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(spacing: 8) { DefrostButton(wide: true); AutoDefrostRow() }.padding(.top, 4)
                    LoginCard()
                    FollowUpCard()
                    if !monitor.issues.isEmpty { VStack(spacing: 8) { ForEach(monitor.issues) { IssueCard(issue: $0) } } }
                    RepeatCard()
                    if !monitor.held.isEmpty { Card { HeldList() } }
                    weighing
                    vitals
                    quickFixes
                    if monitor.issues.isEmpty, !monitor.tips.isEmpty { VStack(alignment: .leading, spacing: 8) { SectionTitle("Ways to lighten the load"); ForEach(monitor.tips) { IssueCard(issue: $0) } } }
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 560)
            }
            }
            .waitsForAnswer(monitor.pending != nil)
            Divider()
            footer.padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 400)
    }

    private var header: some View {
        let s = monitor.worst
        return HStack(spacing: 12) {
            Image(systemName: s.symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(s == .ok ? Color.data : s.color)
                .frame(width: 38, height: 38).background((s == .ok ? Color.data : s.color).opacity(0.15), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(headline).font(.title3.weight(.semibold))
                Text(subline).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        guard let r = monitor.reading, !monitor.live.isEmpty else { return "Taking a first look…" }
        _ = r
        switch monitor.worst {
        case .ok, .tip: return "Running smoothly"
        case .warning: return monitor.issues.count == 1 ? "One thing needs a look" : "\(monitor.issues.count) things need a look"
        case .critical: return "Your Mac is struggling"
        }
    }
    private var subline: String {
        guard let r = monitor.reading, let a = monitor.apps.first(where: { $0.name != "kernel_task" }) else { return "Measuring takes a few seconds" }
        return "Heaviest: \(a.name), \(a.mainCost(cores: r.cores, ramMB: r.ramMB))"
    }

    private var vitals: some View {
        let live = Array(monitor.live.suffix(120)), r = monitor.reading
        return Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Tile("Load", value: r.map { $0.load1 < 10 ? String(format: "%.1f", $0.load1) : "\(Int($0.load1))" }, note: "\(r?.cores ?? 0) cores", values: live.map(\.load1), ceiling: Double((r?.cores ?? 16) * 2), issue: "load", page: .overview)
                Tile("Memory free", value: r.map { "\(Int($0.memFree))%" }, note: r.map { String(format: "%.1f GB swap", $0.swapMB / 1024) } ?? "", values: live.map(\.memFree), ceiling: 100, issue: "memory", page: .apps)
                Tile("Graphics", value: r.map { "\(Int($0.gpu))%" }, note: "GPU", values: live.map(\.gpu), ceiling: 100, issue: nil, page: .displays)
            }
            GridRow {
                Tile("Drawing", value: r.map { "\(Int($0.windowServer))%" }, note: "\(r?.windows ?? 0) windows", values: live.map(\.windowServer), ceiling: 100, issue: "ws", page: .stage)
                Tile("Audio", value: r.map { "\(Int($0.coreaudiod))%" }, note: r?.arkaudiod.map { "helper \(Int($0))%" } ?? "coreaudiod", values: live.map(\.coreaudiod), ceiling: 80, issue: "coreaudiod", page: .audio)
                Tile("Stage switch", value: monitor.recentSwitchMedian.map { "\($0) ms" } ?? "–", note: "typical, last 20", values: monitor.switches.suffix(40).map { Double($0.ms) }, ceiling: 1500, issue: "stage", page: .stage)
            }
        }
    }

    private var quickFixes: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Quick fixes")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(fixes, id: \.self) { QuickFix(fix: $0) }
            }
        }
    }

    /// Rogue Amoeba's helper and SoundSource only exist on some Macs.
    private var fixes: [Fix] {
        let helper = monitor.reading?.arkaudiod != nil
        return (helper ? [.restartArk, .restartAllAudio] : [.restartCoreAudio]) + [.restartWindowManager, .restartDock, .restartScreenshots]
            + (monitor.apps.contains { $0.name == "SoundSource" } ? [.restartSoundSource] : []) + [.calmHeavyJobs]
    }

    private var weighing: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text("Weighing on your Mac").font(.headline); Spacer(); Button("All apps") { monitor.openDashboard?(.apps) }.buttonStyle(.link) }
            if monitor.apps.isEmpty { Text("Measuring takes a few seconds…").font(.callout).foregroundStyle(.secondary) }
            ForEach(monitor.weighing.prefix(6)) { CompactAppRow(app: $0) }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Button { monitor.openDashboard?(.overview) } label: { Label("Dashboard", systemImage: "macwindow") }
            Button { monitor.openDashboard?(.checkup) } label: { Label("Checkup", systemImage: "stethoscope") }
            if Monitor.canMarkLag { Button { monitor.markLag() } label: { Label("Mark lag", systemImage: "flag") }.help("Saves a detailed FreezeWatch snapshot of this exact moment") }
            Spacer()
            Button { monitor.openDashboard?(.settings) } label: { Image(systemName: "gearshape") }.help("Settings").accessibilityLabel("Settings")
            Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit Defrost").accessibilityLabel("Quit Defrost")
        }
        .buttonStyle(.accessoryBar)
    }
}

private struct Tile: View {
    @Environment(Monitor.self) private var monitor
    var title: String, value: String?, note: String, values: [Double], ceiling: Double, issue: String?, page: Page

    init(_ title: String, value: String?, note: String, values: [Double], ceiling: Double, issue: String?, page: Page) {
        self.title = title; self.value = value; self.note = note; self.values = values; self.ceiling = ceiling; self.issue = issue; self.page = page
    }

    var body: some View {
        let hit = monitor.issues.first { $0.id == issue || (issue == "coreaudiod" && ["ark", "overload"].contains($0.id)) }
        Button { monitor.openDashboard?(page) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 3) {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    if let hit { Image(systemName: hit.severity.symbol).font(.system(size: 9)).foregroundStyle(hit.severity.color) }
                }
                Text(value ?? "–").font(.system(size: 19, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Sparkline(values: values, ceiling: ceiling).frame(height: 20).padding(.top, 2)
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(value ?? "unknown"), \(note)")
    }
}

private struct QuickFix: View {
    @Environment(Monitor.self) private var monitor
    @State private var over = false
    var fix: Fix

    var body: some View {
        let i = fix.info, busy = monitor.busy.contains(fix)
        Button { monitor.request(fix) } label: {
            HStack(spacing: 8) {
                Group { if busy { ProgressView().controlSize(.small) } else { Image(systemName: i.symbol).foregroundStyle(Color.data) } }.frame(width: 20)
                Text(i.title).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if i.needsPassword { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Needs your password") }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(Color.primary.opacity(over ? 0.11 : 0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(busy).onHover { over = $0 }
        .help(i.warning ?? "Moves heavy background jobs to low priority. You choose from a list first, and can undo it.")
    }
}
