import AppKit
import CoreServices
import DefrostCore
import SwiftUI
import UniformTypeIdentifiers

/// Looks for things that could go to the Trash. Runs only when you ask, because macOS then wants your permission for each folder.
enum DiskScan {
    struct Place: Identifiable, Sendable { var name: String, path: String, mb: Double, note: String; var id: String { path } }
    struct Result: Sendable { var finds: [DiskFind] = [], refused: [String] = [], places: [Place] = [], stopped = false }
    static let appFolders = ["/Applications", NSHomeDirectory() + "/Applications"]

    static func run(home: String, apps: [String], busy: [String], now: Date = Date(), step: @escaping @Sendable (String) -> Void) async -> Result {
        let t = Task.detached(priority: .utility) { () -> Result in
            var r = Result()
            files(home, now, &r, step)
            if !Task.isCancelled { step("your apps"); for f in apps { r.finds += oldApps(f, busy, now) } }
            if !Task.isCancelled { r.places = places(home, step) }
            r.stopped = Task.isCancelled
            r.finds.sort { ($0.mb, $1.path) > ($1.mb, $0.path) }
            return r
        }
        return await withTaskCancellationHandler { await t.value } onCancel: { t.cancel() }
    }

    private static func walk(_ root: String, _ each: (UnsafeMutablePointer<FTS>, UnsafeMutablePointer<FTSENT>) -> Void) {
        guard let c = strdup(root) else { return }; defer { free(c) }
        var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
        // Never follows links and never leaves the disk.
        guard let f = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(f) }
        while let e = fts_read(f) { if Task.isCancelled { return }; each(f, e) }
    }
    private static func path(_ e: UnsafeMutablePointer<FTSENT>) -> String { String(cString: e.pointee.fts_path) }
    private static func mb(_ s: stat) -> Double { Double(s.st_blocks) * 512 / 1_048_576 }
    private static func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1e9) }

    private static func files(_ home: String, _ now: Date, _ r: inout Result, _ step: (String) -> Void) {
        var packages: [String: Bool] = [:], out: [DiskFind] = [], refused: [String] = []
        func isPackage(_ name: String) -> Bool {
            let e = (name as NSString).pathExtension.lowercased()
            guard !e.isEmpty else { return false }
            if let p = packages[e] { return p }
            let p = ["photoslibrary", "sparsebundle", "utm", "pvm", "vmwarevm", "lrdata", "xcodeproj"].contains(e) || UTType(filenameExtension: e, conformingTo: .directory)?.conforms(to: .package) == true
            packages[e] = p; return p
        }
        walk(home) { f, e in
            let depth = Int(e.pointee.fts_level)
            switch Int32(e.pointee.fts_info) {
            case FTS_D where depth > 0:
                let name = (path(e) as NSString).lastPathComponent
                // A library, a virtual machine or a project file looks like one file to you, so nothing is picked out of it.
                if DiskRescue.skips(folder: name, depth: depth) || isPackage(name) { fts_set(f, e, FTS_SKIP) } else if depth == 1 { step(name) }
            case FTS_DNR where depth > 0: if depth == 1 { refused.append((path(e) as NSString).lastPathComponent) }
            case FTS_F:
                guard let s = e.pointee.fts_statp?.pointee else { return }
                let m = mb(s); guard m >= 5 else { return }
                let p = path(e); guard DiskRescue.candidate(p, mb: m), !(p as NSString).lastPathComponent.hasPrefix(".") else { return }
                let u = URL(fileURLWithPath: p), v = try? u.resourceValues(forKeys: [.addedToDirectoryDateKey, .isUbiquitousItemKey])
                let used = [date(s.st_atimespec), date(s.st_mtimespec), date(s.st_birthtimespec), v?.addedToDirectoryDate, opened(p)].compactMap { $0 }.max()!
                guard let k = DiskRescue.kind(p, mb: m, used: used, home: home, now: now) else { return }
                let service = v?.isUbiquitousItem == true ? "iCloud" : DiskRescue.syncs(p, home: home)
                out.append(DiskFind(path: p, kind: k, mb: m, used: used, note: service.map { "In \($0), so it goes from your other devices too." }, changed: date(s.st_mtimespec)))
            default: break
            }
        }
        r.finds += out; r.refused = refused
    }

    private static func opened(_ p: String) -> Date? { MDItemCreate(nil, p as CFString).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) as? Date } }

    private static func oldApps(_ folder: String, _ busy: [String], _ now: Date) -> [DiskFind] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") && !$0.hasPrefix(".") }.compactMap { n in
            let p = folder + "/" + n; var s = stat()
            // An app nobody ever opened may do its work without being opened, so only a known last time counts.
            guard lstat(p, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, !busy.contains(where: { $0.hasPrefix(p + "/") }), let last = opened(p), let id = Bundle(path: p)?.bundleIdentifier, !id.hasPrefix("com.apple.") else { return nil }
            let added = (try? URL(fileURLWithPath: p).resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate, used = max(last, added ?? last)
            guard now.timeIntervalSince(used) >= DiskRescue.appDays * 86400 else { return nil }
            let extra = ["Contents/PlugIns", "Contents/Extensions", "Contents/Library/SystemExtensions", "Contents/Library/LoginItems"].contains { FileManager.default.fileExists(atPath: p + "/" + $0) }
            return DiskFind(path: p, kind: .app, mb: size(p), used: used, note: extra ? "Has extensions or helpers you may use without opening it." : nil, changed: date(s.st_mtimespec))
        }
    }

    static func size(_ p: String) -> Double { var t = 0.0; walk(p) { _, e in if Int32(e.pointee.fts_info) == FTS_F, let s = e.pointee.fts_statp?.pointee { t += mb(s) } }; return t }

    /// Places that often grow large and have their own way to be cleaned up. Defrost only shows them.
    private static func places(_ home: String, _ step: (String) -> Void) -> [Place] {
        [("Trash", ".Trash", "Empty it in the Finder."),
         ("iPhone and iPad backups", "Library/Application Support/MobileSync/Backup", "Delete old ones in the Finder, with the device connected, under Manage Backups."),
         ("Simulators", "Library/Developer/CoreSimulator/Devices", "Remove old ones in Xcode, under Devices and Simulators."),
         ("Xcode archives", "Library/Developer/Xcode/Archives", "Delete old ones in Xcode, under Organizer. Keep those of apps you've released."),
         ("Files for connected iPhones", "Library/Developer/Xcode/iOS DeviceSupport", "Xcode makes them again when you connect the device.")]
            .compactMap { n, p, note in
                let full = home + "/" + p
                guard !Task.isCancelled, (try? FileManager.default.contentsOfDirectory(atPath: full))?.isEmpty == false else { return nil }
                step(n); let m = size(full)
                return m >= 500 ? Place(name: n, path: full, mb: m, note: note) : nil
            }.sorted { $0.mb > $1.mb }
    }

    /// Whether it's still what was found, and allowed to go.
    static func same(_ f: DiskFind, home: String, apps: [String]) -> Bool {
        var s = stat()
        guard Policy.canTrash(f.path, kind: f.kind, home: home, appFolders: apps), lstat(f.path, &s) == 0, s.st_mode & S_IFMT == (f.kind == .app ? S_IFDIR : S_IFREG) else { return false }
        return abs(date(s.st_mtimespec).timeIntervalSince(f.changed)) < 0.001
    }
}

struct Trashed: Identifiable { var find: DiskFind, now: URL; var id: String { find.path } }

extension Monitor {
    var diskPicked: [DiskFind] { diskScan?.finds.filter { diskPicks.contains($0.id) } ?? [] }

    func scanDisk() {
        guard diskTask == nil else { return }
        diskStep = "your files"
        let home = diskHome, folders = diskApps, busy = table.values.compactMap(\.exec)
        diskTask = Task {
            var r = await DiskScan.run(home: home, apps: folders, busy: busy) { s in Task { @MainActor in if self.diskTask != nil { self.diskStep = s } } }
            diskTask = nil; diskStep = nil
            guard !r.stopped else { return }
            r.finds.removeAll { $0.kind == .app && settings.protected.contains($0.name) }
            diskScan = r; diskAt = Date(); diskPicks = Set(r.finds.filter(DiskRescue.startsTicked).map(\.id))
        }
    }

    func requestTrash() {
        let list = diskPicked
        guard !list.isEmpty, !trashing else { return }
        let synced = list.filter { $0.note?.hasPrefix("In ") == true }.count
        pending = Pending(title: "Move \(list.count) thing\(list.count == 1 ? "" : "s") to the Trash?", message: "\(CulpritEngine.gb(list.map(\.mb).reduce(0, +))) in all. Nothing is deleted yet: the space is free once you empty the Trash." + (synced > 0 ? " \(synced) of them go from your other devices too." : ""), button: "Move to Trash") { [weak self] in Task { await self?.trash(list) } }
    }

    func trash(_ list: [DiskFind]) async {
        trashing = true; defer { trashing = false }
        var done = 0, mb = 0.0, why = ""
        for f in list {
            if f.kind == .app, NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == f.path }) { why = "\(f.name) is open."; continue }
            let home = diskHome, folders = diskApps
            guard await Task.detached(operation: { DiskScan.same(f, home: home, apps: folders) }).value else { why = "\(f.name) has changed since."; continue }
            do {
                let new = try await NSWorkspace.shared.recycle([URL(fileURLWithPath: f.path)])
                guard !FileManager.default.fileExists(atPath: f.path) else { why = "\(f.name) is still there."; continue }
                if let to = new.values.first { trashed.insert(Trashed(find: f, now: to), at: 0) }
                done += 1; mb += f.mb; diskScan?.finds.removeAll { $0.id == f.id }; diskPicks.remove(f.id)
            } catch { why = "\(f.name): \(error.localizedDescription)" }
        }
        finish("Move to the Trash", ActionResult(ok: done == list.count, message: (done == list.count ? "Moved \(done) thing\(done == 1 ? "" : "s") to the Trash. Empty it to get \(CulpritEngine.gb(mb)) back." : "Moved \(done) of \(list.count). \(why)")))
    }

    func putBack(_ t: Trashed) {
        do {
            // Never over something that is there now.
            try FileManager.default.moveItem(at: t.now, to: URL(fileURLWithPath: t.find.path))
            trashed.removeAll { $0.id == t.id }; diskScan?.finds.append(t.find)
            finish("Put back", ActionResult(ok: true, message: "\(t.find.name) is back where it was."))
        } catch { finish("Put back", ActionResult(ok: false, message: "Couldn't put \(t.find.name) back. Open the Trash, right-click it and choose Put Back.")) }
    }

    func openTrash() { NSWorkspace.shared.open(URL(fileURLWithPath: NSHomeDirectory() + "/.Trash")) }
}

struct DiskPage: View {
    @Environment(Monitor.self) private var monitor
    @State private var showRecent = false
    var body: some View {
        let picked = monitor.diskPicked, mb = picked.map(\.mb).reduce(0, +)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                if let r = monitor.reading, let free = r.diskFreeGB { Text("\(Int(free)) GB free").font(.system(size: 28, weight: .semibold)).monospacedDigit(); Text("of \(Int(r.diskTotalGB)) GB").foregroundStyle(.secondary) }
                Spacer()
                if monitor.diskStep != nil { ProgressView().controlSize(.small); Button("Stop") { monitor.diskTask?.cancel() } }
                else { Button(monitor.diskScan == nil ? "Find space" : "Look again") { monitor.scanDisk() } }
            }
            if let d = monitor.diskDays, d <= 30 { note("At the pace of the last two weeks, the disk is nearly full in about \(max(1, Int(d.rounded()))) day\(Int(d.rounded()) <= 1 ? "" : "s").") }
            if let s = monitor.diskStep { note("Looking through \(s)…") }
            if let r = monitor.diskScan {
                HStack {
                    Button(monitor.trashing ? "Moving…" : picked.isEmpty ? "Move to Trash" : "Move \(CulpritEngine.gb(mb)) to the Trash…") { monitor.requestTrash() }.buttonStyle(.borderedProminent).disabled(picked.isEmpty || monitor.trashing)
                    Button("Tick none") { monitor.diskPicks = [] }.disabled(picked.isEmpty)
                    Spacer()
                    Button("Open the Trash") { monitor.openTrash() }
                }
                if !r.refused.isEmpty { note("macOS didn't let Defrost look into \(r.refused.joined(separator: ", ")). You can allow it in System Settings, Privacy & Security, Files & Folders.") }
                section(r, .installer, "Old installers", "They were only needed once.")
                section(r, .big, "Big files you haven't used for 3 months", nil)
                section(r, .app, "Apps you haven't opened for 6 months", "Their settings stay, so you can install them again later.")
                let recent = r.finds.filter { $0.kind == .recent }
                if !recent.isEmpty {
                    DisclosureGroup("\(recent.count) more big file\(recent.count == 1 ? "" : "s") you used lately, \(CulpritEngine.gb(recent.map(\.mb).reduce(0, +)))", isExpanded: $showRecent) { rows(recent).padding(.top, 6) }
                }
                if r.finds.isEmpty { note("Nothing big or old turned up.") }
                if !r.places.isEmpty {
                    SectionTitle("Clean these up yourself")
                    Card(padding: 8) { VStack(spacing: 0) { ForEach(r.places) { p in
                        HStack(spacing: 10) { VStack(alignment: .leading, spacing: 1) { Text(p.name); note(p.note) }; Spacer(minLength: 8); Text(CulpritEngine.gb(p.mb)).monospacedDigit(); Button("Show") { NSWorkspace.shared.open(URL(fileURLWithPath: p.path)) }.controlSize(.small) }.padding(6)
                    } } }
                }
            } else if monitor.diskStep == nil {
                Text("Defrost looks for old installers, big files and apps you don't use any more. macOS will ask whether it may look into Downloads, Documents and the Desktop. Nothing moves until you tick it, and it goes to the Trash, not away for good.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !monitor.trashed.isEmpty {
                SectionTitle("Moved to the Trash", note: "until Defrost quits")
                Card(padding: 8) { LazyVStack(spacing: 0) { ForEach(monitor.trashed) { t in HStack { Text(t.find.name).lineLimit(1).truncationMode(.middle); Spacer(minLength: 8); Text(CulpritEngine.gb(t.find.mb)).monospacedDigit().foregroundStyle(.secondary); Button("Put back") { monitor.putBack(t) }.controlSize(.small) }.padding(6) } } }
            }
            HStack { note("Copies that apps keep are on a page of their own."); Button("See caches") { monitor.request(.showCaches) }.controlSize(.small) }
        }
    }
    private func note(_ t: String) -> some View { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    @ViewBuilder private func section(_ r: DiskScan.Result, _ k: DiskKind, _ title: String, _ text: String?) -> some View {
        let l = r.finds.filter { $0.kind == k }
        if !l.isEmpty { SectionTitle(title, note: CulpritEngine.gb(l.map(\.mb).reduce(0, +))); if let text { note(text) }; rows(l) }
    }
    private func rows(_ l: [DiskFind]) -> some View {
        Card(padding: 8) { LazyVStack(spacing: 0) { ForEach(l) { f in
            HStack(spacing: 10) {
                Toggle("Move \(f.name) to the Trash", isOn: Binding(get: { monitor.diskPicks.contains(f.id) }, set: { if $0 { monitor.diskPicks.insert(f.id) } else { monitor.diskPicks.remove(f.id) } })).labelsHidden().toggleStyle(.checkbox)
                VStack(alignment: .leading, spacing: 1) {
                    Text(f.name).lineLimit(1).truncationMode(.middle)
                    Text("\(((f.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath), last used \(f.used.formatted(.dateTime.day().month(.abbreviated).year()))").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    if let n = f.note { note(n) }
                }
                Spacer(minLength: 8)
                Text(CulpritEngine.gb(f.mb)).monospacedDigit()
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.path)]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.borderless).help("Show in the Finder").accessibilityLabel("Show \(f.name) in the Finder")
            }.padding(6)
            if f.id != l.last?.id { Divider().opacity(0.5) }
        } } }
    }
}
