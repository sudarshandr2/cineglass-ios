import Foundation

/// Errors raised by the pure Stage 8 signed CoC math helpers.
enum SignedCoCMathError: Error, LocalizedError, Equatable, Sendable {
    case invalidAperture
    case invalidFocalLength
    case invalidFocusDistance
    case nonPositiveSubjectDistance
    case invalidMagnification

    var errorDescription: String? {
        switch self {
        case .invalidAperture: "Aperture must be positive."
        case .invalidFocalLength: "Equivalent focal length must be positive."
        case .invalidFocusDistance: "Focus distance must exceed the equivalent focal length."
        case .nonPositiveSubjectDistance: "Subject distance must be positive."
        case .invalidMagnification: "Magnification must be positive."
        }
    }
}

/// Pure Swift implementation of the Stage 8 physical signed Circle of Confusion.
///
/// Mirrors `render_psf_chart.signed_coc_mm` / `signed_coc_px` exactly:
///
///     CoC_mm(z) = f_eq² / (N_eq · (z_f - f_eq)) · (z - z_f) / z
///     CoC_px    = CoC_mm · W_px / 36
///
/// with all lengths in millimetres inside the formula (`z_f` and `z` converted from
/// metres to mm), `N_eq` scaled by the current physical aperture ratio, and
/// negative CoC = in front of the focus plane (foreground blur), positive = behind.
enum SignedCoCMath {
    /// Physical stop to 35mm-equivalent stop (`N_eq` scales with `aperture / physicalMinAperture`).
    static func equivalentAperture(lens: LensProfile, aperture: Double? = nil) throws -> Double {
        let openPhysical = lens.physicalMinAperture
        let openEquivalent = lens.equivalentMinAperture
        guard openPhysical > 0, openEquivalent > 0 else { throw SignedCoCMathError.invalidAperture }
        let physical = aperture ?? openPhysical
        guard physical.isFinite, physical > 0 else { throw SignedCoCMathError.invalidAperture }
        return openEquivalent * (physical / openPhysical)
    }

    /// Iris radius relative to the open stop: `a = min(physicalMinAperture / aperture, 1.2)`.
    static func apertureFactor(lens: LensProfile, aperture: Double? = nil) throws -> Double {
        let openPhysical = lens.physicalMinAperture
        guard openPhysical > 0 else { throw SignedCoCMathError.invalidAperture }
        guard let aperture else { return 1.0 }
        guard aperture.isFinite, aperture > 0 else { throw SignedCoCMathError.invalidAperture }
        return min(openPhysical / aperture, 1.2)
    }

    /// Signed geometric CoC diameter in millimetres on a 36mm full-frame plane.
    ///
    /// Negative = foreground (closer than `zFocusM`), positive = background.
    static func signedCoCMM(
        zM: Double,
        zFocusM: Double,
        equivalentFocalMM: Double,
        equivalentAperture: Double
    ) throws -> Double {
        let focal = equivalentFocalMM
        let aperture = equivalentAperture
        guard focal.isFinite, focal > 0 else { throw SignedCoCMathError.invalidFocalLength }
        guard aperture.isFinite, aperture > 0 else { throw SignedCoCMathError.invalidAperture }
        guard zFocusM.isFinite else { throw SignedCoCMathError.invalidFocusDistance }
        let focusMM = zFocusM * 1000.0
        guard focusMM > focal + 1e-6 else { throw SignedCoCMathError.invalidFocusDistance }

        let ratio: Double
        if zM.isInfinite {
            ratio = 1.0
        } else {
            guard zM.isFinite, zM > 0 else { throw SignedCoCMathError.nonPositiveSubjectDistance }
            let subjectMM = zM * 1000.0
            guard subjectMM > 1e-6 else { throw SignedCoCMathError.nonPositiveSubjectDistance }
            ratio = (subjectMM - focusMM) / subjectMM
        }
        return (focal * focal) / (aperture * (focusMM - focal)) * ratio
    }

    /// Signed CoC diameter in pixels for a frame `widthPx` wide.
    static func signedCoCPx(
        zM: Double,
        zFocusM: Double,
        lens: LensProfile,
        widthPx: Double,
        aperture: Double? = nil
    ) throws -> Double {
        let nEq = try equivalentAperture(lens: lens, aperture: aperture)
        let cocMM = try signedCoCMM(
            zM: zM,
            zFocusM: zFocusM,
            equivalentFocalMM: lens.equivalentFocalLength35mm,
            equivalentAperture: nEq
        )
        return cocMM * widthPx / 36.0
    }

    /// Clamped signed CoC in pixels for the Stage 8 map / Metal kernel.
    ///
    /// Invalid focus / subject distances produce `0` (rather than NaN/Inf) so GPU maps
    /// stay finite under degenerate inputs.
    static func clampedCoCPx(
        depthM: Double,
        focusM: Double,
        focalMM: Double,
        equivalentAperture: Double,
        widthPx: Double,
        maxCoCPx: Double
    ) -> Double {
        guard let coc = try? signedCoCMM(
            zM: depthM,
            zFocusM: focusM,
            equivalentFocalMM: focalMM,
            equivalentAperture: equivalentAperture
        ) else {
            return 0.0
        }
        let px = coc * widthPx / 36.0
        let limit = max(maxCoCPx, 0.0)
        return min(max(px, -limit), limit)
    }

    /// Entrance-pupil diameter in mm at a given physical aperture (open stop by default).
    static func entrancePupilDiameterMM(lens: LensProfile, aperture: Double? = nil) throws -> Double {
        let nEq = try equivalentAperture(lens: lens, aperture: aperture)
        guard lens.equivalentFocalLength35mm > 0 else { throw SignedCoCMathError.invalidFocalLength }
        return lens.equivalentFocalLength35mm / nEq
    }

    /// Physical center bokeh diameter (mm) at subject magnification `m` with background at infinity.
    ///
    /// At `m = 1/40`: `CoC_mm = entrance_pupil_diameter × m` evaluated through the exact
    /// Stage 8 signed CoC formula at `z → ∞`.
    static func centerBokehDiameterMM(
        lens: LensProfile,
        magnification: Double = 1.0 / 40.0,
        aperture: Double? = nil
    ) throws -> Double {
        guard magnification.isFinite, magnification > 0 else {
            throw SignedCoCMathError.invalidMagnification
        }
        let focal = lens.equivalentFocalLength35mm
        guard focal > 0 else { throw SignedCoCMathError.invalidFocalLength }
        let focusM = focal * (1.0 + magnification) / (magnification * 1000.0)
        let nEq = try equivalentAperture(lens: lens, aperture: aperture)
        let value = try signedCoCMM(
            zM: .infinity,
            zFocusM: focusM,
            equivalentFocalMM: focal,
            equivalentAperture: nEq
        )
        return abs(value)
    }
}
