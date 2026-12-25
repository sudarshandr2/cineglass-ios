import Foundation

/// The three selectable official Apple Depth Pro 2 CoreML packages from
/// `apple/DepthPro2-coreml`, each downloaded 1-tap file-by-file from the Hugging Face tree API.
enum DepthPro2ModelTier: String, CaseIterable, Codable, Sendable, Identifiable {
    /// 51 MB — Recommended on iPhone. 640×360 preview / 854×480 export (~1.5 GB peak).
    case s = "depthpro2-s_w4"
    /// 188 MB — Pro Quality for 10+ GB iPhones (including iPhone 17 Pro Max).
    case b = "depthpro2-b_w4"
    /// 891 MB — Experimental / High RAM (~4 GB+). Capped to 640×360 single-pass on iOS.
    case l = "depthpro2-l_w4"

    var id: String { rawValue }
    var modelID: String { rawValue }
    var packageDirectoryName: String { "\(rawValue).mlpackage" }
    var archiveFileName: String { "\(rawValue).mlpackage.zip" }

    /// Approximate on-disk download size in MB (Apple model card).
    var packageSizeMB: Int {
        switch self {
        case .s: 51
        case .b: 188
        case .l: 891
        }
    }

    /// Approximate total bytes used for progress fallback before the tree total is known.
    var approximateByteSize: Int64 {
        switch self {
        case .s: 52_953_390 // exact S package size verified against the Hugging Face tree
        case .b: 188_000_000
        case .l: 891_000_000
        }
    }

    var packageSizeLabel: String { "\(packageSizeMB) MB" }

    var shortName: String {
        switch self {
        case .s: "S"
        case .b: "B"
        case .l: "L"
        }
    }

    var displayName: String {
        switch self {
        case .s: "S · Fast"
        case .b: "B · Pro"
        case .l: "L · Ultra"
        }
    }

    var recommendationLabel: String {
        switch self {
        case .s: "51 MB · Recommended on iPhone"
        case .b: "188 MB · Pro Quality · 10+ GB iPhones"
        case .l: "891 MB · Experimental · High RAM ~4 GB+"
        }
    }

    var summary: String {
        switch self {
        case .s:
            "Recommended on iPhone. 51 MB fast tier — 640×360 for sub-second Interactive Preview and 854×480 single-pass for Full Export (~1.5 GB peak)."
        case .b:
            "Pro Quality for 10+ GB iPhones (e.g. iPhone 17 Pro Max). 188 MB — 640×360 Interactive Preview and 854×480 single-pass Full Export; never auto-selects 1280×720 or multi-tile on iOS."
        case .l:
            "Experimental high-RAM (~4 GB+) 891 MB tier. Strictly capped to 640×360 single-pass on iOS to avoid jetsam/OOM (Apple: ~18 GB at 1280×720)."
        }
    }

    /// Minimum physical RAM Apple recommends for this package at safe resolution.
    var minimumRecommendedRAMGB: Double {
        switch self {
        case .s: 6
        case .b: 8
        case .l: 12
        }
    }

    /// High-RAM warning label for the experimental L package (`nil` for S / B).
    var highRAMWarning: String? {
        switch self {
        case .s, .b: nil
        case .l: "High RAM (~4 GB+) — experimental. Capped to 640×360 single-pass on iOS."
        }
    }

    /// Name used by the tree-listing URL and the `.mlmodelc` destination (`<modelID>.mlmodelc`).
    var huggingFaceDirectoryName: String { packageDirectoryName }

    /// Recursive Hugging Face tree API URL for this package (public, unauthenticated JSON).
    var huggingFaceTreeURLString: String {
        "https://huggingface.co/api/models/\(ModelManifest.depthPro2HFRepositoryID)/tree/\(ModelManifest.depthPro2HFRevision)/\(packageDirectoryName)?recursive=true"
    }

    var huggingFaceTreeURL: URL? {
        URL(string: huggingFaceTreeURLString)
    }

    /// Resolves a tier from a manifest model id or package directory name.
    static func from(modelID: String) -> DepthPro2ModelTier? {
        let normalized = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Longest raw value first so `depthpro2-s_w4` is not shadowed by a shorter prefix.
        for tier in allCases.sorted(by: { $0.rawValue.count > $1.rawValue.count }) {
            if normalized.contains(tier.rawValue) {
                return tier
            }
        }
        return nil
    }
}

/// Multi-resolution CoreML functions bundled inside every official Depth Pro 2 package
/// (`res_<W>x<H>`, output depth has the same width × height).
enum DepthPro2ResolutionFunction: String, CaseIterable, Codable, Sendable, Identifiable {
    case res1280x720 = "res_1280x720"
    case res1138x640 = "res_1138x640"
    case res896x512 = "res_896x512"
    case res854x480 = "res_854x480"
    case res640x360 = "res_640x360"

    var id: String { rawValue }
    var functionName: String { rawValue }

    var width: Int {
        switch self {
        case .res1280x720: 1280
        case .res1138x640: 1138
        case .res896x512: 896
        case .res854x480: 854
        case .res640x360: 640
        }
    }

    var height: Int {
        switch self {
        case .res1280x720: 720
        case .res1138x640: 640
        case .res896x512: 512
        case .res854x480: 480
        case .res640x360: 360
        }
    }

    var pixelCount: Int { width * height }
    var label: String { "\(width)×\(height)" }

    /// Resolution ordering rank (higher = more pixels per pass).
    var resolutionRank: Int { pixelCount }

    /// Highest-resolution function first, default `res_854x480` last.
    static let orderedHighToLow: [DepthPro2ResolutionFunction] = [
        .res1280x720, .res1138x640, .res896x512, .res854x480, .res640x360
    ]

    /// Next lower resolution function (for memory step-down).
    var steppedDown: DepthPro2ResolutionFunction {
        switch self {
        case .res1280x720: .res1138x640
        case .res1138x640: .res896x512
        case .res896x512: .res854x480
        case .res854x480: .res640x360
        case .res640x360: .res640x360
        }
    }
}

/// Depth estimation effort: Interactive Preview (`standard`, 15 s watchdog) vs. Full Export
/// (`ultraExport`, 35 s watchdog).
enum DepthPro2QualityMode: String, Sendable, Codable {
    case standard
    case ultraExport
}

/// User-selectable Depth Resolution persisted in the Model Installer alongside the active tier.
///
/// `Auto (Fast)` lets `DepthPro2TierPolicy` pick the memory-safe 640×360 preview / 854×480 export
/// defaults. `res_1280x720` and `res_1138x640` are intentionally not offered: Apple documents
/// ~5 GB (S) and ~18 GB (L) at 1280×720, which OOMs/jetsams physical iPhones.
enum DepthPro2ResolutionPreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case res640x360 = "res_640x360"
    case res854x480 = "res_854x480"
    case res896x512 = "res_896x512"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: "Auto (Fast)"
        case .res640x360: "640×360 (Fastest)"
        case .res854x480: "854×480 (Balanced)"
        case .res896x512: "896×512 (Sharp)"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: "AUTO"
        case .res640x360: "640×360"
        case .res854x480: "854×480"
        case .res896x512: "896×512"
        }
    }

    /// Explicit function override; `nil` for `.auto`.
    var function: DepthPro2ResolutionFunction? {
        switch self {
        case .auto: nil
        case .res640x360: .res640x360
        case .res854x480: .res854x480
        case .res896x512: .res896x512
        }
    }

    /// Inverse lookup from a persisted function name (unknown values fall back to `.auto`).
    init(function: DepthPro2ResolutionFunction?) {
        switch function {
        case .res640x360: self = .res640x360
        case .res854x480: self = .res854x480
        case .res896x512: self = .res896x512
        default: self = .auto
        }
    }
}

/// Fully resolved Depth Pro 2 execution plan for one device / model / effort combination.
struct DepthPro2ExecutionPlan: Sendable, Equatable {
    let tier: DepthPro2ModelTier
    let function: DepthPro2ResolutionFunction
    /// Tile grid side: always `1` (single-pass) on iOS — multi-tile is never auto-selected.
    let tileGridSide: Int
    /// Always `.cpuAndGPU` on iOS; `.all` stalls ANE compilation on stateful `w4` graphs.
    let computeBackend: DepthPro2ComputeBackend
    /// Legacy flag mirror (`false` because `.all` is never requested).
    let computeUnitsAll: Bool

    var isSinglePass: Bool { tileGridSide <= 1 }
    var resolutionLabel: String { function.label }
}

/// CoreML compute backend used for Depth Pro 2. Apple's official runtime uses `.cpuAndGPU`
/// (with `allowLowPrecisionAccumulationOnGPU = true`); `.all` stalls ANE compilation of the
/// stateful `w4` transformer graphs on iOS.
enum DepthPro2ComputeBackend: String, Sendable, Equatable {
    case cpuAndGPU

    /// Compact badge (`GPU`).
    var shortLabel: String { "GPU" }
    var displayName: String { "CPU+GPU" }
}

/// Hardware-aware, memory-safe Depth Pro 2 resolution + tiling policy for physical iPhones.
///
/// Apple's `apple/DepthPro2-coreml` memory table is the source of truth:
/// * **S (51 MB)**: ~1.5 GB at 854×480, ~5 GB at 1280×720.
/// * **B (188 MB)**: ~4 GB at 854×480, ~10+ GB at 1280×720.
/// * **L (891 MB)**: ~4 GB at 854×480, ~18 GB at 1280×720.
///
/// Stage 9A.1 replaces every unsafe `res_1280x720` / multi-tile default with:
/// * **S / B — Interactive Preview**: `res_640x360` (sub-second).
/// * **S / B — Full Export**: `res_854x480` single-pass (~1.5–4 GB peak).
/// * **L**: strictly `res_640x360` single-pass (high-RAM warning surfaced in the installer).
/// * Explicit user picker overrides (`854×480`, `896×512`) are single-pass and capped at
///   `896×512`; `res_1280x720` / `res_1138x640` are never auto-selected.
enum DepthPro2TierPolicy {
    static let bytesPerGigabyte: Double = 1_000_000_000.0
    /// 10 GB physical RAM threshold (decimal GB; the 11.4 GB iPhone 17 Pro Max passes).
    static let highRAMThresholdBytes: UInt64 = 10_000_000_000
    /// 8 GB physical RAM threshold.
    static let midRAMThresholdBytes: UInt64 = 8_000_000_000
    /// L-model safe cap threshold.
    static let largeModelCapBytes: UInt64 = 16_000_000_000

    /// Largest function the iOS picker / auto policy may ever select.
    static let maximumIOSFunction: DepthPro2ResolutionFunction = .res896x512
    /// Interactive Preview default on S / B.
    static let interactivePreviewFunction: DepthPro2ResolutionFunction = .res640x360
    /// Full Export default on S / B.
    static let fullExportFunction: DepthPro2ResolutionFunction = .res854x480
    /// Strict L-tier cap on iOS.
    static let largeModelCappedFunction: DepthPro2ResolutionFunction = .res640x360
    /// Backend badge used in the runtime card (`S · 854×480 · GPU`).
    static let backendLabel = DepthPro2ComputeBackend.cpuAndGPU.shortLabel

    static func ramGB(forPhysicalMemoryBytes bytes: UInt64) -> Double {
        Double(bytes) / bytesPerGigabyte
    }

    /// Recommended package: **S** (51 MB, Recommended on iPhone) on every iPhone. B stays opt-in
    /// Pro Quality for 10+ GB devices; L stays opt-in Experimental.
    static func recommendedTier(forPhysicalMemoryBytes bytes: UInt64) -> DepthPro2ModelTier {
        _ = bytes
        return .s
    }

    /// Memory-tier step-down applied when `MemoryBudgetMonitor` reports low available memory.
    static func steppedDownFunction(
        _ function: DepthPro2ResolutionFunction,
        memoryTier: DepthQualityTier
    ) -> DepthPro2ResolutionFunction {
        switch memoryTier {
        case .full3x3:
            return function
        case .reduced2x2:
            return function == .res896x512 ? .res854x480 : function
        case .singlePass:
            return .res640x360
        }
    }

    /// Optimal resolution function for a tier, effort, persisted picker preference, and
    /// available-memory tier. Pure and deterministic (unit-tested on Windows and Simulator).
    static func preferredFunction(
        forPhysicalMemoryBytes bytes: UInt64,
        tier: DepthPro2ModelTier = .b,
        qualityMode: DepthPro2QualityMode = .standard,
        memoryTier: DepthQualityTier = .full3x3,
        preference: DepthPro2ResolutionPreference = .auto
    ) -> DepthPro2ResolutionFunction {
        _ = bytes
        // L is strictly capped to 640×360 single-pass on iOS (Apple: ~4 GB+ / ~18 GB at 1280×720).
        if tier == .l {
            return largeModelCappedFunction
        }
        let base: DepthPro2ResolutionFunction
        if let explicit = preference.function,
           explicit.resolutionRank <= maximumIOSFunction.resolutionRank {
            base = explicit
        } else {
            switch qualityMode {
            case .standard:
                base = interactivePreviewFunction
            case .ultraExport:
                base = fullExportFunction
            }
        }
        return steppedDownFunction(base, memoryTier: memoryTier)
    }

    /// Interactive Preview function for the picker card.
    static func previewFunction(
        tier: DepthPro2ModelTier,
        preference: DepthPro2ResolutionPreference = .auto,
        memoryTier: DepthQualityTier = .full3x3
    ) -> DepthPro2ResolutionFunction {
        preferredFunction(
            forPhysicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            tier: tier,
            qualityMode: .standard,
            memoryTier: memoryTier,
            preference: preference
        )
    }

    /// Full Export function for the picker card.
    static func exportFunction(
        tier: DepthPro2ModelTier,
        preference: DepthPro2ResolutionPreference = .auto,
        memoryTier: DepthQualityTier = .full3x3
    ) -> DepthPro2ResolutionFunction {
        preferredFunction(
            forPhysicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            tier: tier,
            qualityMode: .ultraExport,
            memoryTier: memoryTier,
            preference: preference
        )
    }

    /// Tile grid side is always `1` (single-pass) on iOS — no multi-tile auto-selection.
    static func tileGridSide(
        forPhysicalMemoryBytes bytes: UInt64,
        tier: DepthPro2ModelTier,
        qualityMode: DepthPro2QualityMode,
        memoryTier: DepthQualityTier
    ) -> Int {
        _ = bytes
        _ = tier
        _ = qualityMode
        _ = memoryTier
        return 1
    }

    /// Complete execution plan for the current device / tier / preference / memory snapshot.
    static func executionPlan(
        tier: DepthPro2ModelTier,
        forPhysicalMemoryBytes bytes: UInt64,
        qualityMode: DepthPro2QualityMode = .standard,
        memoryTier: DepthQualityTier = .full3x3,
        preference: DepthPro2ResolutionPreference = .auto
    ) -> DepthPro2ExecutionPlan {
        let function = preferredFunction(
            forPhysicalMemoryBytes: bytes,
            tier: tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier,
            preference: preference
        )
        return DepthPro2ExecutionPlan(
            tier: tier,
            function: function,
            tileGridSide: 1,
            computeBackend: .cpuAndGPU,
            computeUnitsAll: false
        )
    }

    /// Approximate resident memory footprint in MB from Apple's published anchors:
    /// S 1.5 GB @854×480 / 5 GB @1280×720; B ≈ 4 GB @854×480 / 10.5 GB @1280×720;
    /// L 4 GB @854×480 / 18 GB @1280×720; intermediate functions scaled by pixel count.
    static func residentMemoryEstimateMB(
        tier: DepthPro2ModelTier,
        function: DepthPro2ResolutionFunction
    ) -> Int {
        let anchor854: Double
        let anchor1280: Double
        switch tier {
        case .s:
            anchor854 = 1_500
            anchor1280 = 5_000
        case .b:
            anchor854 = 4_000
            anchor1280 = 10_500
        case .l:
            anchor854 = 4_000
            anchor1280 = 18_000
        }
        let pixels854x480 = Double(DepthPro2ResolutionFunction.res854x480.pixelCount)
        let pixels1280x720 = Double(DepthPro2ResolutionFunction.res1280x720.pixelCount)
        let pixels = Double(function.pixelCount)
        let estimate: Double
        if pixels <= pixels854x480 {
            estimate = anchor854 * (pixels / pixels854x480)
        } else if pixels >= pixels1280x720 {
            estimate = anchor1280
        } else {
            let fraction = (pixels - pixels854x480) / (pixels1280x720 - pixels854x480)
            estimate = anchor854 + (anchor1280 - anchor854) * fraction
        }
        return max(Int(estimate.rounded()), 1)
    }

    /// Human-readable summary of a tier's iOS-safe defaults for the installer chrome.
    static func defaultResolutionSummary(
        tier: DepthPro2ModelTier,
        preference: DepthPro2ResolutionPreference = .auto,
        memoryTier: DepthQualityTier = .full3x3
    ) -> String {
        let preview = previewFunction(tier: tier, preference: preference, memoryTier: memoryTier)
        let export = exportFunction(tier: tier, preference: preference, memoryTier: memoryTier)
        if preview == export {
            return "\(preview.label) single-pass"
        }
        return "Preview \(preview.label) · Export \(export.label)"
    }

    /// Picks the best function actually available in a loaded model package, falling back toward
    /// the default `res_854x480` when a function is missing from the package.
    static func resolvedAvailableFunction(
        preferred: DepthPro2ResolutionFunction,
        available: [DepthPro2ResolutionFunction]
    ) -> DepthPro2ResolutionFunction? {
        let order: [DepthPro2ResolutionFunction] = DepthPro2ResolutionFunction.orderedHighToLow
            .filter { $0.resolutionRank <= preferred.resolutionRank }
        if let match = order.first(where: { available.contains($0) }) {
            return match
        }
        if available.contains(.res854x480) { return .res854x480 }
        return available.first
    }
}
