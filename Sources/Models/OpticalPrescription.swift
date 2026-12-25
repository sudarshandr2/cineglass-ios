import Foundation

/// Real patent glass prescription attached to a `LensProfile` (Stage 9B, Surface & Stop schema 2).
///
/// When present, `PSFBaker` automatically routes to `PatentRayTracePSFBaker`, which traces real
/// 3D skew-ray bundles (Fraunhofer C/d/F dispersion from `(nd, vd)`) through these surfaces instead
/// of the Stage 5 analytic pupil model. The prescription is fully `Sendable` / `Codable` and is
/// decoded from `Resources/LensProfiles/*.json`.
struct OpticalPrescription: Sendable, Codable, Equatable, Hashable {
    /// Patent publication identifier, e.g. `"US 2016/0266350 A1 Example 1"`.
    var patentId: String
    /// Source file, patent, license/attribution note, and any fallback explanation.
    var provenance: String
    /// Capture format width (mm) used to derive the 35mm-equivalent focal length.
    var formatWidthMM: Double
    /// Capture format height (mm).
    var formatHeightMM: Double
    /// Design effective focal length (mm) of the patent prescription at the infinity state.
    var designEFLMm: Double
    /// Design f-number (wide open) of the patent prescription.
    var designFNumber: Double
    /// Index of the aperture stop surface inside `surfaces`.
    var stopSurfaceIndex: Int
    /// `"unit"`, `"floating"`, or `"infinityOnly"` focus configuration.
    var focusMode: String
    /// Ordered surfaces from the front element to the image-plane air gap.
    var surfaces: [OpticalSurface]

    /// Format diagonal (mm).
    var formatDiagonalMM: Double {
        let diagonal = (formatWidthMM * formatWidthMM + formatHeightMM * formatHeightMM).squareRoot()
        return diagonal > 0 ? diagonal : 43.2666
    }

    /// 35mm-equivalent focal length of the design prescription.
    var equivalentFocalLength35mm: Double {
        designEFLMm * (OpticalPrescription.fullFrameDiagonalMM / formatDiagonalMM)
    }

    /// Full-frame 35mm format diagonal (mm) used for 35mm-equivalent focal lengths
    /// (`hypot(36, 24) ≈ 43.2666`).
    static let fullFrameDiagonalMM: Double = 43.2666

    /// Paraxial entrance-pupil radius in millimetres for an active f-number `N`: `EFL / (2 N)`.
    func entrancePupilRadiusMM(apertureN: Double) -> Double {
        let n = min(max(apertureN.isFinite ? apertureN : designFNumber, 0.5), 64.0)
        return max(designEFLMm, 1e-3) / (2.0 * n)
    }

    /// Paraxial stop-surface radius before front-group magnification (`EFL / (2 N)`).
    /// The physical iris radius `r_stop = EFL · |Af| / (2 N)` is derived by
    /// `PatentCardinalMath.cardinals(for:apertureN:)` from the front subsystem matrix.
    func stopRadiusMM(apertureN: Double) -> Double {
        entrancePupilRadiusMM(apertureN: apertureN)
    }

    /// Resolved stop surface index, clamped into `surfaces` (falls back to the middle surface).
    var resolvedStopIndex: Int {
        guard !surfaces.isEmpty else { return 0 }
        if surfaces.indices.contains(stopSurfaceIndex), surfaces[stopSurfaceIndex].stopFlag {
            return stopSurfaceIndex
        }
        if let flagged = surfaces.firstIndex(where: { $0.stopFlag }) {
            return flagged
        }
        return min(max(stopSurfaceIndex, 0), surfaces.count - 1)
    }

    /// A prescription is usable for ray tracing only when it has at least two surfaces and a stop.
    var isValidForRayTracing: Bool {
        surfaces.count >= 2
            && designEFLMm.isFinite && designEFLMm > 0
            && designFNumber.isFinite && designFNumber > 0
            && formatWidthMM > 0 && formatHeightMM > 0
    }
}
