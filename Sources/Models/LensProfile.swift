import Foundation

/// A calibrated real-glass lens profile (PLAN.md §6.1).
///
/// All values are immutable and `Sendable` so profiles can cross actor boundaries
/// (`CameraActor` ↔ `MainActor` UI) without copying.
struct LensProfile: Sendable, Codable, Identifiable, Hashable {
    /// Physical capture format of the real lens.
    enum LensFormat: String, Sendable, Codable, Hashable {
        case mediumFormat
        case fullFrame
    }

    /// Dual-sign chromatic PSF parameters consumed by the Stage 5–6 optical engine.
    ///
    /// `frontBaffleClip` / `rearBaffleClip` are normalized `0...1` mechanical clip strengths
    /// (0 = round, 1 = hard barrel/baffle clipping). `lateralCACornerPx` is measured at the
    /// corner of a 3000 px wide frame. `astigmatismRatio` is tangential/sagittal focus ratio
    /// (1.0 = no astigmatism).
    struct OpticalPSF: Sendable, Codable, Hashable {
        let locaShiftDiopters: Double
        let lateralCACornerPx: Double
        let frontBaffleClip: Double
        let rearBaffleClip: Double
        let sphericalAberration: Double
        let comaStrength: Double
        let astigmatismRatio: Double
    }

    /// Lens finishing parameters consumed by Stages 21–23.
    ///
    /// Distortion follows Brown-Conrady radial mapping `r' = r * (1 + k1·r² + k2·r⁴)`,
    /// where negative `distortionK1` is barrel distortion.
    struct Finishing: Sendable, Codable, Hashable {
        let vignetteCos4Weight: Double
        let mechanicalVignetteK1: Double
        let mechanicalVignetteK2: Double
        let glassTintRGB: [Double]
        let veilingGlareStrength: Double
        let veilingGlareStreak: Double
        let distortionK1: Double
        let distortionK2: Double
    }

    let id: String
    let displayName: String
    let engravingLabel: String
    let format: LensFormat
    let physicalFocalLengthMM: Double
    /// Widest physical stop of the real lens (smallest f-number, e.g. 2.8 for HC 80mm F2.8).
    let physicalMinAperture: Double
    /// 35mm-equivalent focal length the camera auto-zooms to when the lens is selected.
    let equivalentFocalLength35mm: Double
    /// 35mm-equivalent open stop used by the Stage 8 signed CoC math (`N_eq`).
    let equivalentMinAperture: Double
    /// Narrowest physical stop of the real lens (largest f-number, e.g. 32 for HC 80mm).
    let maxAperture: Double
    /// Signature open stop applied at launch (physical f-number shown in the HUD, e.g. `f/2.8`).
    let defaultAperture: Double
    /// Frame guide aspect ratio (`"4:3"` for Medium Format HC glass, `"3:2"` for Full Frame).
    let aspectRatioGuide: String
    let bladeCount: Int
    let opticalPSF: OpticalPSF
    let finishing: Finishing

    /// Compact barrel marking for the lens dial: the engraving without its `mm` focal token
    /// and aperture suffix, e.g. `"HC 80"`, `"Q 28"`, `"Q3 43"`, `"Batis 85"`.
    var dialName: String {
        let tokens = engravingLabel.split(separator: " ").map(String.init)
        guard let focalIndex = tokens.firstIndex(where: { $0.contains("mm") }) else {
            return engravingLabel
        }
        let prefixTokens = Array(tokens[..<focalIndex])
        let focalDigits = tokens[focalIndex].filter(\.isNumber)
        guard !focalDigits.isEmpty else {
            return prefixTokens.joined(separator: " ")
        }
        if prefixTokens.last == focalDigits {
            return prefixTokens.joined(separator: " ")
        }
        return (prefixTokens + [focalDigits]).joined(separator: " ")
    }

    /// Format micro-tag for the top HUD (`MF` for Medium Format, `FF` for Full Frame).
    var formatTag: String {
        switch format {
        case .mediumFormat: "MF"
        case .fullFrame: "FF"
        }
    }

    /// Spoken format name for VoiceOver.
    var formatDisplayName: String {
        switch format {
        case .mediumFormat: "Medium Format"
        case .fullFrame: "Full Frame"
        }
    }
}

/// Loads the bundled calibrated lens profiles from `Bundle.main`.
enum LensProfileLoader {
    /// Canonical file names in `Resources/LensProfiles/`.
    static let profileFileNames: [String] = [
        "leica_q_28_f17",
        "hc_50_f35",
        "leica_q3_43_f2",
        "hc_80_f28",
        "batis_85_f18",
        "hc_150_f32"
    ]

    /// Loads, decodes, and deterministically sorts every bundled lens profile.
    ///
    /// `project.yml` copies `Resources/LensProfiles/*.json` into the app bundle root, so the
    /// loader looks there first and falls back to a `LensProfiles/` folder reference.
    static func loadAll(from bundle: Bundle = .main) -> [LensProfile] {
        let decoder = JSONDecoder()
        let profiles: [LensProfile] = profileFileNames.compactMap { fileName in
            guard let url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: "LensProfiles")
                ?? bundle.url(forResource: fileName, withExtension: "json") else {
                return nil
            }
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(LensProfile.self, from: data)
        }
        return sorted(profiles)
    }

    /// Deterministic fallback order: 35mm-equivalent focal length ascending, then `id`.
    static func sorted(_ profiles: [LensProfile]) -> [LensProfile] {
        profiles.sorted { lhs, rhs in
            if lhs.equivalentFocalLength35mm != rhs.equivalentFocalLength35mm {
                return lhs.equivalentFocalLength35mm < rhs.equivalentFocalLength35mm
            }
            return lhs.id < rhs.id
        }
    }
}
