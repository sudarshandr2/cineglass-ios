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
    /// Stage 9B patent glass prescription (Surface & Stop schema 2). Present on the 20 patent
    /// lens JSONs; `nil` on the 6 legacy calibrated lenses (which keep the Stage 5 analytic baker).
    var prescription: OpticalPrescription? = nil
    /// Stage 9B lens character controls (`character`, `anamorphicOval`, `fringing`, `vignette`,
    /// `flare`); optional so legacy profiles decode unchanged.
    var characterOverrides: LensCharacterOverrides? = nil
    /// Stage 11B cinema lens pack: horizontal pupil squeeze (`1.0` spherical, `1.8` Cooke,
    /// `2.0` Panavision C-Series). Out-of-focus bokeh ovals stand vertically (`height / width ≈
    /// anamorphicSqueeze`) while the in-focus plane stays undistorted. Neutral default `1.0`.
    var anamorphicSqueeze: Float = 1.0
    /// Stage 11B physical two-circle off-axis mechanical vignetting (`0...1`); scales smoothly
    /// with field radius and fades as the aperture stops down from the open stop. Neutral `0.0`.
    var catsEyeStrength: Float = 0.0
    /// Stage 11B concentric tangential swirl (`0...1`): quadratic radial ramp outside the central
    /// sweet spot stretches off-axis bokeh tangentially around the optical center. Neutral `0.0`.
    var tangentialSwirl: Float = 0.0
    /// Stage 11B HDR-gated horizontal anamorphic streak strength (`0...1`); strictly `0.0` for
    /// spherical lenses (zero cost / zero change). Neutral `0.0`.
    var anamorphicStreakStrength: Float = 0.0
    /// Stage 11B anamorphic streak tint (linear RGB); neutral default cool-cyan `(0.35, 0.72, 1.0)`.
    var anamorphicStreakTint: SIMD3<Float> = SIMD3<Float>(0.35, 0.72, 1.0)

    /// Clamped Stage 11B anamorphic squeeze (`1...2`); falls back to legacy `anamorphicOval`.
    var resolvedAnamorphicSqueeze: Float {
        let base = anamorphicSqueeze.isFinite ? anamorphicSqueeze : 1.0
        let legacy = Float(characterOverrides?.resolvedAnamorphicOval ?? 1.0)
        return min(max(max(base, legacy), 1.0), 2.0)
    }

    /// Clamped Stage 11B two-circle cat's-eye strength (`0...1`).
    var resolvedCatsEyeStrength: Float {
        catsEyeStrength.isFinite ? min(max(catsEyeStrength, 0.0), 1.0) : 0.0
    }

    /// Clamped Stage 11B tangential swirl strength (`0...1`).
    var resolvedTangentialSwirl: Float {
        tangentialSwirl.isFinite ? min(max(tangentialSwirl, 0.0), 1.0) : 0.0
    }

    /// Clamped Stage 11B anamorphic streak strength (`0...1`).
    var resolvedAnamorphicStreakStrength: Float {
        guard resolvedAnamorphicSqueeze > 1.0001 else { return 0.0 }
        return anamorphicStreakStrength.isFinite ? min(max(anamorphicStreakStrength, 0.0), 1.0) : 0.0
    }

    /// Sanitized Stage 11B anamorphic streak tint.
    var resolvedAnamorphicStreakTint: SIMD3<Float> {
        let fallback = SIMD3<Float>(0.35, 0.72, 1.0)
        return SIMD3<Float>(
            anamorphicStreakTint.x.isFinite ? min(max(anamorphicStreakTint.x, 0.0), 2.0) : fallback.x,
            anamorphicStreakTint.y.isFinite ? min(max(anamorphicStreakTint.y, 0.0), 2.0) : fallback.y,
            anamorphicStreakTint.z.isFinite ? min(max(anamorphicStreakTint.z, 0.0), 2.0) : fallback.z
        )
    }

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

}

extension LensProfile {
    private enum CodingKeys: String, CodingKey {
        case id, displayName, engravingLabel, format
        case physicalFocalLengthMM, physicalMinAperture, equivalentFocalLength35mm
        case equivalentMinAperture, maxAperture, defaultAperture, aspectRatioGuide, bladeCount
        case opticalPSF, psfShape, finishing, prescription, characterOverrides
        case anamorphicSqueeze, catsEyeStrength, tangentialSwirl
        case anamorphicStreakStrength, anamorphicStreakTint
    }

    /// Backward-compatible decoding: all Stage 11B cinema-lens fields default to strictly neutral
    /// values when absent so every pre-existing spherical lens profile decodes byte-identically.
    /// Declared in an extension so Swift keeps the synthesized memberwise initializer intact.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        engravingLabel = try container.decode(String.self, forKey: .engravingLabel)
        format = try container.decode(LensFormat.self, forKey: .format)
        physicalFocalLengthMM = try container.decode(Double.self, forKey: .physicalFocalLengthMM)
        physicalMinAperture = try container.decode(Double.self, forKey: .physicalMinAperture)
        equivalentFocalLength35mm = try container.decode(Double.self, forKey: .equivalentFocalLength35mm)
        equivalentMinAperture = try container.decode(Double.self, forKey: .equivalentMinAperture)
        maxAperture = try container.decode(Double.self, forKey: .maxAperture)
        defaultAperture = try container.decode(Double.self, forKey: .defaultAperture)
        aspectRatioGuide = try container.decode(String.self, forKey: .aspectRatioGuide)
        bladeCount = try container.decode(Int.self, forKey: .bladeCount)
        opticalPSF = try container.decode(OpticalPSF.self, forKey: .opticalPSF)
        psfShape = try container.decodeIfPresent(PSFShapeParameters.self, forKey: .psfShape)
        finishing = try container.decode(Finishing.self, forKey: .finishing)
        prescription = try container.decodeIfPresent(OpticalPrescription.self, forKey: .prescription)
        characterOverrides = try container.decodeIfPresent(LensCharacterOverrides.self, forKey: .characterOverrides)
        anamorphicSqueeze = try container.decodeIfPresent(Float.self, forKey: .anamorphicSqueeze) ?? 1.0
        catsEyeStrength = try container.decodeIfPresent(Float.self, forKey: .catsEyeStrength) ?? 0.0
        tangentialSwirl = try container.decodeIfPresent(Float.self, forKey: .tangentialSwirl) ?? 0.0
        anamorphicStreakStrength = try container.decodeIfPresent(Float.self, forKey: .anamorphicStreakStrength) ?? 0.0
        if let tint = try container.decodeIfPresent([Double].self, forKey: .anamorphicStreakTint), tint.count >= 3 {
            anamorphicStreakTint = SIMD3<Float>(Float(tint[0]), Float(tint[1]), Float(tint[2]))
        } else {
            anamorphicStreakTint = SIMD3<Float>(0.35, 0.72, 1.0)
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

    /// Stage 9B: the 20 Surface & Stop patent lens profiles in `Resources/LensProfiles/`
    /// (12mm -> 200mm). Loaded through `loadPatentProfiles` / `loadAllCatalog`; `loadAll` keeps
    /// returning the original 6 calibrated lenses so every Stage 1-9A.2 test stays green.
    static let patentProfileFileNames: [String] = [
        "laowa_12_f28_zerod",
        "zeiss_biogon_21_f45",
        "leica_summilux_28_f17_patent",
        "nikon_afs_28_f14e",
        "nikon_w_nikkor_35_f18",
        "zeiss_biogon_35_f28",
        "voigtlander_nokton_35_f12",
        "fujinon_gw690_90_f35",
        "schneider_supersymmar_110_f56",
        "leica_elcan_50_f2",
        "zeiss_planar_50_f14",
        "nikon_nikkor_50_f14",
        "canon_rf_50_f12l",
        "nikon_z_58_f095_noct",
        "nikon_af_85_f14d",
        "fujinon_85_f4_sf",
        "cooke_100_f15",
        "canon_rf_100_f28l_macro",
        "canon_rf_135_f18l",
        "vivitar_s1_200_f3"
    ]

    /// Stage 11B Cinema Lens Pack V2: 2 anamorphic + 2 tangential swirl lenses in
    /// `Resources/LensProfiles/cinema/` (analytic dual-sign chromatic PSF path, no prescription).
    static let cinemaPackProfileFileNames: [String] = [
        "panavision_c_40_t2",
        "cooke_ana_50_t23",
        "helios_44_2_58_f2",
        "petzval_85_f17"
    ]

    /// Loads, decodes, and deterministically sorts every bundled lens profile.
    ///
    /// `project.yml` copies `Resources/LensProfiles/*.json` into the app bundle root, so the
    /// loader looks there first and falls back to a `LensProfiles/` folder reference.
    static func loadAll(from bundle: Bundle = .main) -> [LensProfile] {
        sorted(decodeProfiles(named: profileFileNames, subdirectories: ["LensProfiles", nil], from: bundle))
    }

    /// Loads the 20 Stage 9B patent-prescription lenses from the same bundle
    /// (`Resources/LensProfiles/patent/` -> flat bundle root after XcodeGen resource copy).
    static func loadPatentProfiles(from bundle: Bundle = .main) -> [LensProfile] {
        sorted(decodeProfiles(
            named: patentProfileFileNames,
            subdirectories: ["LensProfiles/patent", "patent", "LensProfiles", nil],
            from: bundle
        ))
    }

    /// Loads the 4 Stage 11B Cinema Lens Pack V2 profiles (2 anamorphic + 2 swirl).
    static func loadCinemaPackProfiles(from bundle: Bundle = .main) -> [LensProfile] {
        sorted(decodeProfiles(
            named: cinemaPackProfileFileNames,
            subdirectories: ["LensProfiles/cinema", "cinema", "LensProfiles", nil],
            from: bundle
        ))
    }

    /// Full path of a bundled lens profile JSON for a given file name (catalog-aware).
    static func profileURL(named fileName: String, from bundle: Bundle = .main) -> URL? {
        let isLegacy = profileFileNames.contains(fileName)
        let subdirectories: [String?] = isLegacy
            ? ["LensProfiles", nil]
            : ["LensProfiles/patent", "patent", "LensProfiles/cinema", "cinema", "LensProfiles", nil]
        for subdirectory in subdirectories {
            if let url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: subdirectory) {
                return url
            }
        }
        return nil
    }

    /// Complete 30-lens catalog: 6 calibrated legacy + 20 patent + 4 Stage 11B cinema pack lenses.
    static func loadAllCatalog(from bundle: Bundle = .main) -> [LensProfile] {
        sorted(loadAll(from: bundle) + loadPatentProfiles(from: bundle) + loadCinemaPackProfiles(from: bundle))
    }

    private static func decodeProfiles(
        named fileNames: [String],
        subdirectories: [String?],
        from bundle: Bundle
    ) -> [LensProfile] {
        let decoder = JSONDecoder()
        return fileNames.compactMap { fileName in
            var url: URL?
            for subdirectory in subdirectories {
                url = bundle.url(forResource: fileName, withExtension: "json", subdirectory: subdirectory)
                if url != nil { break }
            }
            guard let url, let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(LensProfile.self, from: data)
        }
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
