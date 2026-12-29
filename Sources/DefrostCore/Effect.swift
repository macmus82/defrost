import Foundation

/// Compares a number from before a fix with the same number some time after it.
public struct Effect: Sendable, Equatable {
    public enum Verdict: Sendable { case better, same, worse }
    public enum Measure: Sendable, Equatable {
        case load, coreaudiod, helper, drawing, stageSwitch
        case appMemory(String), appCPU(String)

        var name: String {
            switch self {
            case .load: "Load"
            case .coreaudiod: "Audio (coreaudiod)"
            case .helper: "Audio helper"
            case .drawing: "Drawing"
            case .stageSwitch: "Typical Stage Manager switch"
            case .appMemory(let n): "\(n)'s memory"
            case .appCPU(let n): "\(n)'s CPU"
            }
        }
        /// Smaller changes than this are ordinary ups and downs.
        var noise: Double {
            switch self {
            case .load: 3
            case .coreaudiod, .helper, .drawing, .appCPU: 10
            case .stageSwitch: 80
            case .appMemory: 200
            }
        }
        func show(_ v: Double) -> String {
            switch self {
            case .load: v < 10 ? String(format: "%.1f", v) : "\(Int(v.rounded()))"
            case .coreaudiod, .helper, .drawing, .appCPU: "\(Int(v.rounded()))%"
            case .stageSwitch: "\(Int(v.rounded())) ms"
            case .appMemory: String(format: "%.1f GB", v / 1024)
            }
        }
    }

    public var measure: Measure
    public var before: Double, after: Double
    public init(_ m: Measure, before: Double, after: Double) { measure = m; self.before = before; self.after = after }

    /// It takes a fifth more or less, and more than the usual wobble, to call it a change. Lower is better for all of them.
    public var verdict: Verdict {
        let d = after - before
        guard abs(d) >= measure.noise, abs(d) >= before * 0.2 else { return .same }
        return d < 0 ? .better : .worse
    }
    public var text: String {
        let a = measure.show(before), b = measure.show(after)
        return a == b ? "\(measure.name) stayed at \(a)." : "\(measure.name) went from \(a) to \(b)."
    }
    public static func verdict(_ all: [Effect]) -> Verdict {
        all.contains { $0.verdict == .better } ? .better : all.contains { $0.verdict == .worse } ? .worse : .same
    }
}
