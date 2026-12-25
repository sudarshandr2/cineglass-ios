import Foundation

/// Virtual film scanner profile for the Stage 9B photochemical engine.
///
/// The raw scanner density is rebate-referenced: `D_scan = -log10(T_neg / T_rebate)` where
/// `T_rebate = 10^-D_base` is the unexposed base+fog transmittance. Each profile applies its own
/// contrast, colour matrix, shadow lift and print gamma (mirrored in `PhotochemicalStages.metal`).
enum ScannerProfile: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    /// Uses the stock's own calibrated print curve without extra scanner character.
    case stockDefault
    /// Fujifilm Frontier SP3000: crisp contrast, clean slightly cool shadows.
    case frontierSP3000
    /// Noritsu HS-1800: softer contrast, lifted warm shadows, creamy highlights.
    case noritsuHS1800
    /// Optical RA-4 colour paper print: dense punchy contrast, warm paper base.
    case opticalRA4
    /// Kodak 2383 motion-picture print film: high contrast, rich warm highlights.
    case kodak2383
    /// Fuji 3513 motion-picture print film: emerald shadows, velvety highlights.
    case fuji3513

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .stockDefault: "Stock Default"
        case .frontierSP3000: "Frontier SP3000"
        case .noritsuHS1800: "Noritsu HS-1800"
        case .opticalRA4: "Optical RA-4"
        case .kodak2383: "Kodak 2383"
        case .fuji3513: "Fuji 3513"
        }
    }

    /// Scanner kernel identifier `0...5` matching the Metal `switch (scannerId)`.
    var scannerIndex: Int {
        switch self {
        case .stockDefault: 0
        case .frontierSP3000: 1
        case .noritsuHS1800: 2
        case .opticalRA4: 3
        case .kodak2383: 4
        case .fuji3513: 5
        }
    }

    /// Print contrast applied to the scanned density (mirrors the shader table).
    var contrast: Float {
        switch self {
        case .stockDefault: 1.00
        case .frontierSP3000: 1.08
        case .noritsuHS1800: 0.97
        case .opticalRA4: 1.24
        case .kodak2383: 1.32
        case .fuji3513: 1.16
        }
    }

    /// Shadow lift added after the scanner matrix (mirrors the shader table).
    var shadowLift: SIMD3<Float> {
        switch self {
        case .stockDefault: SIMD3(0.0, 0.0, 0.0)
        case .frontierSP3000: SIMD3(0.004, 0.006, 0.010)
        case .noritsuHS1800: SIMD3(0.020, 0.017, 0.014)
        case .opticalRA4: SIMD3(0.012, 0.010, 0.006)
        case .kodak2383: SIMD3(0.016, 0.013, 0.008)
        case .fuji3513: SIMD3(0.008, 0.016, 0.012)
        }
    }

    /// Print gamma applied to scanned density (mirrors the shader table).
    var printGamma: Float {
        switch self {
        case .stockDefault: 2.20
        case .frontierSP3000: 2.24
        case .noritsuHS1800: 2.14
        case .opticalRA4: 2.42
        case .kodak2383: 2.36
        case .fuji3513: 2.28
        }
    }

    /// Resolves the Stage 2 film stock's embedded print-stock family into a scanner profile.
    /// `2383` -> `.kodak2383`, `3513` -> `.fuji3513`, anything else stays `.stockDefault`.
    static func matching(printFamily: String) -> ScannerProfile {
        switch printFamily.lowercased() {
        case "kodak2383": .kodak2383
        case "fuji3513": .fuji3513
        default: .stockDefault
        }
    }
}
