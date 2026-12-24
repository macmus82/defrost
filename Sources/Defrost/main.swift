import AppKit

let arguments = CommandLine.arguments
let app = NSApplication.shared
// Kept here because the app itself only holds its delegate weakly.
var delegate: AppDelegate?

if arguments.contains("--selftest") {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in exit(await SelfTest.run() ? 0 : 1) }
    app.run()
} else if arguments.contains("--dummy") {
    // The self-test's throwaway app: an empty window out of sight.
    app.setActivationPolicy(.accessory)
    let w = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 80, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
    w.orderBack(nil)
    DispatchQueue.global().asyncAfter(deadline: .now() + 90) { exit(0) }
    app.run()
} else if let i = arguments.firstIndex(of: "--snapshot"), arguments.count > i + 1 {
    app.setActivationPolicy(.accessory)
    let folder = URL(fileURLWithPath: arguments[i + 1])
    Task { @MainActor in await Snapshots.write(to: folder); exit(0) }
    app.run()
} else {
    delegate = MainActor.assumeIsolated { AppDelegate() }
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
