import AppKit

let arguments = CommandLine.arguments
let app = NSApplication.shared
// Kept here because the app itself only holds its delegate weakly.
var delegate: AppDelegate?

if arguments.contains("--selftest") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in exit(await SelfTest.run() ? 0 : 1) }
    app.run()
} else if arguments.contains("--selftest-tabs") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in exit(await SelfTest.runTabs() ? 0 : 1) }
    app.run()
} else if arguments.contains("--restart-screenshots") {
    // The same as the button, for when the menu bar can't be used.
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in let r = await Screenshots.restart(); print(r.message); exit(r.ok ? 0 : 1) }
    app.run()
} else if arguments.contains("--stubborn") {
    // The self-test's stuck program: it ignores polite requests to end.
    signal(SIGTERM, SIG_IGN)
    sleep(60)
} else if arguments.contains("--idle") {
    // The self-test's left behind helper.
    sleep(60)
} else if arguments.contains("--dummy") || Bundle.main.bundleIdentifier == "local.defrost.dummy" {
    // Restarting it drops the argument, and then it must not become a second Defrost that writes into the real history.
    // The self-test's throwaway app: an empty window out of sight.
    app.setActivationPolicy(.accessory)
    let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    w.orderBack(nil)
    DispatchQueue.global().asyncAfter(deadline: .now() + 90) { exit(0) }
    app.run()
} else if let i = arguments.firstIndex(of: "--measure"), arguments.count > i + 1 {
    // Opened with `open`, macOS judges the app by itself instead of by the terminal. If this hangs, macOS is asking for
    // permission, and the last line of the file is the folder it's asking about.
    app.setActivationPolicy(.prohibited)
    FileManager.default.createFile(atPath: arguments[i + 1], contents: nil)
    let out = FileHandle(forWritingAtPath: arguments[i + 1])!
    CacheDisk.trace = { p in try? out.seek(toOffset: 0); try? out.write(contentsOf: Data((p + "\n").utf8)); try? out.truncate(atOffset: UInt64(p.utf8.count + 1)) }
    Task { @MainActor in let c = await CacheDisk.measure(CacheDisk.roots); CacheDisk.trace?("done: \(c.count) caches, \(Int(c.map(\.mb).reduce(0, +))) MB"); exit(0) }
    app.run()
} else if let i = arguments.firstIndex(of: "--snapshot"), arguments.count > i + 1 {
    app.setActivationPolicy(.accessory)
    let folder = URL(fileURLWithPath: arguments[i + 1])
    Task { @MainActor in await Snapshots.write(to: folder); exit(0) }
    app.run()
} else if let odd = arguments.dropFirst().first(where: { $0.hasPrefix("--") }) {
    // A misspelt option must not start a second Defrost next to the real one.
    print("Defrost doesn't know the option \(odd).")
    exit(2)
} else {
    delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
