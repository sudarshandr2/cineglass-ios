import Foundation

/// Immutable runtime telemetry snapshot published by `DepthPro2CoreMLEstimator` to
/// `ModelInstallerModel`, `AppState`, and `DarkroomState`.
struct DepthEngineRuntimeSnapshot: Sendable, Equatable {
    var loadState: DepthEngineLoadState = .unloaded
    var lastLoadMs: Double?
    var lastInferenceMs: Double?
    var lastDepthSource: DepthSource?
    var lastOutputResolution: String?
    /// Approximate resident memory footprint from Apple's published Depth Pro 2 memory table.
    var residentMemoryEstimateMB: Int?

    static let idle = DepthEngineRuntimeSnapshot()

    /// `S · 640×360 · GPU` — active (or planned) tier + function + backend tag.
    func summary(fallbackTier: DepthPro2ModelTier, fallbackFunction: DepthPro2ResolutionFunction) -> String {
        let tier = loadState.tier ?? fallbackTier
        let function = loadState.function ?? fallbackFunction
        return "\(tier.shortName) · \(function.label) · \(DepthPro2TierPolicy.backendLabel)"
    }

    /// Live, actionable runtime status line used on the Darkroom canvas chip.
    var compactStatusText: String {
        switch loadState {
        case .loading(let tier, _):
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .inferring(let tier, _, _):
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .loaded(let tier, _, _):
            if let ms = lastInferenceMs, ms.isFinite, ms >= 0 {
                return "Depth Pro 2 \(tier.shortName) · \(Int(ms.rounded())) ms"
            }
            return "Depth Pro 2 \(tier.shortName) · Ready"
        case .failed:
            return lastDepthSource == .avDepthData ? "AVDepthData" : "Fallback"
        case .unloaded:
            if let ms = lastInferenceMs, ms.isFinite, ms >= 0,
               lastDepthSource == .depthPro2Global || lastDepthSource == .depthPro2Tiled {
                return "Depth Pro 2 · \(Int(ms.rounded())) ms"
            }
            switch lastDepthSource ?? .heuristicFallback {
            case .avDepthData:
                return "AVDepthData"
            case .heuristicFallback:
                return "Fallback"
            case .depthPro2Tiled, .depthPro2Global:
                return "Depth Pro 2 · Ready"
            }
        }
    }

    var lastLoadTimeText: String {
        guard let ms = lastLoadMs, ms.isFinite, ms >= 0 else { return "—" }
        return "\(Int(ms.rounded())) ms"
    }

    var lastInferenceTimeText: String {
        guard let ms = lastInferenceMs, ms.isFinite, ms >= 0 else { return "—" }
        return "\(Int(ms.rounded())) ms"
    }

    var residentMemoryText: String {
        guard let mb = residentMemoryEstimateMB, mb > 0 else { return "—" }
        return "~\(mb) MB"
    }
}
