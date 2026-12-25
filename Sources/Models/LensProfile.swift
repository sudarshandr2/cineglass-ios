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

    /// Dual-sign chromatic PSF shape tuning block decoded directly from the Stage 3
    /// calibrated `psfShape` JSON blocks (defaults mirror `render_psf_chart.py`).
    struct PSFShapeParameters: Sendable, Codable, Hashable {
        var front: PSFShapeSign
        var rear: PSFShapeSign

        init(front: PSFShapeSign = PSFShapeSign(), rear: PSFShapeSign = PSFShapeSign.rearDefault) {
            self.front = front
            self.rear = rear
        }

        /// Optional global overrides accepted at the top of `psfShape` and applied to both signs
        /// when the individual sign block omits them (mirrors `_sign_shape()` in Python).
        private enum CodingKeys: String, CodingKey {
            case front
            case rear
            case glowSigma
            case glowDownshift
            case edgeSoftness
            case baffleScale
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var frontDefaults = PSFShapeSign()
            var rearDefaults = PSFShapeSign.rearDefault
            if let value = try container.decodeIfPresent(Double.self, forKey: .glowSigma) {
                frontDefaults.glowSigma = value
                rearDefaults.glowSigma = value
            }
            if let value = try container.decodeIfPresent(Double.self, forKey: .glowDownshift) {
                frontDefaults.glowDownshift = value
                rearDefaults.glowDownshift = value
            }
            if let value = try container.decodeIfPresent(Double.self, forKey: .edgeSoftness) {
                frontDefaults.edgeSoftness = value
                rearDefaults.edgeSoftness = value
            }
            if let value = try container.decodeIfPresent(Double.self, forKey: .baffleScale) {
                frontDefaults.baffleScale = value
                rearDefaults.baffleScale = value
            }
            let frontContainer = try container.nestedContainer(
                keyedBy: PSFShapeSign.CodingKeys.self,
                forKey: .front
            )
            front = try PSFShapeSign(from: frontContainer, defaults: frontDefaults)
            let rearContainer = try container.nestedContainer(
                keyedBy: PSFShapeSign.CodingKeys.self,
                forKey: .rear
            )
            rear = try PSFShapeSign(from: rearContainer, defaults: rearDefaults)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(front, forKey: .front)
            try container.encode(rear, forKey: .rear)
        }
    }

    /// One defocus sign's calibrated pupil/baffle/aberration shape parameters.
    struct PSFShapeSign: Sendable, Codable, Hashable {
        var shiftGain: Double = 0.66
        var clipAngleDeg: Double = 90.0
        var fieldPower: Double = 1.5
        var irisElongation: Double = 0.0
        var baffleScale: Double = 1.11
        var baffleAspect: Double = 1.0
        var baffleRoundness: Double = 2.0
        var baffleFacets: Int = 0
        var crescentCarve: Double = 0.0
        var crescentOffset: Double = 0.90
        var crescentOffsetV: Double = 0.0
        var crescentRadius: Double = 0.65
        var crescentStartField: Double = 0.0
        var crescentEndField: Double = 0.0
        var sphericalGain: Double = 0.0
        var comaGain: Double = 0.0
        var comaStartField: Double = 0.3
        var comaEndField: Double = 1.0
        var glowStrength: Double = 0.0
        var glowStartField: Double = 0.5
        var glowPeakField: Double = 1.0
        var glowEndField: Double = 1.0
        var glowSigma: Double = 0.28
        var glowDownshift: Double = 0.30
        var rimBias: Double = 0.0
        var gradU: Double = 0.0
        var gradV: Double = 0.0
        var edgeSoftness: Double = 0.028
        var locaGain: Double = 1.0
        var locaScaleRGB: [Double] = [0.50, 0.0, 1.00]
        var chromaShiftU: [Double] = [0.0, 0.0, 0.0]
        var chromaShiftV: [Double] = [0.0, 0.0, 0.0]

        enum CodingKeys: String, CodingKey {
            case shiftGain, clipAngleDeg, fieldPower, irisElongation
            case baffleScale, baffleAspect, baffleRoundness, baffleFacets
            case crescentCarve, crescentOffset, crescentOffsetV, crescentRadius
            case crescentStartField, crescentEndField
            case sphericalGain, comaGain, comaStartField, comaEndField
            case glowStrength, glowStartField, glowPeakField, glowEndField
            case glowSigma, glowDownshift
            case rimBias, gradU, gradV, edgeSoftness, locaGain
            case locaScaleRGB, chromaShiftU, chromaShiftV
        }

        init() {}

        static var rearDefault: PSFShapeSign {
            var value = PSFShapeSign()
            value.locaScaleRGB = [-0.05, 0.50, -0.40]
            return value
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(from: container, defaults: PSFShapeSign())
        }

        init(
            from container: KeyedDecodingContainer<CodingKeys>,
            defaults: PSFShapeSign
        ) throws {
            shiftGain = try container.decodeIfPresent(Double.self, forKey: .shiftGain) ?? defaults.shiftGain
            clipAngleDeg = try container.decodeIfPresent(Double.self, forKey: .clipAngleDeg) ?? defaults.clipAngleDeg
            fieldPower = try container.decodeIfPresent(Double.self, forKey: .fieldPower) ?? defaults.fieldPower
            irisElongation = try container.decodeIfPresent(Double.self, forKey: .irisElongation) ?? defaults.irisElongation
            baffleScale = try container.decodeIfPresent(Double.self, forKey: .baffleScale) ?? defaults.baffleScale
            baffleAspect = try container.decodeIfPresent(Double.self, forKey: .baffleAspect) ?? defaults.baffleAspect
            baffleRoundness = try container.decodeIfPresent(Double.self, forKey: .baffleRoundness) ?? defaults.baffleRoundness
            baffleFacets = try container.decodeIfPresent(Int.self, forKey: .baffleFacets) ?? defaults.baffleFacets
            crescentCarve = try container.decodeIfPresent(Double.self, forKey: .crescentCarve) ?? defaults.crescentCarve
            crescentOffset = try container.decodeIfPresent(Double.self, forKey: .crescentOffset) ?? defaults.crescentOffset
            crescentOffsetV = try container.decodeIfPresent(Double.self, forKey: .crescentOffsetV) ?? defaults.crescentOffsetV
            crescentRadius = try container.decodeIfPresent(Double.self, forKey: .crescentRadius) ?? defaults.crescentRadius
            crescentStartField = try container.decodeIfPresent(Double.self, forKey: .crescentStartField) ?? defaults.crescentStartField
            crescentEndField = try container.decodeIfPresent(Double.self, forKey: .crescentEndField) ?? defaults.crescentEndField
            sphericalGain = try container.decodeIfPresent(Double.self, forKey: .sphericalGain) ?? defaults.sphericalGain
            comaGain = try container.decodeIfPresent(Double.self, forKey: .comaGain) ?? defaults.comaGain
            comaStartField = try container.decodeIfPresent(Double.self, forKey: .comaStartField) ?? defaults.comaStartField
            comaEndField = try container.decodeIfPresent(Double.self, forKey: .comaEndField) ?? defaults.comaEndField
            glowStrength = try container.decodeIfPresent(Double.self, forKey: .glowStrength) ?? defaults.glowStrength
            glowStartField = try container.decodeIfPresent(Double.self, forKey: .glowStartField) ?? defaults.glowStartField
            glowPeakField = try container.decodeIfPresent(Double.self, forKey: .glowPeakField) ?? defaults.glowPeakField
            glowEndField = try container.decodeIfPresent(Double.self, forKey: .glowEndField) ?? defaults.glowEndField
            glowSigma = try container.decodeIfPresent(Double.self, forKey: .glowSigma) ?? defaults.glowSigma
            glowDownshift = try container.decodeIfPresent(Double.self, forKey: .glowDownshift) ?? defaults.glowDownshift
            rimBias = try container.decodeIfPresent(Double.self, forKey: .rimBias) ?? defaults.rimBias
            gradU = try container.decodeIfPresent(Double.self, forKey: .gradU) ?? defaults.gradU
            gradV = try container.decodeIfPresent(Double.self, forKey: .gradV) ?? defaults.gradV
            edgeSoftness = try container.decodeIfPresent(Double.self, forKey: .edgeSoftness) ?? defaults.edgeSoftness
            locaGain = try container.decodeIfPresent(Double.self, forKey: .locaGain) ?? defaults.locaGain
            let loca = try container.decodeIfPresent([Double].self, forKey: .locaScaleRGB) ?? defaults.locaScaleRGB
            locaScaleRGB = loca.count == 3 ? loca : defaults.locaScaleRGB
            let shiftU = try container.decodeIfPresent([Double].self, forKey: .chromaShiftU) ?? defaults.chromaShiftU
            chromaShiftU = shiftU.count == 3 ? shiftU : defaults.chromaShiftU
            let shiftV = try container.decodeIfPresent([Double].self, forKey: .chromaShiftV) ?? defaults.chromaShiftV
            chromaShiftV = shiftV.count == 3 ? shiftV : defaults.chromaShiftV
        }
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
    /// Stage 3 calibrated dual-sign pupil/baffle/aberration shape parameters (optional for
    /// backward compatibility with earlier profile JSONs and legacy memberwise construction).
    var psfShape: PSFShapeParameters? = nil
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
