import Foundation

/// Persisted pro-optics capture/export defaults (Stage 13A).
///
/// * `hdrGainMapEnabled` — ISO 21496-1 HDR Gain Map export (default `false` so existing SDR export
///   behavior stays unchanged until explicitly enabled from the top-bar `HDR` key, Format popover,
///   or Settings).
/// * `hdrHeadroomStops` — selectable `2.0` / `2.5` / `3.0` stops of highlight headroom.
/// * `hairMatteDefaultEnabled` — default for the per-photo Vision hair-sharp bokeh matte toggle
///   (`Depth` tab); strictly bypassed when `Lens: None`.
struct ProOpticsSettings: Equatable, Sendable {
    static let hdrGainMapKey = "proOptics.hdrGainMapEnabled"
    static let hdrHeadroomKey = "proOptics.hdrHeadroomStops"
    static let hairMatteDefaultKey = "proOptics.hairMatteDefaultEnabled"

    /// Selectable headroom stops (Settings segmented row).
    static let headroomChoices: [Float] = [2.0, 2.5, 3.0]
    static let defaultHeadroomStops: Float = 2.5

    var hdrGainMapEnabled: Bool
    var hdrHeadroomStops: Float
    var hairMatteDefaultEnabled: Bool

    init(
        hdrGainMapEnabled: Bool = false,
        hdrHeadroomStops: Float = ProOpticsSettings.defaultHeadroomStops,
        hairMatteDefaultEnabled: Bool = true
    ) {
        self.hdrGainMapEnabled = hdrGainMapEnabled
        self.hdrHeadroomStops = Self.sanitizedHeadroom(hdrHeadroomStops)
        self.hairMatteDefaultEnabled = hairMatteDefaultEnabled
    }

    /// Snaps any value to the closest supported headroom stop (`2.0` / `2.5` / `3.0`), falling back
    /// to `2.5` for non-finite input.
    static func sanitizedHeadroom(_ value: Float) -> Float {
        guard value.isFinite else { return defaultHeadroomStops }
        return headroomChoices.min(by: { abs($0 - value) < abs($1 - value) }) ?? defaultHeadroomStops
    }

    /// Loads persisted settings; missing keys resolve to `false` / `2.5` / `true`.
    static func load(from defaults: UserDefaults = .standard) -> ProOpticsSettings {
        var settings = ProOpticsSettings()
        if defaults.object(forKey: hdrGainMapKey) != nil {
            settings.hdrGainMapEnabled = defaults.bool(forKey: hdrGainMapKey)
        }
        if defaults.object(forKey: hairMatteDefaultKey) != nil {
            settings.hairMatteDefaultEnabled = defaults.bool(forKey: hairMatteDefaultKey)
        }
        if let raw = defaults.object(forKey: hdrHeadroomKey) as? NSNumber {
            settings.hdrHeadroomStops = Self.sanitizedHeadroom(raw.floatValue)
        }
        return settings
    }

    /// Persists all three values.
    static func save(_ settings: ProOpticsSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.hdrGainMapEnabled, forKey: hdrGainMapKey)
        defaults.set(Self.sanitizedHeadroom(settings.hdrHeadroomStops), forKey: hdrHeadroomKey)
        defaults.set(settings.hairMatteDefaultEnabled, forKey: hairMatteDefaultKey)
    }

    /// Linear highlight headroom multiplier `2^stops`.
    var maxLinearGain: Float {
        pow(2.0, hdrHeadroomStops)
    }
}
