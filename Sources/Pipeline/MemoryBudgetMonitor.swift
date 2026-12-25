import Foundation
#if canImport(os) && os(iOS) && !targetEnvironment(simulator)
import os
#endif

/// Depth inference quality tier selected from currently available device memory.
///
/// Mirrors PLAN.md §8: at least 1.2 GB available keeps the full 3×3 sequential
/// Depth Pro 2 tile grid with 448/384 Stage 6 gather samples; below 1.2 GB the
/// pipeline steps down to 2×2 tiles with 256/192 samples; under tight memory
/// pressure it collapses to a single pass with reduced sampling.
enum DepthQualityTier: String, Sendable, Equatable, Codable {
    case full3x3
    case reduced2x2
    case singlePass

    /// Tile grid side (3 = 3×3, 2 = 2×2, 1 = single global pass).
    var tileGridSide: Int {
        switch self {
        case .full3x3: 3
        case .reduced2x2: 2
        case .singlePass: 1
        }
    }

    /// Stage 15 background PSF gather sample count.
    var backgroundGatherSamples: Int {
        switch self {
        case .full3x3: 448
        case .reduced2x2: 256
        case .singlePass: 128
        }
    }

    /// Stage 19 foreground PSF gather sample count.
    var foregroundGatherSamples: Int {
        switch self {
        case .full3x3: 384
        case .reduced2x2: 192
        case .singlePass: 96
        }
    }
}

/// Point-in-time memory budget recommendation consumed by depth tiling and Stage 6.
struct MemoryBudgetSnapshot: Sendable, Equatable {
    let availableBytes: UInt64
    let totalPhysicalBytes: UInt64
    let tier: DepthQualityTier

    var tileGridSide: Int { tier.tileGridSide }
    var backgroundGatherSamples: Int { tier.backgroundGatherSamples }
    var foregroundGatherSamples: Int { tier.foregroundGatherSamples }
}

/// Queries `os_proc_available_memory()` with a safe Simulator / non-iOS fallback and
/// maps available bytes onto a deterministic `DepthQualityTier`.
enum MemoryBudgetMonitor {
    /// 1.2 GB threshold: below this the 3×3 tile tier steps down to 2×2.
    static let fullTierThresholdBytes: UInt64 = 1_200_000_000
    /// 512 MB threshold: below this inference runs a single global pass.
    static let singlePassThresholdBytes: UInt64 = 512_000_000

    /// Pure tier lookup (unit-testable without querying the OS).
    static func tier(forAvailableBytes availableBytes: UInt64) -> DepthQualityTier {
        if availableBytes >= fullTierThresholdBytes {
            return .full3x3
        }
        if availableBytes >= singlePassThresholdBytes {
            return .reduced2x2
        }
        return .singlePass
    }

    /// Builds a full snapshot for an explicit byte budget.
    static func snapshot(
        forAvailableBytes availableBytes: UInt64,
        totalPhysicalBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> MemoryBudgetSnapshot {
        MemoryBudgetSnapshot(
            availableBytes: availableBytes,
            totalPhysicalBytes: totalPhysicalBytes,
            tier: tier(forAvailableBytes: availableBytes)
        )
    }

    /// Queries the process' available memory on physical iOS devices.
    ///
    /// On Simulator / Windows / unsupported platforms `os_proc_available_memory()` is
    /// unavailable or unreliable, so we conservatively assume half of physical RAM
    /// (with a 1.5 GB floor) to keep the full tier while still stepping down if the
    /// host itself is memory constrained.
    static func current() -> MemoryBudgetSnapshot {
        let total = ProcessInfo.processInfo.physicalMemory
        #if canImport(os) && os(iOS) && !targetEnvironment(simulator)
        let available = os_proc_available_memory()
        if available > 0 {
            return snapshot(forAvailableBytes: UInt64(available), totalPhysicalBytes: total)
        }
        #endif
        let fallbackAvailable = max(total / 2, UInt64(1_500_000_000))
        return snapshot(forAvailableBytes: fallbackAvailable, totalPhysicalBytes: total)
    }

    /// Recommended Stage 6 gather sample counts for a tier (`448/384` vs `256/192`).
    static func recommendedGatherSamples(
        for tier: DepthQualityTier
    ) -> (background: Int, foreground: Int) {
        (tier.backgroundGatherSamples, tier.foregroundGatherSamples)
    }
}
