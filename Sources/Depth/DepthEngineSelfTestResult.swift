import Foundation

/// Result of the Model Installer's "Run Speed Self-Test": one synthetic frame through the
/// installed Depth Pro 2 package on the dedicated worker queue.
struct DepthEngineSelfTestResult: Sendable, Equatable {
    let tier: DepthPro2ModelTier
    let function: DepthPro2ResolutionFunction
    let loadMs: Double
    let inferenceMs: Double
    let minDepthMeters: Double
    let maxDepthMeters: Double
    let residentMemoryEstimateMB: Int

    /// Exact copy surfaced in the Model Installer card:
    /// `Load: 412 ms · Inference: 680 ms · Depth range: 0.62–11.40 m`.
    var summary: String {
        let load = Int(max(loadMs.isFinite ? loadMs : 0, 0).rounded())
        let inference = Int(max(inferenceMs.isFinite ? inferenceMs : 0, 0).rounded())
        let range = "\(Self.meters(minDepthMeters))–\(Self.meters(maxDepthMeters)) m"
        return "Load: \(load) ms · Inference: \(inference) ms · Depth range: \(range)"
    }

    private static func meters(_ value: Double) -> String {
        let safe = value.isFinite ? max(value, 0) : 0
        let hundredths = Int((safe * 100).rounded())
        let fraction = hundredths % 100
        let fractionText = fraction < 10 ? "0\(fraction)" : "\(fraction)"
        return "\(hundredths / 100).\(fractionText)"
    }
}
