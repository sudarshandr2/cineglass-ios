import Foundation

/// Immutable runtime telemetry snapshot published by `DepthPro2CoreMLEstimator` to
/// `ModelInstallerModel`, `AppState`, and `DarkroomState`.
struct DepthEngineRuntimeSnapshot: Sendable, Equatable {
    var loadState: DepthEngineLoadState = .unloaded
    var lastLoadMs: Double?
    var lastInferenceMs: Double?
    var lastDepthSource: DepthSource?
    var lastOutputResolution: String?
    /// Exact Depth Pro 2 tier that produced the most recent metric depth map (persisted even
    /// after `unloadModel()` so the Darkroom badge can name the active tier).
    var lastTier: DepthPro2ModelTier?
    /// Exact input resolution function (`res_…`) used for the most recent inference.
    var lastFunction: DepthPro2ResolutionFunction?
    /// Approximate resident memory footprint from Apple's published Depth Pro 2 memory table.
    var residentMemoryEstimateMB: Int?

    static let idle = DepthEngineRuntimeSnapshot()

    /// `S · 640×360 · GPU` — active (or last recorded) tier + function + backend tag.
    func summary(fallbackTier: DepthPro2ModelTier, fallbackFunction: DepthPro2ResolutionFunction) -> String {
        let tier = loadState.tier ?? lastTier ?? fallbackTier
        let function = loadState.function ?? lastFunction ?? fallbackFunction
        return "\(tier.shortName) · \(function.label) · \(DepthPro2TierPolicy.backendLabel)"
    }

    /// Exact badge line for the active (or last recorded) Depth Pro 2 tier, input resolution and
    /// inference time: `Depth Pro 2 B · 1138×640 · 412 ms`.
    static func depthBadgeText(
        tier: DepthPro2ModelTier?,
        function: DepthPro2ResolutionFunction?,
        inferenceMs: Double?
    ) -> String {
        var parts: [String] = ["Depth Pro 2"]
        if let tier {
            parts[0] = "Depth Pro 2 \(tier.shortName)"
        }
        if let function {
            parts.append(function.label)
        }
        if let inferenceMs, inferenceMs.isFinite, inferenceMs >= 0 {
            parts.append("\(Int(inferenceMs.rounded())) ms")
        } else {
            parts.append("Ready")
        }
        return parts.joined(separator: " · ")
    }

    /// Recorded telemetry snapshot suitable for persisting inside a `DarkroomSession`. Fallback
    /// sources (`AVDepthData` / heuristic plane) never borrow Depth Pro 2 tier or inference ms.
    func recordedTelemetry(source: DepthSource? = nil) -> DepthSessionTelemetry? {
        guard let resolvedSource = source ?? lastDepthSource else { return nil }
        guard resolvedSource == .depthPro2Global || resolvedSource == .depthPro2Tiled else {
            return DepthSessionTelemetry(
                tier: nil,
                inputResolution: nil,
                inferenceMs: nil,
                source: resolvedSource
            )
        }
        return DepthSessionTelemetry(
            tier: loadState.tier ?? lastTier,
            inputResolution: loadState.function ?? lastFunction,
            inferenceMs: lastInferenceMs,
            source: resolvedSource
        )
    }

    /// Live, actionable runtime status line used on the Darkroom canvas chip.
    var compactStatusText: String {
        switch loadState {
        case .loading(let tier, let function), .inferring(let tier, let function, _):
            _ = function
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .loaded(let tier, let function, _):
            if let ms = lastInferenceMs, ms.isFinite, ms >= 0 {
                return Self.depthBadgeText(tier: tier, function: function, inferenceMs: ms)
            }
            return Self.depthBadgeText(tier: tier, function: function, inferenceMs: nil)
        case .failed:
            return lastDepthSource == .avDepthData ? "AVDepthData" : "Fallback"
        case .unloaded:
            if let ms = lastInferenceMs, ms.isFinite, ms >= 0,
               lastDepthSource == .depthPro2Global || lastDepthSource == .depthPro2Tiled {
                return Self.depthBadgeText(tier: lastTier, function: lastFunction, inferenceMs: ms)
            }
            switch lastDepthSource ?? .heuristicFallback {
            case .avDepthData:
                return "AVDepthData"
            case .heuristicFallback:
                return "Fallback"
            case .depthPro2Tiled, .depthPro2Global:
                return Self.depthBadgeText(tier: lastTier, function: lastFunction, inferenceMs: nil)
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

/// Persisted Darkroom depth-inference provenance: exact Depth Pro 2 tier, input resolution,
/// inference duration and resulting `DepthSource` for the cached `MetricDepthMap`.
struct DepthSessionTelemetry: Sendable, Codable, Equatable {
    var tier: DepthPro2ModelTier?
    var inputResolution: DepthPro2ResolutionFunction?
    var inferenceMs: Double?
    var source: DepthSource?

    /// Compact Darkroom badge line, e.g. `Depth Pro 2 H+ · 640×360 · 412 ms`; fallback sources
    /// render `AVDepthData` / `Fallback` instead of borrowing the Depth Pro 2 prefix.
    var badgeText: String {
        if source == .avDepthData { return "AVDepthData" }
        if source == .heuristicFallback { return "Fallback" }
        return DepthEngineRuntimeSnapshot.depthBadgeText(
            tier: tier,
            function: inputResolution,
            inferenceMs: inferenceMs
        )
    }

    /// `true` when this telemetry was produced by a real Depth Pro 2 pass (not the native
    /// AVDepthData / heuristic fallback).
    var isDepthPro2: Bool {
        source == .depthPro2Global || source == .depthPro2Tiled
    }
}
