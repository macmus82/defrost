import AppKit
import DefrostCore
import ServiceManagement

/// Whether the last fix changed anything. Shown under the Defrost button and written in the timeline.
struct FollowUp: Identifiable, Equatable {
    let id = UUID()
    var fix: String
    /// nil while it's still being measured.
    var verdict: Effect.Verdict?
    var text: String
    var date = Date()

    var headline: String {
        switch verdict {
        case nil: "Checking whether it helped…"
        case .better: "Better since then"
        case .same: "No real change"
        case .worse: "Worse since then"
        }
    }
}

/// A number to compare, how to read it, and what it was before the fix.
struct Probe {
    var measure: Effect.Measure
    var before: Double
    var read: @MainActor () -> Double?
}

extension Monitor {
    // MARK: Did it help?

    /// The average of the last half minute, so a single spike doesn't decide.
    private func recent(_ f: (Reading) -> Double?) -> Double? {
        guard let end = live.last?.date else { return nil }
        let v = live.suffix(12).filter { end.timeIntervalSince($0.date) <= 30 }.compactMap(f)
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }

    /// Call before the fix, so the numbers are from before it.
    func probes(_ measures: [Effect.Measure], app key: String? = nil) -> [Probe] {
        measures.compactMap { m in
            let read: @MainActor () -> Double? = { [weak self] in
                guard let self else { return nil }
                switch m {
                case .load: return self.recent { $0.load1 }
                case .coreaudiod: return self.recent { $0.coreaudiod }
                case .helper: return self.recent { $0.arkaudiod }
                case .drawing: return self.recent { $0.windowServer }
                case .stageSwitch: return self.recentSwitchMedian.map(Double.init)
                case .appMemory: return key.flatMap { self.app($0) }?.memMB
                case .appCPU: return key.flatMap { self.app($0) }?.allCPU
                }
            }
            return read().map { Probe(measure: m, before: $0, read: read) }
        }
    }

    func probes(for fix: Fix) -> [Probe] {
        switch fix {
        case .restartArk: probes([.helper, .coreaudiod])
        case .restartCoreAudio, .restartAllAudio, .restartSoundSource, .setRate48: probes([.coreaudiod])
        case .restartDock: probes([.drawing])
        case .restartWindowManager: probes([.stageSwitch])
        case .restartApp(let key, let name): probes([.appMemory(name), .appCPU(name)], app: key)
        case .turnOffJob, .calmHeavyJobs, .slowApp: probes([.load])
        default: []
        }
    }

    /// Measures again after `seconds` and says what changed. A newer fix takes over from an older one.
    func followUp(_ fix: String, _ probes: [Probe], after seconds: Double? = nil) {
        guard !probes.isEmpty else { return }
        following?.cancel()
        let started = Date(), stage = probes.contains { $0.measure == .stageSwitch }
        // Load is an average that needs a couple of minutes to come down.
        let wait = seconds ?? (probes.contains { $0.measure == .load } ? 150 : 60)
        lastFix = FollowUp(fix: fix, text: stage ? "It needs your next 5 switches." : "It takes \(wait > 90 ? "about 3 minutes" : "about a minute").")
        following = Task { [weak self] in
            var after: [Double?]?
            if stage {
                // Judged by the switches you make afterwards, so it can take a while.
                while Date().timeIntervalSince(started) < 1800 {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let self else { return }
                    let ms = self.switches.filter { $0.date > started }.map(\.ms).sorted()
                    if ms.count >= 5 { after = [Double(ms[ms.count / 2])]; break }
                }
            } else {
                try? await Task.sleep(for: .seconds(wait))
                // If the Mac slept in between, the numbers say nothing about the fix.
                if !Task.isCancelled, Date().timeIntervalSince(started) < wait * 2 + 30 { after = probes.map { $0.read() } }
            }
            guard !Task.isCancelled, let self else { return }
            let effects = zip(probes, after ?? []).compactMap { p, a in a.map { Effect(p.measure, before: p.before, after: $0) } }
            guard !effects.isEmpty else { self.lastFix = nil; return }
            var f = FollowUp(fix: fix, verdict: Effect.verdict(effects), text: effects.map(\.text).joined(separator: " "))
            if f.verdict == .same, effects.contains(where: { $0.measure == .load && $0.before < 10 }) { f.text += " The Mac wasn't very busy to begin with." }
            self.lastFix = f
            self.log(.note, "\(f.headline): \(fix)", f.text)
        }
    }

    // MARK: Opening at login

    func refreshLogin() { opensAtLogin = SMAppService.mainApp.status == .enabled }

    func setLogin(_ on: Bool) -> ActionResult {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { refreshLogin(); return ActionResult(ok: false, message: "macOS didn't allow this: \(error.localizedDescription)") }
        refreshLogin()
        if on, !opensAtLogin { return ActionResult(ok: false, message: "macOS wants you to allow this first: System Settings, General, Login Items.") }
        return ActionResult(ok: true, message: on ? "Defrost now opens when you log in." : "Defrost no longer opens when you log in.")
    }

    /// Asked until you answer, because without it nothing is watched after a restart.
    var asksAboutLogin: Bool { !opensAtLogin && !settings.loginDeclined }

    /// Says so when Defrost wasn't running for a while, instead of leaving a silent hole in the history.
    func noteGap(now: Date = Date()) {
        var boot = timeval(), n = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &n, nil, 0) == 0,
              let g = Watch.gap(last: store.lastMinute(), booted: Date(timeIntervalSince1970: Double(boot.tv_sec)), now: now) else { return }
        let style: Date.FormatStyle = Calendar.current.isDate(g.from, inSameDayAs: g.to) ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()
        let text = "Defrost wasn't open from \(g.from.formatted(style)) to \(g.to.formatted(style)), so nothing was noticed or recorded then."
        log(.note, "Not watching for a while", text)
        notifyGap?(text, asksAboutLogin)
    }
}
