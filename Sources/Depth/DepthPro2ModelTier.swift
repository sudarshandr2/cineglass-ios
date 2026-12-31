import Foundation

/// The four selectable official Apple Depth Pro 2 CoreML packages from
/// `apple/DepthPro2-coreml`, each downloaded 1-tap file-by-file from the Hugging Face tree API,
/// plus one shared `depthpro2-fov` head reused across every tier.
enum DepthPro2ModelTier: String, CaseIterable, Codable, Sendable, Identifiable {
    /// 51 MB — Recommended on iPhone. 640×360 preview / 854×480 export (~1.5 GB peak).
    case s = "depthpro2-s_w4"
    /// 188 MB — Pro Quality for 10+ GB iPhones (including iPhone 17 Pro Max).
    case b = "depthpro2-b_w4"
    /// 891 MB — Experimental / High RAM (~4 GB+).
    case l = "depthpro2-l_w4"
    /// 1.6 GB — H+ Maximum Quality / Very High RAM (~8 GB+).
    case h = "depthpro2-h_w4"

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
        case .h: 1600
        }
    }

    /// Compact size label; H+ is labelled in GB as on Apple's model card.
    var packageSizeLabel: String {
        switch self {
        case .h: "1.6 GB"
        case .s, .b, .l: "\(packageSizeMB) MB"
        }
    }

    var shortName: String {
        switch self {
        case .s: "S"
        case .b: "B"
        case .l: "L"
        case .h: "H+"
        }
    }

    var displayName: String {
        switch self {
        case .s: "S · Fast"
        case .b: "B · Pro"
        case .l: "L · Ultra"
        case .h: "H+ · Max"
        }
    }

    var recommendationLabel: String {
        switch self {
        case .s: "51 MB · Recommended on iPhone"
        case .b: "188 MB · Pro Quality · 10+ GB iPhones"
        case .l: "891 MB · Experimental · High RAM ~4 GB+"
        case .h: "1.6 GB · Max Quality · High RAM ~8 GB+"
        }
    }

    var summary: String {
        switch self {
        case .s:
            "Recommended on iPhone. 51 MB fast tier — 640×360 auto preview and 854×480 single-pass export across all five resolution buckets (~1.5 GB peak)."
        case .b:
            "Pro Quality for 10+ GB iPhones (e.g. iPhone 17 Pro Max). 188 MB — auto previews at 640×360 and exports at 854×480; any of the five resolution buckets can be selected explicitly."
        case .l:
            "Experimental high-RAM (~4 GB+) 891 MB tier. Auto mode stays at 640×360 single-pass; explicit higher buckets step down under memory pressure to avoid jetsam."
        case .h:
            "H+ Maximum Quality / 1.6 GB weights. Auto mode stays at 640×360 single-pass on iOS; explicit 1138×640 or 1280×720 buckets need a high-memory device and step down under memory pressure."
        }
    }

    /// High-RAM warning label for the experimental L tier and H+ maximum tier (`nil` for S / B).
    var highRAMWarning: String? {
        switch self {
        case .s, .b:
            return nil
        case .l:
            return "High RAM (~4 GB+) — experimental. Auto mode uses 640×360; higher buckets step down to fit the 55% device RAM budget."
        case .h:
            return "Very high RAM (~8 GB+, 1.6 GB weights) — maximum quality. Auto mode uses 640×360; higher buckets step down to fit the 55% device RAM budget."
        }
    }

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

/// Shared `depthpro2-fov` field-of-view head (`depthpro2-fov_512x896.mlpackage`, 91 MB).
///
/// One single package is installed once in `Application Support/CineGlass/Models/DepthPro2/` and reused by
/// every depth tier (`S` / `B` / `L` / `H+`) for the rare frames whose EXIF focal length is absent;
/// it is never duplicated inside each depth package.
struct DepthPro2FOVModel: Sendable, Equatable, Identifiable {
    static let shared = DepthPro2FOVModel()

    let id = "depthpro2-fov_512x896"
    let modelID = "depthpro2-fov_512x896"
    let packageDirectoryName = "depthpro2-fov_512x896.mlpackage"
    let archiveFileName = "depthpro2-fov_512x896.mlpackage.zip"
    let packageSizeMB = 91
    /// CoreML `frame` input shape: `(1, 3, 512, 896)` (H × W).
    let inputHeight = 512
    let inputWidth = 896

    var packageSizeLabel: String { "\(packageSizeMB) MB" }

    /// Recursive Hugging Face tree API URL for the shared FOV head package.
    var huggingFaceTreeURLString: String {
        "https://huggingface.co/api/models/\(ModelManifest.depthPro2HFRepositoryID)/tree/\(ModelManifest.depthPro2HFRevision)/\(packageDirectoryName)?recursive=true"
    }

    var huggingFaceTreeURL: URL? {
        URL(string: huggingFaceTreeURLString)
    }

    var summary: String {
        "Shared 91 MB field-of-view head (896×512, 16:9). Estimates camera focal length when EXIF is missing; one install is reused by S, B, L and H+."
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
}

/// Depth estimation effort: Interactive Preview (`standard`, 15 s watchdog) vs. Full Export
/// (`ultraExport`, 35 s watchdog).
enum DepthPro2QualityMode: String, Sendable, Codable {
    case standard
    case ultraExport
}

/// User-selectable Depth Resolution persisted in the Model Installer alongside the active tier.
///
/// `Auto (Safe)` lets `DepthPro2TierPolicy` pick memory-safe defaults (640×360 preview / 854×480
/// export on S/B, 640×360 single-pass auto on L/H+). The **five resolution presets** mirror the
/// five official CoreML functions (`res_640x360` → `res_1280x720`) and can each be selected
/// explicitly; `DepthQualityTier` step-down still protects against low-memory pressure.
enum DepthPro2ResolutionPreference: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case res640x360 = "res_640x360"
    case res854x480 = "res_854x480"
    case res896x512 = "res_896x512"
    case res1138x640 = "res_1138x640"
    case res1280x720 = "res_1280x720"

    var id: String { rawValue }

    /// The five explicit resolution buckets ordered from fast preview to full high-detail.
    static let presets: [DepthPro2ResolutionPreference] = [
        .res640x360, .res854x480, .res896x512, .res1138x640, .res1280x720
    ]

    var displayName: String {
        switch self {
        case .auto: "Auto (Safe)"
        case .res640x360: "640×360 · Fast"
        case .res854x480: "854×480 · Balanced"
        case .res896x512: "896×512 · Sharp"
        case .res1138x640: "1138×640 · High"
        case .res1280x720: "1280×720 · Max"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: "AUTO"
        case .res640x360: "640×360"
        case .res854x480: "854×480"
        case .res896x512: "896×512"
        case .res1138x640: "1138×640"
        case .res1280x720: "1280×720"
        }
    }

    /// Explicit function override; `nil` for `.auto`.
    var function: DepthPro2ResolutionFunction? {
        switch self {
        case .auto: nil
        case .res640x360: .res640x360
        case .res854x480: .res854x480
        case .res896x512: .res896x512
        case .res1138x640: .res1138x640
        case .res1280x720: .res1280x720
        }
    }

    /// Inverse lookup from a persisted function name (unknown values fall back to `.auto`).
    init(function: DepthPro2ResolutionFunction?) {
        switch function {
        case .res640x360: self = .res640x360
        case .res854x480: self = .res854x480
        case .res896x512: self = .res896x512
        case .res1138x640: self = .res1138x640
        case .res1280x720: self = .res1280x720
        default: self = .auto
        }
    }

    init(persistedRawValue raw: String) {
        if let exact = DepthPro2ResolutionPreference(rawValue: raw) {
            self = exact
        } else if let function = DepthPro2ResolutionFunction(rawValue: raw) {
            self = DepthPro2ResolutionPreference(function: function)
        } else {
            self = .auto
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
/// Apple's `apple/DepthPro2-coreml` memory table plus iPhone 17 Pro Max telemetry:
/// * **S (51 MB)**: ~1.5 GB at 854×480, ~5 GB at 1280×720.
/// * **B (188 MB)**: measured ~900 MB delta at 854×480 (~2.4 GB at 1280×720); the old
///   ~4 GB Apple desktop figure caused false step-down on 6.4 GB available-RAM iPhones.
/// * **L (891 MB)**: ~4 GB at 854×480, ~18 GB at 1280×720.
/// * **H+ (1.6 GB)**: extrapolated from the larger weights (~7.6 GB at 854×480, ~32 GB at 1280×720).
///
/// Auto mode remains conservative:
/// * **S / B**: `res_640x360` Interactive Preview, `res_854x480` single-pass Full Export.
/// * **L / H+**: `res_640x360` single-pass in auto mode (high-RAM warning surfaced in installer).
/// * **Five explicit resolution presets** (`640×360` → `1280×720`) are all selectable; a
///   `DepthQualityTier` step-down still runs under low-memory pressure (`singlePass` → 640×360).
enum DepthPro2TierPolicy {
    static let bytesPerGigabyte: Double = 1_000_000_000.0

    /// Interactive Preview default on S / B.
    static let interactivePreviewFunction: DepthPro2ResolutionFunction = .res640x360
    /// Full Export default on S / B.
    static let fullExportFunction: DepthPro2ResolutionFunction = .res854x480
    /// Safe auto-mode cap for the large L / H+ tiers on iOS.
    static let largeModelCappedFunction: DepthPro2ResolutionFunction = .res640x360
    /// Backend badge used in the runtime card (`S · 854×480 · GPU`).
    static let backendLabel = DepthPro2ComputeBackend.cpuAndGPU.shortLabel
    /// Conservative share of physical RAM one Depth Pro 2 pass may reserve on iOS before the
    /// resolution bucket steps down (protects against Jetsam/OOM, especially for L / H+ and the
    /// 1138×640 / 1280×720 buckets).
    static let maximumResidentMemoryFraction: Double = 0.55

    static func ramGB(forPhysicalMemoryBytes bytes: UInt64) -> Double {
        Double(bytes) / bytesPerGigabyte
    }

    /// Recommended package: **S** (51 MB, Recommended on iPhone) on every iPhone. B stays opt-in
    /// Pro Quality, L opt-in Experimental, H+ opt-in Max Quality.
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
            switch function {
            case .res1280x720: return .res1138x640
            case .res1138x640: return .res896x512
            case .res896x512: return .res854x480
            case .res854x480, .res640x360: return function
            }
        case .singlePass:
            return .res640x360
        }
    }

    /// Resident-memory budget in MB for one Depth Pro 2 pass on a device with `bytes` physical RAM
    /// (`55 %` of physical bytes; resident estimates use decimal MB).
    static func residentMemoryBudgetMB(forPhysicalMemoryBytes bytes: UInt64) -> Int {
        let budget = Double(bytes) / 1_000_000.0 * maximumResidentMemoryFraction
        return max(Int(budget.isFinite ? budget.rounded() : 512), 512)
    }

    /// Steps `function` down the resolution ladder until its estimated resident footprint fits the
    /// device memory budget (`≤ 55 %` of physical RAM), never above the requested bucket.
    static func memorySafeFunction(
        _ function: DepthPro2ResolutionFunction,
        tier: DepthPro2ModelTier,
        forPhysicalMemoryBytes bytes: UInt64
    ) -> DepthPro2ResolutionFunction {
        let budget = residentMemoryBudgetMB(forPhysicalMemoryBytes: bytes)
        let descending = DepthPro2ResolutionFunction.orderedHighToLow
        guard let start = descending.firstIndex(of: function) else { return function }
        for candidate in descending[start...] {
            if residentMemoryEstimateMB(tier: tier, function: candidate) <= budget {
                return candidate
            }
        }
        return .res640x360
    }

    /// Optimal resolution function for a tier, effort, persisted picker preference, and
    /// available-memory tier. Pure and deterministic (unit-tested on Windows and Simulator).
    ///
    /// All five resolution presets are selectable on every tier, but an explicit or automatic
    /// bucket steps down when its estimated resident footprint exceeds the device RAM budget
    /// (e.g. B/L/H+ `1280×720` on an 11.4 GB iPhone stays within the 55 % budget), preventing
    /// CoreML Jetsam kills while still allowing full high-detail inference on capable devices.
    static func preferredFunction(
        forPhysicalMemoryBytes bytes: UInt64,
        tier: DepthPro2ModelTier = .b,
        qualityMode: DepthPro2QualityMode = .standard,
        memoryTier: DepthQualityTier = .full3x3,
        preference: DepthPro2ResolutionPreference = .auto
    ) -> DepthPro2ResolutionFunction {
        let base: DepthPro2ResolutionFunction
        if let explicit = preference.function {
            // All five resolution presets are explicitly selectable on every tier.
            base = explicit
        } else if tier == .l || tier == .h {
            // Auto mode keeps the large L / H+ tiers on the memory-safe 640×360 bucket.
            base = largeModelCappedFunction
        } else {
            switch qualityMode {
            case .standard:
                base = interactivePreviewFunction
            case .ultraExport:
                base = fullExportFunction
            }
        }
        let stepped = steppedDownFunction(base, memoryTier: memoryTier)
        return memorySafeFunction(stepped, tier: tier, forPhysicalMemoryBytes: bytes)
    }

    /// Fully resolved function including the live available-memory step-down applied by
    /// `DepthPro2CoreMLEstimator.loadModelIfNeeded` (the estimator uses the same fitting helper).
    /// Used by the Settings header/picker and by Darkroom's export depth-upgrade decision so the
    /// displayed bucket always matches the bucket the estimator actually resolves.
    static func resolvedFunction(
        tier: DepthPro2ModelTier,
        qualityMode: DepthPro2QualityMode,
        preference: DepthPro2ResolutionPreference,
        physicalMemoryBytes: UInt64,
        availableBytes: UInt64,
        memoryTier: DepthQualityTier
    ) -> DepthPro2ResolutionFunction {
        let desired = preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier,
            preference: preference
        )
        return DepthPro2CoreMLEstimator.memoryFittedFunction(
            desired,
            tier: tier,
            availableBytes: availableBytes
        ) ?? .res640x360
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

    /// Approximate resident memory footprint in MB from Apple's published anchors plus
    /// iPhone 17 Pro Max telemetry:
    /// S 1.5 GB @854×480 / 5 GB @1280×720; B ~900 MB @854×480 / ~2.4 GB @1280×720 (measured
    /// ~884 MB delta at 854×480 on iPhone 17 Pro Max); L 4 GB @854×480 / 18 GB @1280×720;
    /// H+ (~1.96× L weights) extrapolated to ~7.6 GB @854×480 / ~32 GB @1280×720; intermediate
    /// functions scaled by pixel count.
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
            anchor854 = 900
            anchor1280 = 2_400
        case .l:
            anchor854 = 4_000
            anchor1280 = 18_000
        case .h:
            anchor854 = 7_600
            anchor1280 = 32_000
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

    /// Human-readable summary of a tier's iOS-safe auto defaults for the installer chrome.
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
