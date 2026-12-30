import AppKit
import DefrostCore
import SwiftUI

/// Defrost's own alert banner. macOS only delivers system notifications for apps signed with a developer
/// certificate, and refused them for this one, so it draws a small banner under the menu bar instead.
@MainActor
final class Alerts {
    private let monitor: Monitor
    private let openPanel: () -> Void
    private let screen: () -> NSScreen?
    private var window: NSPanel?
    private var showing: Severity = .ok
    private var closing: Task<Void, Never>?

    init(monitor: Monitor, screen: @escaping () -> NSScreen?, openPanel: @escaping () -> Void) {
        self.monitor = monitor; self.screen = screen; self.openPanel = openPanel
    }

    /// EpisodeTracker has already decided that this one is worth it.
    func post(_ i: Issue) {
        // Nothing to announce when Defrost is already open in front of you.
        guard monitor.settings.notify, i.severity >= .warning, monitor.viewers == 0 else { return }
        // A lesser problem doesn't push away a more serious one. It's still in the panel and the timeline.
        guard window == nil || i.severity >= showing else { return }
        show(i.severity, i.title, i.detail, fix: i.fixes.first, seconds: i.severity == .critical ? 25 : 12)
    }

    func post(result title: String, _ message: String) { show(.ok, title, message, fix: nil, seconds: 6) }

    func post(gap: String, offerLogin: Bool) {
        guard monitor.settings.notify, monitor.viewers == 0 else { return }
        show(.tip, "I wasn't watching for a while", gap, fix: offerLogin ? .openAtLogin : nil, seconds: 25)
    }

    /// False when this isn't a good moment, so it's tried again a minute later.
    func post(week w: WeekSummary) -> Bool {
        guard monitor.viewers == 0, window == nil else { return false }
        guard w.now.minutes >= WeekSummary.enough else { return true }
        show(.ok, "Your week: \(w.headline.prefix(1).lowercased() + w.headline.dropFirst())", w.line, fix: .showWeek, seconds: 15)
        return true
    }

    private func show(_ severity: Severity, _ title: String, _ detail: String, fix: Fix?, seconds: Double) {
        close()
        let view = BannerView(severity: severity, title: title, detail: detail, fix: fix) { [weak self] in
            guard let self else { return }
            self.close()
            // The fix still asks its question in the panel, so a stray click restarts nothing.
            if let fix { if !fix.info.opensPage { self.openPanel() }; self.monitor.request(fix) } else { self.openPanel() }
        } dismiss: { [weak self] in self?.close() } hover: { [weak self] inside in
            if inside { self?.closing?.cancel() } else { self?.closeLater(seconds: 4) }
        }
        let host = NSHostingView(rootView: view), size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .statusBar
        // On every desktop, but not on top of full-screen games and films.
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        p.isReleasedWhenClosed = false
        if let area = (screen() ?? NSScreen.main)?.visibleFrame { p.setFrameOrigin(NSPoint(x: area.maxX - size.width - 12, y: area.maxY - size.height - 12)) }
        p.orderFrontRegardless()
        window = p; showing = severity
        closeLater(seconds: seconds)
    }

    private func closeLater(seconds: Double) {
        closing?.cancel()
        closing = Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { self?.close() } }
    }

    private func close() { closing?.cancel(); window?.close(); window = nil; showing = .ok }

    /// Shows a sample and says where it landed.
    func check() -> String {
        show(.warning, "This is what an alert looks like", "It goes away by itself after a few seconds.", fix: nil, seconds: 5)
        return "banner visible: \(window?.isVisible ?? false), at \(window?.frame ?? .zero)"
    }
}

struct BannerView: View {
    var severity: Severity
    var title: String
    var detail: String
    var fix: Fix?
    var act: () -> Void
    var dismiss: () -> Void
    var hover: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: severity == .ok ? "snowflake" : severity.symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(severity == .ok ? Color.data : severity.color).frame(width: 22).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if severity >= .warning || fix != nil {
                    Button(fix.map { $0.info.opensPage || $0 == .openAtLogin ? $0.info.title : $0.info.title + "…" } ?? "Open Defrost", action: act).controlSize(.small).padding(.top, 5)
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").imageScale(.small) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Dismiss")
        }
        .padding(14).frame(width: 350, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .onHover(perform: hover)
    }
}
