import AppKit
import CoreAudio
import DefrostCore
import IOKit

func sysctlValue<T: BitwiseCopyable>(_ name: String, _ initial: T) -> T {
    var v = initial, size = MemoryLayout<T>.size
    return sysctlbyname(name, &v, &size, nil, 0) == 0 ? v : initial
}

/// The program file behind a process id, or nil if it's gone.
func executablePath(_ pid: Int32) -> String? {
    var buf = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : nil
}

/// The running totals macOS keeps for each of this user's processes. All of them together take about 2 ms.
enum Totals {
    private static let toSeconds: Double = { var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb); return Double(tb.numer) / Double(tb.denom) / 1e9 }()

    static func read(_ pid: Int32) -> ProcInfo.Totals? {
        var r = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } } == 0
        guard ok else { return nil }
        return ProcInfo.Totals(footprintMB: Double(r.ri_phys_footprint) / 1_048_576, childSeconds: Double(r.ri_child_user_time + r.ri_child_system_time) * toSeconds,
                               diskMB: Double(r.ri_diskio_bytesread + r.ri_diskio_byteswritten) / 1_048_576, wakeups: Double(r.ri_pkg_idle_wkups + r.ri_interrupt_wkups))
    }

    /// Graphics time per process, from the graphics driver's own list of its users.
    static func gpuSeconds() -> [Int32: Double] {
        var out: [Int32: Double] = [:], it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(s, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let c = IOIteratorNext(children), c != 0 {
                defer { IOObjectRelease(c) }
                guard let who = IORegistryEntryCreateCFProperty(c, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, who.hasPrefix("pid "),
                      let pid = Int32(who.dropFirst(4).prefix { $0.isNumber }),
                      let use = IORegistryEntryCreateCFProperty(c, "AppUsage" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]] else { continue }
                out[pid, default: 0] += use.reduce(0) { $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.doubleValue ?? 0) } / 1e9
            }
        }
        return out
    }

    /// Which process macOS holds responsible for another. Not a public call, so it may be missing one day.
    static let responsible: (@convention(c) (Int32) -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self) }
}

/// What the window system knows about apps: which are open, which one is in front, and which have stopped answering.
struct AppContext: Sendable {
    var regular: Set<String> = []
    var front: Int32?
    var hung: Set<Int32> = []
    var intel: Set<Int32> = []
    var windows: [Int32: Int] = [:]
    var jobs: [Int32: String] = [:]
    /// Bundle paths of the apps with a Dock icon, by process id.
    var regularPids: [Int32: String] = [:]

    /// These never change while a process runs, and asking macOS for them takes most of the time of a look.
    @MainActor private static var known: [Int32: (bundle: String?, intel: Bool)] = [:]

    private typealias Connection = @convention(c) () -> Int32
    private typealias Unresponsive = @convention(c) (Int32, UnsafePointer<ProcessSerialNumber>) -> Bool
    private typealias Serial = @convention(c) (Int32, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32
    private static func symbol<T>(_ n: String, _ t: T.Type) -> T? { dlsym(UnsafeMutableRawPointer(bitPattern: -2), n).map { unsafeBitCast($0, to: t) } }
    /// The check behind "Not Responding" in Activity Monitor. Not a public call; without it Defrost just doesn't report hangs.
    @MainActor private static let check: ((Int32) -> Bool)? = {
        guard let connect = symbol("CGSMainConnectionID", Connection.self), let stuck = symbol("CGSEventIsAppUnresponsive", Unresponsive.self), let serial = symbol("GetProcessForPID", Serial.self) else { return nil }
        let c = connect()
        return { pid in var p = ProcessSerialNumber(); return serial(pid, &p) == 0 && stuck(c, &p) }
    }()
    @MainActor static var canSeeHangs: Bool { check != nil }

    @MainActor static func read(windows: [Int32: Int], jobs: [Int32: String], paused: Set<Int32>) -> AppContext {
        var c = AppContext(windows: windows, jobs: jobs)
        c.front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var now: [Int32: (bundle: String?, intel: Bool)] = [:]
        for a in NSWorkspace.shared.runningApplications {
            let pid = a.processIdentifier, policy = a.activationPolicy
            let k = known[pid] ?? (a.bundleURL?.path, a.executableArchitecture == NSBundleExecutableArchitectureX86_64)
            if k.bundle != nil, known[pid] != nil || a.isFinishedLaunching { now[pid] = k }
            if policy == .regular, let b = k.bundle { c.regular.insert(b); c.regularPids[pid] = b }
            if k.intel { c.intel.insert(pid) }
            if policy != .prohibited, !paused.contains(pid), check?(pid) == true { c.hung.insert(pid) }
        }
        known = now   // forgets what has ended, so a reused process id starts fresh
        return c
    }
}

/// CPU, memory, GPU and the process table. One `ps` run costs about 45 ms, which is why it isn't run every second.
actor SystemSampler {
    private var previous: [Int32: ProcInfo] = [:]
    private var previousAt: Date?
    private var previousPsPid: Int32 = 0
    private var previousTicks: (busy: Double, total: Double)?
    private var compressed: [Int32: Double] = [:]
    private var compressedAt = Date.distantPast

    struct Result: Sendable { var reading: Reading; var procs: [ProcInfo]; var table: [Int32: ProcInfo]; var apps: [AppUsage]; var primed: Bool }

    func sample(_ context: AppContext = AppContext(), watched: Bool = true) async -> Result? {
        let ps = await Shell.run("/bin/ps", PS.arguments, timeout: 20)
        guard ps.ok else { return nil }
        let now = Date()
        var table = PS.parse(ps.out).filter { $0.pid != ps.pid }
        let elapsed = previousAt.map { now.timeIntervalSince($0) } ?? 0
        // After sleep the interval is hours long and says nothing about right now.
        let primed = elapsed > 0.2 && elapsed < 300
        let me = getuid(), gpu = Totals.gpuSeconds()
        for i in table.indices {
            let pid = table[i].pid
            // The same process as last time still runs the same program. Before anything is changed, that's checked again.
            if let o = previous[pid], o.path == table[i].path, o.ppid == table[i].ppid, o.cpuSeconds <= table[i].cpuSeconds, o.exec != nil { table[i].exec = o.exec; table[i].responsible = o.responsible }
            else { table[i].exec = executablePath(pid); table[i].responsible = Totals.responsible?(pid) }
            if table[i].uid == me { table[i].totals = Totals.read(pid) }
            if let g = gpu[pid] {
                if table[i].totals == nil { table[i].totals = ProcInfo.Totals(footprintMB: table[i].rssMB) }
                table[i].totals?.gpuSeconds = g
            }
        }
        // For a process with far more memory than is loaded, only `top` says how much of it is compressed. It takes
        // about 0.4 s of CPU, so it runs only when there is such a process, and then at most every 5 minutes, or 15 when nobody is looking.
        let puzzling = table.filter { $0.memMB - $0.rssMB >= 1024 }.map(\.pid)
        if !puzzling.isEmpty, now.timeIntervalSince(compressedAt) >= (puzzling.allSatisfy { compressed[$0] != nil } ? (watched ? 300 : 900) : 60) {
            compressedAt = now
            let t = await Shell.run("/usr/bin/top", ["-l", "1", "-n", "5000", "-stats", "pid,cmprs"], timeout: 15)
            if t.ok { compressed = PS.parseCompressed(t.out) }
        }
        for i in table.indices { table[i].compressedMB = compressed[table[i].pid] }
        if primed { table = PS.addRates(PS.addCPU(table, previous: previous, elapsed: elapsed), previous: previous, elapsed: elapsed) }

        var r = Reading(date: now)
        r.cores = ProcessInfo.processInfo.activeProcessorCount
        var load = [0.0, 0.0, 0.0]; getloadavg(&load, 3); r.load1 = load[0]
        r.cpu = totalCPU()
        r.memFree = Double(sysctlValue("kern.memorystatus_level", Int32(100)))
        r.memPressure = Int(sysctlValue("kern.memorystatus_vm_pressure_level", Int32(1)))
        r.swapMB = Double(sysctlValue("vm.swapusage", xsw_usage()).xsu_used) / 1_048_576
        r.gpu = Self.gpu()
        r.ramMB = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576
        if let v = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            r.diskFreeGB = v.volumeAvailableCapacityForImportantUsage.map { Double($0) / 1e9 }; r.diskTotalGB = Double(v.volumeTotalCapacity ?? 0) / 1e9
        }
        r.thermal = ProcessInfo.processInfo.thermalState.rawValue
        if primed { r.spawnsPerMinute = Double(PS.spawned(from: previousPsPid, to: ps.pid)) / elapsed * 60 }
        for p in table {
            switch p.name {
            case "WindowServer": r.windowServer += p.cpu
            case "WindowManager": r.windowManager += p.cpu
            case "coreaudiod": r.coreaudiod += p.cpu
            case "arkaudiod": r.arkaudiod = (r.arkaudiod ?? 0) + p.cpu
            default: break
            }
        }
        let byPid = Dictionary(table.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        previous = byPid; previousAt = now; previousPsPid = ps.pid
        // A name in brackets has already ended and only waits for its parent to notice.
        let top = table.filter { !$0.path.hasPrefix("(") }.sorted { $0.cpu > $1.cpu }.prefix(60).map { p -> ProcInfo in
            var p = p; p.origin = PS.origin(of: p, in: byPid); return p
        }
        let apps = AppGrouper.group(table, regular: context.regular, front: context.front, hung: context.hung, intel: context.intel, windows: context.windows, jobs: context.jobs)
        return Result(reading: r, procs: top, table: byPid, apps: apps, primed: primed)
    }

    func info(_ pid: Int32) -> ProcInfo? { previous[pid] }

    private func totalCPU() -> Double {
        var info = host_cpu_load_info(), count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self(); defer { mach_port_deallocate(mach_task_self_, host) }
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) } }
        guard ok == KERN_SUCCESS else { return 0 }
        let t = info.cpu_ticks, busy = Double(t.0) + Double(t.1) + Double(t.3), total = busy + Double(t.2)
        defer { previousTicks = (busy, total) }
        guard let p = previousTicks, total > p.total else { return 0 }
        return (busy - p.busy) / (total - p.total) * 100
    }

    static func gpu() -> Double {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(it) }
        var best = 0.0
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            if let d = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let v = d["Device Utilization %"] as? NSNumber { best = max(best, v.doubleValue) }
        }
        return best
    }
}

private let logDate: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
}()

/// Reads the system log in slices that follow on from each other, so nothing falls between two reads.
/// (A permanent `log stream` was measured at about a quarter of a core on this Mac; a slice a minute is far cheaper.)
actor LogReader {
    private let began: Date
    private var cursor: Date
    private var stage = StageTracker()

    init() { began = Date().addingTimeInterval(-62); cursor = began }

    func next() async -> LogSlice {
        let end = Date().addingTimeInterval(-2)   // the log needs a moment to settle
        // After sleep or a long stall, don't try to read hours of log in one go.
        let start = max(cursor, end.addingTimeInterval(-600))
        guard end > start else { return LogSlice(from: start, to: start) }
        let r = await Shell.run("/usr/bin/log", ["show", "--style", "ndjson", "--start", logDate.string(from: start), "--predicate", LogParser.predicate], timeout: 40)
        let slice = LogParser.parse(r.out, from: start, to: end, complete: r.ok, stage: &stage)
        cursor = end
        return slice
    }

    /// Stage Manager switches of the last 24 hours, up to where the regular slices began.
    func pastSwitches() async -> [StageSwitch] {
        let end = began, start = end.addingTimeInterval(-86400)
        let r = await Shell.run("/usr/bin/log", ["show", "--style", "ndjson", "--start", logDate.string(from: start), "--end", logDate.string(from: end),
                                                 "--predicate", #"process == "WindowManager" AND category == "activity" AND eventMessage CONTAINS "stageTransition""#], timeout: 60)
        var own = StageTracker()
        return LogParser.parse(r.out, from: start, to: end, complete: r.ok, stage: &own).switches
    }
}

struct WindowState: Sendable {
    var total = 0
    var onScreen = 0
    var answerMs = 0.0
    var owners: [(name: String, count: Int)] = []
    var byPid: [Int32: Int] = [:]
    /// The frontmost real window of each app, and the ids of all windows.
    var front: [Int32: UInt32] = [:]
    var ids: Set<UInt32> = []

    /// Asks WindowServer for its window list and times the answer, at normal priority.
    static func probe() async -> WindowState {
        await Task.detached(priority: .userInitiated) {
            let t = DispatchTime.now().uptimeNanoseconds
            let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
            var s = WindowState()
            s.answerMs = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
            s.total = list.count
            var by: [String: Int] = [:]
            for w in list {
                by[w[kCGWindowOwnerName as String] as? String ?? "Unknown", default: 0] += 1
                if let pid = w[kCGWindowOwnerPID as String] as? Int32 { s.byPid[pid, default: 0] += 1
                    if let id = w[kCGWindowNumber as String] as? UInt32 {
                        s.ids.insert(id)
                        // The list goes from front to back. Menus, panels and shadows are on other layers or tiny.
                        if s.front[pid] == nil, (w[kCGWindowIsOnscreen as String] as? Bool) == true, (w[kCGWindowLayer as String] as? Int) == 0,
                           let b = w[kCGWindowBounds as String] as? [String: Double], b["Width"] ?? 0 >= 200, b["Height"] ?? 0 >= 150 { s.front[pid] = id }
                    }
                }
                if (w[kCGWindowIsOnscreen as String] as? Bool) == true { s.onScreen += 1 }
            }
            s.owners = by.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map { ($0.key, $0.value) }
            return s
        }.value
    }
}

struct AudioDevice: Identifiable, Hashable, Sendable {
    var id: AudioObjectID
    var uid: String
    var name: String
    var rate: Double
    var buffer: Int
    var running: Bool
    var virtual: Bool
    var maker: String
}

struct AudioState: Sendable {
    var devices: [AudioDevice] = []
    var output: String = ""
    /// Bundle ids of programs playing sound right now.
    var players: [String] = []
    var drivers: [String] = []
}

enum AudioProbe {
    private static func address(_ s: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func number<T: Numeric & BitwiseCopyable>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ v: T) -> T {
        var a = address(s), v = v, z = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &z, &v) == noErr ? v : 0
    }
    private static func text(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
        var a = address(s), z = UInt32(MemoryLayout<CFString?>.size), v: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(o, &a, 0, nil, &z, &v) == noErr, let v else { return "" }
        return v.takeRetainedValue() as String
    }
    private static func objects(_ s: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(s), z: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &z) == noErr, z > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(z) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &z, &ids) == noErr else { return [] }
        return ids
    }

    /// Takes about a second with this many devices, so it runs rarely and never on the main thread.
    static func read() async -> AudioState {
        await Task.detached(priority: .utility) {
            var s = AudioState()
            s.devices = objects(kAudioHardwarePropertyDevices).map { d in
                AudioDevice(id: d, uid: text(d, kAudioDevicePropertyDeviceUID), name: text(d, kAudioObjectPropertyName),
                            rate: number(d, kAudioDevicePropertyNominalSampleRate, 0.0), buffer: Int(number(d, kAudioDevicePropertyBufferFrameSize, UInt32(0))),
                            running: number(d, kAudioDevicePropertyDeviceIsRunningSomewhere, UInt32(0)) != 0,
                            virtual: number(d, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeVirtual,
                            maker: text(d, kAudioObjectPropertyManufacturer))
            }.sorted { ($0.virtual ? 1 : 0, $0.name) < ($1.virtual ? 1 : 0, $1.name) }
            s.output = text(number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)), kAudioObjectPropertyName)
            s.players = objects(kAudioHardwarePropertyProcessObjectList)
                .filter { number($0, kAudioProcessPropertyIsRunningOutput, UInt32(0)) != 0 }
                .map { text($0, kAudioProcessPropertyBundleID) }.filter { !$0.isEmpty }
            s.drivers = ((try? FileManager.default.contentsOfDirectory(atPath: "/Library/Audio/Plug-Ins/HAL")) ?? []).filter { $0.hasSuffix(".driver") }.sorted()
            return s
        }.value
    }

    /// Sets a device's sample rate and reads it back, because some drivers accept a change and then ignore it.
    static func setRate(uid: String, to rate: Double) async -> Double? {
        await Task.detached(priority: .userInitiated) { () -> Double? in
            guard let d = objects(kAudioHardwarePropertyDevices).first(where: { text($0, kAudioDevicePropertyDeviceUID) == uid }) else { return nil }
            var a = address(kAudioDevicePropertyNominalSampleRate), v = rate
            guard AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Double>.size), &v) == noErr else { return nil }
            try? await Task.sleep(for: .seconds(1.5))
            return number(d, kAudioDevicePropertyNominalSampleRate, 0.0)
        }.value
    }
}

struct DisplayInfo: Identifiable, Hashable, Sendable {
    var id: CGDirectDisplayID
    var name: String
    var width: Int, height: Int
    var pixelWidth: Int, pixelHeight: Int
    var hz: Double
    var canLower: Bool, canRaise: Bool
    var megapixels: Double { Double(pixelWidth * pixelHeight) / 1e6 }
    var sharp: Bool { pixelWidth > width }
}

@MainActor
enum Displays {
    static func read() -> [DisplayInfo] {
        NSScreen.screens.compactMap { s in
            guard let id = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID, let m = CGDisplayCopyDisplayMode(id) else { return nil }
            return DisplayInfo(id: id, name: s.localizedName, width: m.width, height: m.height, pixelWidth: m.pixelWidth, pixelHeight: m.pixelHeight,
                               hz: m.refreshRate, canLower: twin(id, sharp: false) != nil, canRaise: twin(id, sharp: true) != nil)
        }
    }

    /// The same size and refresh rate as now, drawn at double resolution (sharp) or at 1x. nil if already there.
    static func twin(_ id: CGDirectDisplayID, sharp: Bool) -> CGDisplayMode? {
        guard let now = CGDisplayCopyDisplayMode(id), (now.pixelWidth > now.width) != sharp else { return nil }
        let all = CGDisplayCopyAllDisplayModes(id, [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary) as? [CGDisplayMode] ?? []
        return all.filter { $0.width == now.width && $0.height == now.height && ($0.pixelWidth > $0.width) == sharp && $0.isUsableForDesktopGUI() }
            .min { abs($0.refreshRate - now.refreshRate) < abs($1.refreshRate - now.refreshRate) }
    }

    static func apply(_ mode: CGDisplayMode, to id: CGDirectDisplayID, permanently: Bool) -> Bool {
        var c: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&c) == .success else { return false }
        guard CGConfigureDisplayWithDisplayMode(c, id, mode, nil) == .success else { CGCancelDisplayConfiguration(c); return false }
        return CGCompleteDisplayConfiguration(c, permanently ? .permanently : .forSession) == .success
    }
}
