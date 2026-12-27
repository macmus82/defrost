import DefrostCore
import SwiftUI

struct CachesPage: View {
    @Environment(Monitor.self) private var monitor
    /// The pictures of made-up data must not be replaced by the real thing.
    @Environment(\.cachesAreSample) private var sample

    var body: some View {
        let growth = monitor.cacheGrowth, picked = monitor.pickedCaches
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(monitor.cachesAt == nil ? "Measuring…" : CulpritEngine.gb(monitor.cacheTotal)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                if let r = monitor.reading, let free = r.diskFreeGB { Text("in caches, \(Int(free)) of \(Int(r.diskTotalGB)) GB free on the disk").foregroundStyle(.secondary) }
                Spacer()
                if monitor.measuringCaches { ProgressView().controlSize(.small) }
                Button("Measure again") { Task { await monitor.measureCaches() } }.disabled(monitor.measuringCaches || monitor.clearing != nil)
            }
            Text("Caches are copies that apps keep to save time. Clearing them frees disk space, and they grow back as you use the apps. It helps when the disk is nearly full; otherwise the Mac doesn't get faster.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button { monitor.requestClearCaches() } label: {
                    Text(monitor.clearing.map { "Clearing \($0)…" } ?? (picked.isEmpty ? "Clear" : "Clear \(CulpritEngine.gb(picked.map(\.mb).reduce(0, +)))…"))
                }.buttonStyle(.borderedProminent).disabled(picked.isEmpty || monitor.clearing != nil || monitor.measuringCaches)
                Button("Tick none") { monitor.cachePicks = [] }.disabled(monitor.cachePicks.isEmpty)
                Spacer()
                if let at = monitor.cachesAt { Text("Measured at \(at.formatted(date: .omitted, time: .shortened)), and every 6 hours").font(.callout).foregroundStyle(.secondary) }
            }
            if monitor.cacheSamples.count > 1, let first = monitor.cacheSamples.first {
                MetricChart(title: "Total size", unit: " GB", points: monitor.cacheSamples.map { ChartPoint(date: $0.date, value: $0.mb / 1024) }, limit: nil, domain: first.date...max(Date(), first.date.addingTimeInterval(3600)), gap: 3 * 86400)
            }
            section(.app, "Apps", "Quit an app to clear its cache.", growth)
            section(.developer, "Developer tools", nil, growth)
            section(.unsure, "Unknown", "Nothing here is ticked for you.", growth)
            Text("macOS's own caches aren't counted here. It looks after those itself.").font(.callout).foregroundStyle(.secondary)
        }
        .task {
            guard !sample else { return }
            if monitor.cachesAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true { await monitor.measureCaches() }
            // Rows free up by themselves when you quit an app.
            while !Task.isCancelled { await monitor.recheckCaches(); try? await Task.sleep(for: .seconds(10)) }
        }
    }

    @ViewBuilder private func section(_ kind: CacheKind, _ title: String, _ note: String?, _ growth: (since: Date, mb: [String: Double])?) -> some View {
        let all = monitor.caches.filter { $0.kind == kind }, list = all.filter { $0.mb >= 10 }, small = all.count - list.count
        if !all.isEmpty {
            SectionTitle(title, note: CulpritEngine.gb(all.map(\.mb).reduce(0, +)))
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
            Card(padding: 8) {
                LazyVStack(spacing: 0) {
                    ForEach(list) { i in
                        CacheRow(item: i, growth: growth?.mb[i.id], since: growth?.since)
                        if i.id != list.last?.id || small > 0 { Divider().opacity(0.5) }
                    }
                    if small > 0 { Text("\(small) more under 10 MB").font(.callout).foregroundStyle(.secondary).padding(6).frame(maxWidth: .infinity, alignment: .leading) }
                }
            }
        }
    }
}

private struct CacheRow: View {
    @Environment(Monitor.self) private var monitor
    var item: CacheItem
    var growth: Double?
    var since: Date?

    var body: some View {
        HStack(spacing: 10) {
            if item.kind != .macOS {
                Toggle("Clear \(item.name)", isOn: Binding(get: { item.canClear && monitor.cachePicks.contains(item.id) }, set: { if $0 { monitor.cachePicks.insert(item.id) } else { monitor.cachePicks.remove(item.id) } }))
                    .labelsHidden().toggleStyle(.checkbox).disabled(!item.canClear || monitor.clearing != nil)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if !item.usedBy.isEmpty { Badge("In use", .data) }
                }
                if !item.usedBy.isEmpty { detail("Used by \(item.usedBy.prefix(3).joined(separator: ", "))\(item.usedBy.count > 3 ? " and \(item.usedBy.count - 3) more" : "").") }
                else if let n = item.note { detail(n) }
            }
            Spacer(minLength: 8)
            if let growth, let since, abs(growth) >= 50 {
                Text("\(growth > 0 ? "+" : "−")\(CulpritEngine.gb(abs(growth)))").font(.callout).monospacedDigit().foregroundStyle(.secondary).help("Change since \(since.formatted(date: .abbreviated, time: .shortened))")
            }
            Text(CulpritEngine.gb(item.mb)).monospacedDigit().frame(width: 74, alignment: .trailing)
            Menu {
                Toggle("Only clear by hand", isOn: Binding(get: { !item.routine || monitor.settings.keepCaches.contains(item.id) }, set: { monitor.setKeepCache(item, $0) })).disabled(!item.routine)
                Divider()
                ForEach(item.paths.prefix(12), id: \.self) { p in Button("Show \((p as NSString).abbreviatingWithTildeInPath)") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).accessibilityLabel("Options for \(item.name)")
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
    }

    private func detail(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

extension EnvironmentValues { @Entry var cachesAreSample = false }
