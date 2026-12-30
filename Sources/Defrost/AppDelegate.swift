import AppKit
import Carbon.HIToolbox
import DefrostCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let monitor = Monitor(store: Store(writes: true))
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var dashboard: NSWindow?
    private var alerts: Alerts?
    private var hotkey: Hotkey?
    private var activity: NSObjectProtocol?
    private var drawn = ""

    func applicationDidFinishLaunching(_ n: Notification) {
        // Without this, macOS slows the timers of an app that has no windows, and the measurements with them.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Monitoring the Mac")

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "Defrost"
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        popover.behavior = .transient
        popover.delegate = self

        alerts = Alerts(monitor: monitor, screen: { [weak self] in self?.item.button?.window?.screen }) { [weak self] in self?.showPanel() }
        monitor.notify = { [weak self] in self?.alerts?.post($0) }
        monitor.notifyResult = { [weak self] in self?.alerts?.post(result: $0, $1) }
        monitor.notifyGap = { [weak self] in self?.alerts?.post(gap: $0, offerLogin: $1) }
        monitor.notifyWeek = { [weak self] in self?.alerts?.post(week: $0) ?? false }
        monitor.onStatus = { [weak self] in self?.drawStatus() }
        monitor.onSettings = { [weak self] in self?.applySettings() }
        monitor.openDashboard = { [weak self] in self?.showDashboard($0) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.refreshDisplays() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.monitor.followCalmRules() }
        }
        applySettings()
        monitor.start()
        // The first time, show the window: a full menu bar can hide a new icon.
        if Store.isFirstLaunch { showDashboard(.overview); monitor.store.saveSettings(monitor.settings) }
        // For checking the panel without clicking the icon.
        if CommandLine.arguments.contains("--open-panel") {
            Task {
                try? await Task.sleep(for: .seconds(2))
                showPanel()
                try? await Task.sleep(for: .seconds(4))
                print("icon visible: \(item.isVisible), at \(item.button?.window?.frame ?? .zero), screen \(item.button?.window?.screen?.localizedName ?? "none")")
                print("panel open: \(popover.isShown), size \(popover.contentViewController?.view.frame.size ?? .zero), at \(popover.contentViewController?.view.window?.frame ?? .zero)")
                popover.performClose(nil)
                print(alerts?.check() ?? "")
                fflush(stdout)
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) { monitor.stop() }

    /// Opening the app again shows the dashboard, which also helps when the menu bar is too full to show the icon.
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { showDashboard(monitor.page); return false }

    private func applySettings() {
        drawStatus()
        if monitor.settings.hotkey { if hotkey == nil { hotkey = Hotkey { [weak self] in self?.toggle() } } } else { hotkey = nil }
    }

    private func drawStatus() {
        guard let b = item.button else { return }
        let (symbol, color, words): (String, NSColor?, String) = switch monitor.worst {
        case .ok, .tip: ("snowflake", nil, "Running smoothly")
        case .warning: ("exclamationmark.triangle.fill", .systemOrange, monitor.issues.first?.title ?? "Needs a look")
        case .critical: ("flame.fill", .systemRed, monitor.issues.first?.title ?? "In trouble")
        }
        let title = monitor.settings.showLoad ? " " + (monitor.reading.map { String(Int($0.load1.rounded())) } ?? "–") : ""
        // Drawing the same icon again costs more than comparing.
        guard drawn != symbol + words + title else { return }
        drawn = symbol + words + title
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: words)
        image?.isTemplate = true
        b.image = image
        b.contentTintColor = color
        b.toolTip = "Defrost: \(words)"
        b.title = title
    }

    @objc private func toggle() { popover.isShown ? popover.performClose(nil) : showPanel() }

    private func showPanel() {
        guard let b = item.button, !popover.isShown else { return }
        // Built when opened and dropped when closed, so a hidden panel costs nothing.
        let host = NSHostingController(rootView: PanelView().environment(monitor))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        monitor.viewers += 1
        monitor.refreshLogin()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ n: Notification) {
        popover.contentViewController = nil
        monitor.viewers -= 1
        if dashboard == nil { monitor.pending = nil; monitor.toast = nil; monitor.plan = nil }
    }

    private func showDashboard(_ page: Page) {
        monitor.page = page
        if popover.isShown { popover.performClose(nil) }
        if dashboard == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 660), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Defrost"
            w.contentViewController = NSHostingController(rootView: DashboardView().environment(monitor))
            w.setContentSize(NSSize(width: 940, height: 660))
            w.contentMinSize = NSSize(width: 780, height: 520)
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("Dashboard")
            dashboard = w
            monitor.viewers += 1
        }
        NSApp.activate()
        dashboard?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        guard (n.object as? NSWindow) === dashboard else { return }
        dashboard = nil
        monitor.viewers -= 1
    }
}

/// ⌃⌥⌘D from anywhere, for when the pointer is too sluggish to hit the menu bar.
@MainActor
final class Hotkey {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let box: Box
    private final class Box { let run: @MainActor () -> Void; init(_ r: @escaping @MainActor () -> Void) { run = r } }

    init(_ run: @escaping @MainActor () -> Void) {
        box = Box(run)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, data in
            let b = Unmanaged<Box>.fromOpaque(data!).takeUnretainedValue()
            MainActor.assumeIsolated { b.run() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(box).toOpaque(), &handler)
        RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey | cmdKey), EventHotKeyID(signature: 0x4446_5254, id: 1), GetApplicationEventTarget(), 0, &key)
    }
    isolated deinit {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
}
