import Foundation

/// Result of matching a virtual cinema lens to a physical iPhone rear camera + zoom factor.
struct HardwareFocalMatch: Sendable, Equatable {
    /// `PhysicalLensDescriptor.id` of the selected physical camera.
    let descriptorID: String
    let lensKind: PhysicalLensKind
    /// Native 35mm-equivalent focal length of the physical camera.
    let nativeFocalLength35mm: Double
    /// Requested 35mm-equivalent focal length (`designEFL · 43.2666 / formatDiagonal`).
    let targetFocalLength35mm: Double
    /// Video zoom factor applied on the selected physical camera (`max(1, target / native)`).
    let zoomFactor: Double
    /// Achieved 35mm-equivalent focal length (`native · zoomFactor`), passed to Depth Pro 2 metadata.
    let effectiveFocalLength35mm: Double
    /// Composite score `S(c)` (higher is better).
    let score: Double
    /// `true` when every physical camera is narrower than `target * 1.04` (widest camera at 1× chosen).
    let isHardwareWideLimited: Bool
    /// `true` when a 48MP-class sensor is used inside its clean 1.95…2.50× optical-crop zone.
    let isOpticalCropZone: Bool
    /// Effective resolution after the crop (`min(M_c / z², M_c)`).
    let effectiveMegapixels: Double
    /// Native open f-number estimate of the physical camera.
    let nativeApertureN: Double
}

/// Stage 9B optimal physical camera + zoom selector for Surface & Stop patent lenses.
///
/// 1. `f_target = designEFLMm · (43.2666 / hypot(formatWidthMm, formatHeightMm))` — the lens's
///    35mm-equivalent focal length from its real capture-format diagonal.
/// 2. Keep physical back cameras with `f_c <= f_target · 1.04`; if none qualify (wide-limited
///    ultra-wide targets), fall back to the widest camera at `1.0×` and flag it.
/// 3. Score each feasible camera with `z_c = max(1.0, f_target / f_c)`:
///
///     S(c) = 3.0 · log2(min(M_c / z_c², 12.0))
///          + 1.5 · I_opticalCrop(c, z_c)
///          + 1.2 · log2(A_c / N_c²)
///          − 0.35 · (z_c − 1.0)²
///
///    where `M_c` is the sensor's maximum megapixels, `I_opticalCrop = 1` on 48MP-class sensors
///    for `z_c ∈ [1.95, 2.50]` (the 2× sensor-crop sweet spot), `N_c` the native aperture estimate
///    and `A_c` its relative light-collection area normalised to the fastest rear camera.
enum HardwareFocalMatcher {
    static let fullFrameDiagonalMM = 43.2666
    static let feasibleApertureMargin = 1.04
    static let opticalCropZone: ClosedRange<Double> = 1.95...2.50
    static let highResolutionThresholdMP = 40.0
    static let scoreMPCap = 12.0

    /// Native open f-number estimates for the three iPhone rear camera kinds.
    static let nativeApertureEstimates: [PhysicalLensKind: Double] = [
        .ultraWide: 2.2,
        .wide: 1.6,
        .telephoto: 2.8
    ]

    /// `f_target = designEFLMm · (43.2666 / hypot(formatWidthMm, formatHeightMm))`.
    static func targetFocalLength35mm(for prescription: OpticalPrescription) -> Double {
        let diagonal = (prescription.formatWidthMM * prescription.formatWidthMM
            + prescription.formatHeightMM * prescription.formatHeightMM).squareRoot()
        guard diagonal.isFinite, diagonal > 1e-6, prescription.designEFLMm.isFinite else {
            return prescription.designEFLMm
        }
        return prescription.designEFLMm * (fullFrameDiagonalMM / diagonal)
    }

    /// Target 35mm-equivalent focal length for a lens profile: patent format-derived value when a
    /// prescription is present, otherwise the legacy `equivalentFocalLength35mm`.
    static func targetFocalLength35mm(for lens: LensProfile) -> Double {
        if let prescription = lens.prescription, prescription.isValidForRayTracing {
            return targetFocalLength35mm(for: prescription)
        }
        return lens.equivalentFocalLength35mm
    }

    /// Native f-number estimate of a physical rear camera kind.
    static func nativeApertureEstimate(for kind: PhysicalLensKind) -> Double {
        nativeApertureEstimates[kind] ?? 2.0
    }

    /// Maximum megapixels offered by a physical camera descriptor (falls back to 12MP).
    static func maximumMegapixels(of descriptor: PhysicalLensDescriptor) -> Double {
        let best = descriptor.photoResolutions.map(\.megapixels).max() ?? 12.0
        return best > 0 ? best : 12.0
    }

    /// Relative light-collection area `A_c` normalised so the fastest rear camera equals `1.0`.
    static func relativeApertureArea(for kind: PhysicalLensKind) -> Double {
        let fastest = nativeApertureEstimates.values.min() ?? 1.6
        let n = nativeApertureEstimate(for: kind)
        return (fastest / n) * (fastest / n)
    }

    /// Evaluates the scoring formula for one camera at `zoomFactor`.
    static func score(
        descriptor: PhysicalLensDescriptor,
        targetFocalLength35mm: Double
    ) -> (score: Double, zoomFactor: Double, isOpticalCropZone: Bool, effectiveMegapixels: Double) {
        let native = max(descriptor.nativeFocalLength35mm, 1.0)
        let zoom = max(1.0, targetFocalLength35mm / native)
        let megapixels = maximumMegapixels(of: descriptor)
        let effectiveMP = megapixels / (zoom * zoom)
        let capped = min(effectiveMP, scoreMPCap)
        let resolutionTerm = 3.0 * log2(max(capped, 1e-6))
        let isHighRes = megapixels >= highResolutionThresholdMP
        let cropZone = isHighRes && opticalCropZone.contains(zoom)
        let cropTerm = cropZone ? 1.5 : 0.0
        let n = nativeApertureEstimate(for: descriptor.kind)
        let area = relativeApertureArea(for: descriptor.kind)
        let apertureTerm = 1.2 * log2(max(area / (n * n), 1e-9))
        let zoomPenalty = -0.35 * (zoom - 1.0) * (zoom - 1.0)
        let total = resolutionTerm + cropTerm + apertureTerm + zoomPenalty
        return (total, zoom, cropZone, min(effectiveMP, megapixels))
    }

    /// Selects the physical rear camera + zoom for a 35mm-equivalent target focal length.
    ///
    /// Explicit focal-range routing (iPhone 17 Pro Max = 13mm Ultra Wide / 24mm Main Wide /
    /// 100mm Telephoto):
    /// * `< 24mm` (`12`, `13`, `21mm`) → Ultra Wide at `max(1.0, f / 13)` (wide-limited below 13mm).
    /// * `24–99mm` → Main Wide at `f / 24` (or the device's Telephoto once `f` reaches that tele's
    ///   native focal length, e.g. 77mm on iPhone 14 Pro, 120mm on iPhone 15/16 Pro).
    /// * `100mm+` → Telephoto at `f / 100` when the physical tele exists and is not longer than
    ///   the target (iPhone 17 Pro Max 100mm), otherwise the best feasible camera (wide-limited).
    static func match(
        targetFocalLength35mm target: Double,
        in descriptors: [PhysicalLensDescriptor]
    ) -> HardwareFocalMatch? {
        guard !descriptors.isEmpty else { return nil }
        let targetFocal = target.isFinite && target > 0 ? target : 24.0

        let ultraWide = descriptors
            .filter { $0.kind == .ultraWide && $0.nativeFocalLength35mm > 0 }
            .min { lhs, rhs in
                if lhs.nativeFocalLength35mm != rhs.nativeFocalLength35mm {
                    return lhs.nativeFocalLength35mm < rhs.nativeFocalLength35mm
                }
                return lhs.id < rhs.id
            }
        let wide = descriptors
            .filter { $0.kind == .wide && $0.nativeFocalLength35mm > 0 }
            .min { lhs, rhs in
                let lhsDelta = abs(lhs.nativeFocalLength35mm - 24.0)
                let rhsDelta = abs(rhs.nativeFocalLength35mm - 24.0)
                if lhsDelta != rhsDelta { return lhsDelta < rhsDelta }
                return lhs.id < rhs.id
            }
        let telephoto = descriptors
            .filter { $0.kind == .telephoto && $0.nativeFocalLength35mm > 0 }
            .min { lhs, rhs in
                if lhs.nativeFocalLength35mm != rhs.nativeFocalLength35mm {
                    return lhs.nativeFocalLength35mm < rhs.nativeFocalLength35mm
                }
                return lhs.id < rhs.id
            }

        // 1. Ultra-wide first lens (< 24mm): route directly to the widest physical Ultra Wide.
        if targetFocal < 24.0, let ultraWide {
            let native = max(ultraWide.nativeFocalLength35mm, 1.0)
            let zoom = max(1.0, targetFocal / native)
            let effective = native * zoom
            let limited = targetFocal < native - 1e-9
            let scored = score(descriptor: ultraWide, targetFocalLength35mm: max(targetFocal, native))
            return makeMatch(
                descriptor: ultraWide,
                target: targetFocal,
                zoom: zoom,
                effective: effective,
                score: scored.score,
                isOpticalCropZone: scored.isOpticalCropZone,
                effectiveMP: scored.effectiveMegapixels,
                isWideLimited: limited
            )
        }

        // 2. Telephoto reach: when the physical tele's native focal is not longer than the target
        //    (100mm+ on iPhone 17 Pro Max; 77mm+/120mm+ on older Pro telephotos). Targets below
        //    the tele's native focal (e.g. 93mm with a 100mm tele) stay on the Main Wide.
        if let telephoto,
           telephoto.nativeFocalLength35mm <= targetFocal + 1e-9 {
            let native = max(telephoto.nativeFocalLength35mm, 1.0)
            let zoom = max(1.0, targetFocal / native)
            let effective = native * zoom
            let scored = score(descriptor: telephoto, targetFocalLength35mm: targetFocal)
            return makeMatch(
                descriptor: telephoto,
                target: targetFocal,
                zoom: zoom,
                effective: effective,
                score: scored.score,
                isOpticalCropZone: scored.isOpticalCropZone,
                effectiveMP: scored.effectiveMegapixels,
                isWideLimited: false
            )
        }

        // 3. Main Wide: 24–99mm on iPhone 17 Pro Max (and any target below the tele's native focal).
        if let wide {
            let native = max(wide.nativeFocalLength35mm, 1.0)
            let zoom = max(1.0, targetFocal / native)
            let effective = native * zoom
            let limited = targetFocal < native - 1e-9
            let scored = score(descriptor: wide, targetFocalLength35mm: max(targetFocal, native))
            return makeMatch(
                descriptor: wide,
                target: targetFocal,
                zoom: zoom,
                effective: effective,
                score: scored.score,
                isOpticalCropZone: scored.isOpticalCropZone,
                effectiveMP: scored.effectiveMegapixels,
                isWideLimited: limited
            )
        }

        // 4. Unusual catalog fallback (no wide / ultra-wide kind): keep the published S(c) ranking.
        let feasible = descriptors.filter {
            $0.nativeFocalLength35mm > 0 && $0.nativeFocalLength35mm <= targetFocal * feasibleApertureMargin
        }
        if feasible.isEmpty {
            guard let widest = descriptors.min(by: { lhs, rhs in
                if lhs.nativeFocalLength35mm != rhs.nativeFocalLength35mm {
                    return lhs.nativeFocalLength35mm < rhs.nativeFocalLength35mm
                }
                return lhs.id < rhs.id
            }) else { return nil }
            let native = max(widest.nativeFocalLength35mm, 1.0)
            let evaluated = score(descriptor: widest, targetFocalLength35mm: native)
            return makeMatch(
                descriptor: widest,
                target: targetFocal,
                zoom: 1.0,
                effective: native,
                score: evaluated.score,
                isOpticalCropZone: false,
                effectiveMP: evaluated.effectiveMegapixels,
                isWideLimited: true
            )
        }
        var best: (descriptor: PhysicalLensDescriptor, score: Double, zoom: Double, crop: Bool, effectiveMP: Double)?
        for descriptor in feasible {
            let evaluated = score(descriptor: descriptor, targetFocalLength35mm: targetFocal)
            if let current = best {
                if evaluated.score > current.score + 1e-9
                    || (abs(evaluated.score - current.score) <= 1e-9 && descriptor.id < current.descriptor.id) {
                    best = (descriptor, evaluated.score, evaluated.zoomFactor, evaluated.isOpticalCropZone, evaluated.effectiveMegapixels)
                }
            } else {
                best = (descriptor, evaluated.score, evaluated.zoomFactor, evaluated.isOpticalCropZone, evaluated.effectiveMegapixels)
            }
        }
        guard let winner = best else { return nil }
        let native = max(winner.descriptor.nativeFocalLength35mm, 1.0)
        return makeMatch(
            descriptor: winner.descriptor,
            target: targetFocal,
            zoom: winner.zoom,
            effective: native * winner.zoom,
            score: winner.score,
            isOpticalCropZone: winner.crop,
            effectiveMP: winner.effectiveMP,
            isWideLimited: false
        )
    }

    private static func makeMatch(
        descriptor: PhysicalLensDescriptor,
        target: Double,
        zoom: Double,
        effective: Double,
        score: Double,
        isOpticalCropZone: Bool,
        effectiveMP: Double,
        isWideLimited: Bool
    ) -> HardwareFocalMatch {
        HardwareFocalMatch(
            descriptorID: descriptor.id,
            lensKind: descriptor.kind,
            nativeFocalLength35mm: descriptor.nativeFocalLength35mm,
            targetFocalLength35mm: target,
            zoomFactor: zoom,
            effectiveFocalLength35mm: effective,
            score: score,
            isHardwareWideLimited: isWideLimited,
            isOpticalCropZone: isOpticalCropZone,
            effectiveMegapixels: effectiveMP,
            nativeApertureN: nativeApertureEstimate(for: descriptor.kind)
        )
    }

    /// Convenience: matches a virtual lens profile (patent format-derived target when available).
    static func match(lens: LensProfile, in descriptors: [PhysicalLensDescriptor]) -> HardwareFocalMatch? {
        match(targetFocalLength35mm: targetFocalLength35mm(for: lens), in: descriptors)
    }
}
