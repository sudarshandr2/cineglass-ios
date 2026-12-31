import Foundation

/// Discrete detent scale for a precision ruler (Lens & Aperture drawer + Rams manual exposure tray).
///
/// Every parameter — numeric or film stock — is scrubbed in detent-index space so the ruler UI,
/// haptics, and VoiceOver adjustable actions share one code path. All formatting helpers are pure
/// and unit-testable.
struct ParameterScale: Sendable, Equatable {
    /// Human-readable label for each detent (ascending).
    let labels: [String]
    /// Numeric value for each detent (film stock uses its roster index).
    let values: [Double]
    /// Index stride for tall (major) ruler ticks.
    let majorStride: Int
    /// Index stride for medium ruler ticks.
    let midStride: Int
    /// Detent index restored by "Reset to Auto / Default".
    let defaultIndex: Int

    var count: Int { labels.count }
    var lastIndex: Int { max(labels.count - 1, 0) }
    var firstLabel: String { labels.first ?? "—" }
    var lastLabel: String { labels.last ?? "—" }

    /// Clamps an arbitrary index into `0...lastIndex`.
    func clampedIndex(_ index: Int) -> Int {
        min(max(index, 0), lastIndex)
    }

    /// Index of the detent nearest to `value` (always `0` for an empty scale).
    func index(nearestTo value: Double) -> Int {
        guard !values.isEmpty else { return 0 }
        var bestIndex = 0
        var bestDistance = Double.greatestFiniteMagnitude
        for (index, candidate) in values.enumerated() {
            let distance = abs(candidate - value)
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Label for a given index, clamped safely.
    func label(at index: Int) -> String {
        guard !labels.isEmpty else { return "—" }
        return labels[clampedIndex(index)]
    }
}

// MARK: - Formatting

extension ParameterScale {
    /// Formats a physical f-number with at most one decimal (e.g. `f/2.8`, `f/4`, `f/16`).
    static func formatAperture(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        let number: String
        if abs(rounded - rounded.rounded()) < 0.05 {
            number = rounded.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        } else {
            number = rounded.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        }
        return "f/\(number)"
    }

    /// Formats a 35mm-equivalent focal length (e.g. `51mm`).
    static func formatFocal(_ focalLength35mm: Double) -> String {
        let number = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(number)mm"
    }

    /// Formats a shutter duration as a reciprocal fraction (`1/125`) or whole seconds (`1s`).
    static func formatShutter(seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds >= 1 {
            let number = seconds.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
            return "\(number)s"
        }
        let denominator = Int((1.0 / seconds).rounded())
        return "1/\(max(denominator, 1))"
    }

    /// Formats an ISO sensitivity value (e.g. `100`, `3200`).
    static func formatISO(_ iso: Float) -> String {
        Double(iso).formatted(.number.precision(.fractionLength(0)).grouping(.never))
    }

    /// Formats a white-balance temperature in Kelvin (e.g. `5500K`).
    static func formatKelvin(_ kelvin: Double) -> String {
        let number = kelvin.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(number)K"
    }

    /// Formats exposure compensation with an explicit sign for positive values (`+0.3`, `0.0`, `-1.0`).
    static func formatExposureBias(_ ev: Double) -> String {
        let value = ev.isFinite ? ev : 0
        let rounded = (value * 10).rounded() / 10
        let magnitude = abs(rounded).formatted(.number.precision(.fractionLength(1)).grouping(.never))
        if rounded > 0.0001 { return "+\(magnitude)" }
        if rounded < -0.0001 { return "-\(magnitude)" }
        return "0.0"
    }

    /// Approximate focus distance in meters for a normalized lens position (`nil` = infinity).
    static func focusDistanceMeters(forLensPosition position: Double) -> Double? {
        let clamped = min(max(position.isFinite ? position : 0, 0), 1)
        guard clamped > 0.001 else { return nil }
        return 1.0 / clamped
    }

    /// Formats a normalized manual-focus lens position (`0` = infinity, `1` = 1 m closest).
    static func formatFocusPosition(_ position: Double) -> String {
        guard let meters = focusDistanceMeters(forLensPosition: position) else { return "∞" }
        if meters >= 10 {
            let number = meters.formatted(.number.precision(.fractionLength(0)).grouping(.never))
            return "\(number)m"
        }
        let number = meters.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return "\(number)m"
    }
}

// MARK: - Scales

extension ParameterScale {
    /// 35mm-equivalent focal length in 1 mm detents across `13...120` mm.
    static let focal: ParameterScale = {
        let values = stride(from: 13.0, through: 120.0, by: 1.0).map { $0 }
        let labels = values.map { value -> String in
            let number = value.formatted(.number.precision(.fractionLength(0)).grouping(.never))
            return "\(number)mm"
        }
        return ParameterScale(
            labels: labels,
            values: values,
            majorStride: 10,
            midStride: 5,
            defaultIndex: 38
        )
    }()

    /// Standard shutter series from `1/8000` to `1` second.
    static let shutter: ParameterScale = {
        let denominators = [8000, 4000, 2000, 1000, 500, 250, 125, 60, 30, 15, 8, 4, 2, 1]
        let values = denominators.map { 1.0 / Double($0) }
        let labels = denominators.map { denominator -> String in
            denominator == 1 ? "1s" : "1/\(denominator)"
        }
        let defaultIndex = denominators.firstIndex(of: 125) ?? 0
        return ParameterScale(
            labels: labels,
            values: values,
            majorStride: 1,
            midStride: 1,
            defaultIndex: defaultIndex
        )
    }()

    /// Third-stop ISO series from 50 to 3200.
    static let iso: ParameterScale = {
        let series: [Double] = [
            50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200
        ]
        let labels = series.map { value -> String in
            value.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        }
        return ParameterScale(
            labels: labels,
            values: series,
            majorStride: 3,
            midStride: 1,
            defaultIndex: series.firstIndex(of: 100) ?? 0
        )
    }()

    /// White balance from 2500 K to 9000 K in 100 K detents.
    static let whiteBalance: ParameterScale = {
        let values = stride(from: 2500.0, through: 9000.0, by: 100.0).map { $0 }
        let labels = values.map { value -> String in
            let number = value.formatted(.number.precision(.fractionLength(0)).grouping(.never))
            return "\(number)K"
        }
        let defaultIndex = values.firstIndex(of: 5500.0) ?? 0
        return ParameterScale(
            labels: labels,
            values: values,
            majorStride: 5,
            midStride: 1,
            defaultIndex: defaultIndex
        )
    }()

    /// Third-stop exposure compensation across `-3.0 ... +3.0 EV` (19 detents, `0.0` default).
    static let exposureBias: ParameterScale = {
        let steps = 18
        let values = (0...steps).map { Double($0 - steps / 2) / 3.0 }
        return ParameterScale(
            labels: values.map(formatExposureBias),
            values: values,
            majorStride: 3,
            midStride: 1,
            defaultIndex: steps / 2
        )
    }()

    /// Manual focus lens position across `0.0` (infinity) ... `1.0` (closest focus), 2% detents.
    static let manualFocus: ParameterScale = {
        let count = 51
        let values = (0..<count).map { Double($0) / Double(count - 1) }
        return ParameterScale(
            labels: values.map(formatFocusPosition),
            values: values,
            majorStride: 5,
            midStride: 1,
            defaultIndex: 0
        )
    }()

    /// The four launch film stocks as four discrete detents.
    static let filmStock: ParameterScale = {
        let options = FilmStockOption.allCases
        return ParameterScale(
            labels: options.map(\.dialLabel),
            values: options.indices.map { Double($0) },
            majorStride: 1,
            midStride: 1,
            defaultIndex: FilmStockOption.default.rosterIndex
        )
    }()

    /// Full-stop aperture series from f/0.95 to f/16 (PLAN.md §1.2).
    private static let fullStopSeries: [Double] = [0.95, 1.0, 1.4, 2.0, 2.8, 4.0, 5.6, 8.0, 11.0, 16.0]

    /// Lens-specific aperture stops: the lens's open stop followed by every full stop up to f/16.
    static func aperture(for lens: LensProfile?) -> ParameterScale {
        let range = CameraControlState.apertureRange(for: lens)
        let openStop = range.lowerBound
        var stops: [Double] = [openStop]
        for stop in fullStopSeries where stop > openStop + 1e-6 && stop <= range.upperBound + 1e-6 {
            if let last = stops.last, abs(last - stop) > 1e-6 {
                stops.append(stop)
            }
        }
        if let last = stops.last, last < range.upperBound - 1e-6 {
            stops.append(range.upperBound)
        }
        return ParameterScale(
            labels: stops.map(formatAperture),
            values: stops,
            majorStride: 1,
            midStride: 1,
            defaultIndex: 0
        )
    }

    // MARK: Darkroom / Gallery Photo Mode precision ruler scales

    /// Film Lab effect multiplier (`grainScale` / `halationScale`): `0.00 ... 2.00` in 0.05 detents.
    static let filmEffectScale: ParameterScale = {
        let values = (0...40).map { Double($0) * 0.05 }
        return ParameterScale(
            labels: values.map { value in
                "×" + value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
            },
            values: values,
            majorStride: 10,
            midStride: 5,
            defaultIndex: 20
        )
    }()

    /// Film Lab manual negative exposure: `-3.0 ... +3.0 EV` in 0.1 EV detents (`0.0` default).
    static let negativeExposureEV: ParameterScale = {
        let values = (0...60).map { Double($0 - 30) / 10.0 }
        return ParameterScale(
            labels: values.map(formatExposureBias),
            values: values,
            majorStride: 10,
            midStride: 5,
            defaultIndex: 30
        )
    }()

    /// Film Lab print contrast multiplier: `0.50 ... 1.50` in 0.05 detents (`1.00` default).
    static let printContrast: ParameterScale = {
        let values = (0...20).map { 0.5 + Double($0) * 0.05 }
        return ParameterScale(
            labels: values.map { value in
                value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
            },
            values: values,
            majorStride: 5,
            midStride: 1,
            defaultIndex: 10
        )
    }()

    /// Cinema printer-light channel: `0 ... 50` in single-unit detents (neutral `25`).
    static let printerLight: ParameterScale = {
        let values = (0...50).map { Double($0) }
        return ParameterScale(
            labels: values.map { value in
                value.formatted(.number.precision(.fractionLength(0)).grouping(.never))
            },
            values: values,
            majorStride: 5,
            midStride: 1,
            defaultIndex: 25
        )
    }()

    /// Scale for the given parameter and mounted lens.
    static func scale(for parameter: ActiveParameterPopover, lens: LensProfile?) -> ParameterScale {
        switch parameter {
        case .aperture: aperture(for: lens)
        case .focal: focal
        case .shutter: shutter
        case .iso: iso
        case .whiteBalance: whiteBalance
        case .filmStock: filmStock
        }
    }
}
