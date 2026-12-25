import Foundation

/// The three selectable official Apple Depth Pro 2 CoreML packages from
/// `apple/DepthPro2-coreml`, each downloaded 1-tap file-by-file from the Hugging Face tree API.
enum DepthPro2ModelTier: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Fast / 6 GB iPhones.
    case s = "depthpro2-s_w4"
    /// Pro Recommended for 8–12 GB iPhones (including iPhone 17 Pro Max).
    case b = "depthpro2-b_w4"
    /// Ultra / maximum edge fidelity on 12 GB Pro Max devices.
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
        case .s: "6 GB iPhones"
        case .b: "8–12 GB · Recommended"
        case .l: "12 GB Pro Max · Max fidelity"
        }
    }

    var summary: String {
        switch self {
        case .s: "Lightest and fastest — ideal for 6 GB iPhones. 51 MB download."
        case .b: "Pro Recommended balance of edge fidelity and memory for 8–12 GB iPhones such as iPhone 17 Pro Max. 188 MB download."
        case .l: "Ultra model with maximum edge fidelity for 12 GB Pro Max devices. 891 MB download and noticeably higher memory use."
        }
    }

    /// Minimum physical RAM Apple recommends for this package at default resolution.
    var minimumRecommendedRAMGB: Double {
        switch self {
        case .s: 6
        case .b: 8
        case .l: 12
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

/// Depth estimation effort: regular capture vs. Ultra Export mode.
enum DepthPro2QualityMode: String, Sendable, Codable {
    case standard
    case ultraExport
}

/// Fully resolved Depth Pro 2 execution plan for one device / model / effort combination.
struct DepthPro2ExecutionPlan: Sendable, Equatable {
    let tier: DepthPro2ModelTier
    let function: DepthPro2ResolutionFunction
    /// Tile grid side: `1` = single pass (global baseline only), `2` = 2×2 sequential tiles.
    let tileGridSide: Int
    /// Always `true`: every CoreML prediction runs with `MLModelConfiguration.computeUnits == .all`
    /// (16-core Neural Engine + GPU Neural Accelerators + CPU).
    let computeUnitsAll: Bool

    var isSinglePass: Bool { tileGridSide <= 1 }
    var resolutionLabel: String { function.label }
}

/// Hardware-aware Depth Pro 2 model + resolution + tiling policy (`MemoryBudgetMonitor` tiers).
///
/// Pure, deterministic functions so the tier rules are unit-testable on Windows and in CI:
/// * **10+ GB RAM** (e.g. 11.4 GB iPhone 17 Pro Max): `res_1280x720` single-pass by default
///   (2.25× more pixels per pass and 3–4× faster than 3×3 `854×480` tiling); `res_1138x640`
///   2×2 tiled in Ultra Export mode.
/// * **8–9.9 GB RAM**: `res_896x512` single-pass (2×2 tiled in Ultra Export).
/// * **6–7.9 GB RAM**: `res_854x480` with safe memory tiering (2×2 tiles only when available
///   memory allows; single pass under pressure).
/// * The optional L model is capped at `res_1138x640` under 16 GB RAM so its heavier weights
///   (Apple: ~18 GB at 1280×720) do not trigger jetsam.
enum DepthPro2TierPolicy {
    static let bytesPerGigabyte: Double = 1_000_000_000.0
    /// 10 GB physical RAM threshold (decimal GB; the 11.4 GB iPhone 17 Pro Max passes).
    static let highRAMThresholdBytes: UInt64 = 10_000_000_000
    /// 8 GB physical RAM threshold.
    static let midRAMThresholdBytes: UInt64 = 8_000_000_000
    /// L-model safe cap threshold.
    static let largeModelCapBytes: UInt64 = 16_000_000_000

    static func ramGB(forPhysicalMemoryBytes bytes: UInt64) -> Double {
        Double(bytes) / bytesPerGigabyte
    }

    /// Recommended package: B (188 MB, Pro Recommended) on 10+ GB devices like the 11.4 GB
    /// iPhone 17 Pro Max; S (51 MB, Fast) on 6–8 GB devices. L stays opt-in "Ultra".
    static func recommendedTier(forPhysicalMemoryBytes bytes: UInt64) -> DepthPro2ModelTier {
        bytes >= highRAMThresholdBytes ? .b : .s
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
            // One step down from 1280×720 is 1138×640; otherwise keep the RAM-class function.
            return function == .res1280x720 ? .res1138x640 : function
        case .singlePass:
            // Under real memory pressure always fall back to the compact 854×480 single pass.
            return function.resolutionRank > DepthPro2ResolutionFunction.res854x480.resolutionRank
                ? .res854x480
                : function
        }
    }

    /// Optimal resolution function for a RAM class, model tier, effort, and available-memory tier.
    static func preferredFunction(
        forPhysicalMemoryBytes bytes: UInt64,
        tier: DepthPro2ModelTier = .b,
        qualityMode: DepthPro2QualityMode = .standard,
        memoryTier: DepthQualityTier = .full3x3
    ) -> DepthPro2ResolutionFunction {
        let ram = ramGB(forPhysicalMemoryBytes: bytes)
        var function: DepthPro2ResolutionFunction
        switch ram {
        case 10.0...:
            if qualityMode == .ultraExport {
                function = .res1138x640
            } else {
                function = .res1280x720
            }
        case 8.0..<10.0:
            function = .res896x512
        default:
            function = .res854x480
        }
        // The L package is far heavier per pixel: cap it below 16 GB physical RAM.
        if tier == .l, bytes < largeModelCapBytes, function.resolutionRank > DepthPro2ResolutionFunction.res1138x640.resolutionRank {
            function = .res1138x640
        }
        return steppedDownFunction(function, memoryTier: memoryTier)
    }

    /// Tile grid side: 10+ GB standard = single pass; Ultra Export = 2×2 sequential tiles;
    /// 8+ GB Ultra Export = 2×2; 6–8 GB only tiles when available memory is full and the model is S.
    static func tileGridSide(
        forPhysicalMemoryBytes bytes: UInt64,
        tier: DepthPro2ModelTier,
        qualityMode: DepthPro2QualityMode,
        memoryTier: DepthQualityTier
    ) -> Int {
        if memoryTier == .singlePass { return 1 }
        let ram = ramGB(forPhysicalMemoryBytes: bytes)
        if ram >= 10.0 {
            return qualityMode == .ultraExport && memoryTier == .full3x3 ? 2 : 1
        }
        if ram >= 8.0 {
            return qualityMode == .ultraExport && memoryTier == .full3x3 ? 2 : 1
        }
        return (memoryTier == .full3x3 && tier == .s) ? 2 : 1
    }

    /// Complete execution plan for the current device / tier / available-memory snapshot.
    static func executionPlan(
        tier: DepthPro2ModelTier,
        forPhysicalMemoryBytes bytes: UInt64,
        qualityMode: DepthPro2QualityMode = .standard,
        memoryTier: DepthQualityTier = .full3x3
    ) -> DepthPro2ExecutionPlan {
        let function = preferredFunction(
            forPhysicalMemoryBytes: bytes,
            tier: tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier
        )
        var grid = tileGridSide(
            forPhysicalMemoryBytes: bytes,
            tier: tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier
        )
        // Ultra Export upscales with 2×2 tiles only when the function leaves headroom; a
        // single-pass 854×480 fallback never tiles.
        if function == .res854x480, memoryTier != .full3x3 {
            grid = 1
        }
        if memoryTier == .singlePass {
            grid = 1
        }
        return DepthPro2ExecutionPlan(
            tier: tier,
            function: function,
            tileGridSide: grid,
            computeUnitsAll: true
        )
    }

    /// Picks the best function actually available in a loaded model package, falling back toward
    /// the default `res_854x480` when a function is missing from the package.
    static func resolvedAvailableFunction(
        preferred: DepthPro2ResolutionFunction,
        available: [DepthPro2ResolutionFunction]
    ) -> DepthPro2ResolutionFunction? {
        let order: [DepthPro2ResolutionFunction] = {
            let high = DepthPro2ResolutionFunction.orderedHighToLow
                .filter { $0.resolutionRank <= preferred.resolutionRank }
            return high
        }()
        if let match = order.first(where: { available.contains($0) }) {
            return match
        }
        if available.contains(.res854x480) { return .res854x480 }
        return available.first
    }
}
