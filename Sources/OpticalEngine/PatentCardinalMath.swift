import Foundation

/// First-order thick-lens cardinal points derived from a real surface prescription.
struct PatentParaxialGeometry: Sendable, Equatable {
    /// Effective focal length (mm) = -1 / C.
    let eflMM: Double
    /// Back focal distance (mm) from the last surface vertex to the paraxial focus.
    let bfdMM: Double
    /// Front focal distance (mm, positive to the left of the first surface) = -D / C.
    let ffdMM: Double
    /// Front principal plane H1 relative to the first surface vertex (positive = inside lens).
    let frontPrincipalMM: Double
    /// Rear principal plane H2 relative to the last surface vertex.
    let rearPrincipalMM: Double
    /// Entrance pupil axial position relative to the first surface vertex (positive = inside lens).
    let entrancePupilOffsetMM: Double
    /// Entrance pupil radius for a unit stop radius (`1 / |Af|`).
    let entrancePupilScale: Double
    /// Active physical stop radius (mm) for the requested f-number.
    let stopRadiusMM: Double
    /// Entrance pupil radius (mm) = stopRadiusMM * entrancePupilScale.
    let entrancePupilRadiusMM: Double
    /// Axial position of the last surface vertex (sum of thicknesses before the last surface).
    let lastVertexZMM: Double
    /// Index of the aperture stop inside `surfaces`.
    let stopIndex: Int
    /// System matrix elements `[[A, B], [C, D]]` from first to last surface vertex.
    let matrixA: Double
    let matrixB: Double
    let matrixC: Double
    let matrixD: Double
    /// Front subsystem matrix (first vertex -> stop plane), used by the GPU baker seed.
    let frontA: Double
    let frontB: Double
    let frontC: Double
    let frontD: Double
}

/// Stage 9B pure-Swift first-order optics for patent prescriptions:
/// * Fraunhofer C (656.3 nm) / d (587.6 nm) / F (486.1 nm) dispersion from `(nd, vd)` using a
///   two-term Cauchy-Abbe approximation.
/// * Paraxial thick-lens ray transfer through every spherical/aspheric surface (aspheric terms
///   are higher order and do not alter the paraxial first-order matrix).
/// * Cardinal points (EFL, BFD, FFD, principal planes) and entrance pupil location / radius.
enum PatentCardinalMath {
    static let wavelengthCNm = 656.3
    static let wavelengthDNm = 587.6
    static let wavelengthFNm = 486.1
    static let wavelengthRNm = 656.3
    static let wavelengthGNm = 587.6
    static let wavelengthBNm = 486.1

    /// Two-term Cauchy-Abbe refractive index at `wavelengthNm`:
    /// `n(λ) = nd + (nF - nC) · (1/λ² - 1/λd²) / (1/λF² - 1/λC²)` with `nF - nC = (nd - 1) / vd`.
    static func refractiveIndex(nd: Double, vd: Double, wavelengthNm: Double) -> Double {
        guard nd.isFinite, nd > 0 else { return 1.0 }
        guard vd.isFinite, vd > 1.0, wavelengthNm.isFinite, wavelengthNm > 50 else { return nd }
        let lambdaUm = wavelengthNm / 1000.0
        let c = 1.0 / (wavelengthCNm / 1000.0) / (wavelengthCNm / 1000.0)
        let d = 1.0 / (wavelengthDNm / 1000.0) / (wavelengthDNm / 1000.0)
        let f = 1.0 / (wavelengthFNm / 1000.0) / (wavelengthFNm / 1000.0)
        let span = f - c
        guard abs(span) > 1e-12 else { return nd }
        let phi = (1.0 / (lambdaUm * lambdaUm) - d) / span
        let nFminusC = (nd - 1.0) / vd
        return nd + nFminusC * phi
    }

    /// Fraunhofer `(C, d, F)` indices for a glass described by `(nd, vd)`.
    static func fraunhoferIndices(nd: Double, vd: Double) -> (c: Double, d: Double, f: Double) {
        (
            refractiveIndex(nd: nd, vd: vd, wavelengthNm: wavelengthCNm),
            refractiveIndex(nd: nd, vd: vd, wavelengthNm: wavelengthDNm),
            refractiveIndex(nd: nd, vd: vd, wavelengthNm: wavelengthFNm)
        )
    }

    /// System matrix `[A, B, C, D]` (reduced-angle convention `[y, n·u]`) after refracting at
    /// surfaces `range` and translating through their thicknesses. When `includeFinalTranslation`
    /// is false the final surface thickness is not applied (matrix spans first -> last vertex).
    static func systemMatrix(
        surfaces: [OpticalSurface],
        range: Range<Int>,
        wavelengthNm: Double = wavelengthDNm,
        includeFinalTranslation: Bool = false
    ) -> (a: Double, b: Double, c: Double, d: Double) {
        // Basis rays [y=1, nu=0] -> (a, c) and [y=0, nu=1] -> (b, d).
        var y1 = 1.0, nu1 = 0.0
        var y2 = 0.0, nu2 = 1.0
        var nBefore = 1.0
        let indices = range.map { index -> Double in
            let surface = surfaces[index]
            guard let nd = surface.nd, nd > 1e-6 else { return 1.0 }
            return refractiveIndex(nd: nd, vd: surface.vd ?? 0, wavelengthNm: wavelengthNm)
        }
        for (offset, index) in range.enumerated() {
            let surface = surfaces[index]
            let isStop = surface.stopFlag
            let nAfter: Double
            if isStop {
                // The iris stop is a plane in air: it neither refracts nor changes medium.
                nAfter = nBefore
            } else if surface.nd == nil {
                // No glass after this surface -> air.
                nAfter = 1.0
            } else {
                nAfter = max(indices[offset], 1e-6)
            }
            if !isStop, !surface.isPlano, abs(nAfter - nBefore) > 1e-12 {
                let phi = (nAfter - nBefore) / surface.radiusMM
                nu1 -= phi * y1
                nu2 -= phi * y2
            }
            let isLast = index == range.upperBound - 1
            if !isLast || includeFinalTranslation {
                let t = max(surface.thicknessMM, 0.0)
                y1 += t * nu1 / nAfter
                y2 += t * nu2 / nAfter
            }
            nBefore = nAfter
        }
        return (y1, y2, nu1, nu2)
    }

    /// Computes first-order cardinals + entrance pupil for `prescription` at `apertureN`.
    ///
    /// Returns `nil` when the prescription has fewer than two surfaces, invalid dimensions, or a
    /// degenerate (afocal) matrix.
    static func cardinals(
        for prescription: OpticalPrescription,
        apertureN: Double? = nil,
        wavelengthNm: Double = wavelengthDNm
    ) -> PatentParaxialGeometry? {
        let surfaces = prescription.surfaces
        guard surfaces.count >= 2, prescription.isValidForRayTracing else { return nil }
        let stopIndex = prescription.resolvedStopIndex
        let full = systemMatrix(surfaces: surfaces, range: 0..<surfaces.count, wavelengthNm: wavelengthNm, includeFinalTranslation: false)
        let (a, b, c, d) = (full.a, full.b, full.c, full.d)
        guard c.isFinite, abs(c) > 1e-9 else { return nil }
        let efl = -1.0 / c
        let bfd = -a / c
        let ffd = -d / c
        let frontPrincipal = (d - 1.0) / c
        let rearPrincipal = (1.0 - a) / c

        // Front subsystem: first vertex -> stop plane (surfaces 0..<stopIndex translated into stop).
        let front = systemMatrix(surfaces: surfaces, range: 0..<stopIndex, wavelengthNm: wavelengthNm, includeFinalTranslation: true)
        let af = front.a
        let bf = front.b
        guard af.isFinite, abs(af) > 1e-9 else { return nil }
        let entranceOffset = bf / af
        let entranceScale = 1.0 / abs(af)
        let aperture = apertureN ?? prescription.designFNumber
        // The physical stop radius differs from the entrance pupil radius by the front-group
        // magnification: R_EP = r_stop / |Af| and f/# is defined by the entrance pupil
        // (R_EP = EFL / (2N)), hence r_stop = EFL · |Af| / (2N).
        let stopRadius = max(efl, 0.0) * abs(af) / (2.0 * max(aperture, 0.5))

        var lastVertexZ = 0.0
        var lastSurfaceZ = 0.0
        for (index, surface) in surfaces.enumerated() {
            if index == surfaces.count - 1 {
                lastVertexZ = lastSurfaceZ
            } else {
                lastSurfaceZ += max(surface.thicknessMM, 0.0)
            }
        }
        return PatentParaxialGeometry(
            eflMM: efl,
            bfdMM: bfd,
            ffdMM: ffd,
            frontPrincipalMM: frontPrincipal,
            rearPrincipalMM: rearPrincipal,
            entrancePupilOffsetMM: entranceOffset,
            entrancePupilScale: entranceScale,
            stopRadiusMM: stopRadius,
            entrancePupilRadiusMM: stopRadius * entranceScale,
            lastVertexZMM: lastVertexZ,
            stopIndex: stopIndex,
            matrixA: a,
            matrixB: b,
            matrixC: c,
            matrixD: d,
            frontA: af,
            frontB: bf,
            frontC: front.c,
            frontD: front.d
        )
    }

    /// Field angle (radians) for a normalized field height `fraction` (`0` = optical axis,
    /// `1` = format corner) using `EFL · tan θ = y_image`.
    static func fieldAngleRadians(fieldFraction: Double, prescription: OpticalPrescription, eflMM: Double) -> Double {
        let halfDiagonal = 0.5 * prescription.formatDiagonalMM
        let imageHeight = min(max(fieldFraction, 0.0), 1.5) * halfDiagonal
        return atan2(imageHeight, max(eflMM, 1e-6))
    }

    /// Paraxial image height `EFL · tan θ` for a field fraction.
    static func paraxialImageHeight(fieldFraction: Double, prescription: OpticalPrescription, eflMM: Double) -> Double {
        let halfDiagonal = 0.5 * prescription.formatDiagonalMM
        return min(max(fieldFraction, 0.0), 1.5) * halfDiagonal
    }
}
