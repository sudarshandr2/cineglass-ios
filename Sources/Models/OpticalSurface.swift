import Foundation

/// One refractive surface of a real patent lens prescription (Surface & Stop schema-2 ingestion).
///
/// `radiusMM == 0` is a plano surface (`R = ∞`). `thicknessMM` is the axial distance to the next
/// surface (glass center thickness or air gap); on the final surface it is the back focal
/// distance to the image plane. `nd` / `vd` describe the glass *after* the surface (`nil` = air).
/// Aspheric sag follows `z(r) = c r² / (1 + sqrt(1 - (1 + K) c² r²)) + Σ aᵢ rⁱ` with `c = 1/R`.
struct OpticalSurface: Sendable, Codable, Equatable, Hashable {
    var label: String
    var radiusMM: Double
    var thicknessMM: Double
    var semiDiameterMM: Double
    var nd: Double? = nil
    var vd: Double? = nil
    var conicK: Double? = nil
    var a4: Double? = nil
    var a6: Double? = nil
    var a8: Double? = nil
    var a10: Double? = nil
    var a12: Double? = nil
    var a14: Double? = nil
    var a16: Double? = nil
    var isStop: Bool? = nil

    /// `true` when the surface is the aperture stop.
    var stopFlag: Bool { isStop == true }

    /// `true` when the surface is plano (`R = ∞`).
    var isPlano: Bool { !radiusMM.isFinite || abs(radiusMM) < 1e-9 }

    /// `true` when any even aspheric polynomial coefficient is present.
    var isAspheric: Bool {
        let coefficients = [a4, a6, a8, a10, a12, a14, a16]
        if let conicK, abs(conicK) > 1e-12 { return true }
        return coefficients.contains { value in
            guard let value else { return false }
            return abs(value) > 1e-18
        }
    }
}
