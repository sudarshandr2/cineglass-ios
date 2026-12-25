import Foundation

/// Stage 9B lens character controls shared by the patent ray-trace PSF baker and the 60 fps live
/// Metal viewfinder. All values are optional inside `LensProfile` JSON so legacy profiles and the
/// original 6 calibrated lenses decode byte-for-byte unchanged.
struct LensCharacterOverrides: Sendable, Codable, Equatable, Hashable {
    /// Overall optical personality (`0...100`): drives spherical aberration, LoCA energy and coma.
    var character: Double? = nil
    /// Anamorphic squeeze (`1.0...2.0`): `> 1` squeezes the horizontal pupil so bokeh ovals stand
    /// vertically (`sigma_y / sigma_x ≈ anamorphicOval`).
    var anamorphicOval: Double? = nil
    /// Chromatic fringing strength (`0...100`): drives LoCA / lateral CA emphasis.
    var fringing: Double? = nil
    /// Mechanical vignette strength (`0...100`).
    var vignette: Double? = nil
    /// Veiling glare / flare strength (`0...100`).
    var flare: Double? = nil

    init(
        character: Double? = nil,
        anamorphicOval: Double? = nil,
        fringing: Double? = nil,
        vignette: Double? = nil,
        flare: Double? = nil
    ) {
        self.character = character
        self.anamorphicOval = anamorphicOval
        self.fringing = fringing
        self.vignette = vignette
        self.flare = flare
    }

    /// Clamped character `0...100` (defaults to a neutral 55).
    var resolvedCharacter: Double {
        Self.clamp(character ?? 55.0, lower: 0.0, upper: 100.0, unit: 100.0)
    }

    /// Clamped pupil oval `1.0...2.0` (default 1.0 = spherical pupil).
    var resolvedAnamorphicOval: Double {
        guard let anamorphicOval, anamorphicOval.isFinite else { return 1.0 }
        return min(max(anamorphicOval, 1.0), 2.0)
    }

    /// Clamped fringing `0...100` (default 30).
    var resolvedFringing: Double {
        Self.clamp(fringing ?? 30.0, lower: 0.0, upper: 100.0, unit: 100.0)
    }

    /// Clamped vignette `0...100` (default 50).
    var resolvedVignette: Double {
        Self.clamp(vignette ?? 50.0, lower: 0.0, upper: 100.0, unit: 100.0)
    }

    /// Clamped flare `0...100` (default 35).
    var resolvedFlare: Double {
        Self.clamp(flare ?? 35.0, lower: 0.0, upper: 100.0, unit: 100.0)
    }

    private static func clamp(_ value: Double, lower: Double, upper: Double, unit: Double) -> Double {
        guard value.isFinite else { return lower == 0 ? unit * 0.5 : lower }
        return min(max(value, lower), upper)
    }
}
