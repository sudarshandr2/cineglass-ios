import Foundation

/// Consolidated top-bar capture format taxonomy (Slice 9D).
///
/// Unifies the four canonical capture modes with a clean format label so one top-bar picker owns
/// both *format* and *resolution*:
/// * `.heif` — Apple Max (10-bit HEIF / JPEG)
/// * `.raw` — Native Film (Bayer RAW → Film V2 + optional Optical 23)
/// * `.linearRAW` — Process Zero (Bayer RAW → pure linear develop)
/// * `.proRAW` — ProRAW Max (Apple ProRAW DNG)
enum CaptureFormatOption: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case heif = "heif"
    case raw = "raw"
    case linearRAW = "linear-raw"
    case proRAW = "proraw"

    var id: String { rawValue }

    /// The canonical `CaptureProcessingMode` this format selects.
    var mode: CaptureProcessingMode {
        switch self {
        case .heif: .appleMaxProcessed
        case .raw: .nativeFilm
        case .linearRAW: .processZero
        case .proRAW: .appleProRAW
        }
    }

    /// Inverse mapping from the active capture mode.
    static func format(for mode: CaptureProcessingMode) -> CaptureFormatOption {
        switch mode {
        case .appleMaxProcessed: .heif
        case .nativeFilm: .raw
        case .processZero: .linearRAW
        case .appleProRAW: .proRAW
        }
    }

    var displayName: String {
        switch self {
        case .heif: "HEIF · Apple Max"
        case .raw: "RAW · Native Film"
        // Keep the menu labels consistent with the pill's uppercase shortLabel prefix
        // (`LINEAR · 12MP` ↔ `LINEAR · Process Zero`).
        case .linearRAW: "LINEAR · Process Zero"
        case .proRAW: "PRORAW · ProRAW Max"
        }
    }

    /// Compact uppercase label rendered in the top-bar format pill and menu rows.
    var shortLabel: String {
        switch self {
        case .heif: "HEIF"
        case .raw: "RAW"
        case .linearRAW: "LINEAR"
        case .proRAW: "PRORAW"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .heif: "HEIF format, Apple Max processed capture"
        case .raw: "RAW format, Native Film developed capture"
        case .linearRAW: "Linear RAW format, Process Zero capture"
        case .proRAW: "ProRAW format, Apple ProRAW Max capture"
        }
    }
}

/// Pure result of resolving a format / capture-mode / lens switch with the Slice 9C/9D strict
/// **12 MP default** invariant: formats, modes, lenses, film stocks and aspect ratios can never
/// silently raise the resolution above 12 MP; an unsupported explicit 24 / 48 MP request clamps
/// gracefully and is logged as `format:clamped`.
struct CaptureFormatTransition: Sendable, Equatable {
    let format: CaptureFormatOption
    let mode: CaptureProcessingMode
    /// Resolution the user had selected before the transition (12 MP by default).
    let previousResolution: CaptureProcessingMode.Resolution
    /// Resolution after the transition (`nil` when the lens offers nothing for this format).
    let resolvedResolution: CaptureProcessingMode.Resolution?
    /// `true` when the resolved class differs from the previous one (clamped down because the new
    /// format / lens cannot honour it, or reset to the strict 12 MP default on a format switch).
    let wasClamped: Bool
    let availableResolutions: [CaptureProcessingMode.Resolution]

    var resolutionLabel: String { resolvedResolution?.label ?? "—" }

    /// `format:clamped` telemetry line body, `nil` when no clamp occurred.
    func clampedLogMessage(reason: String) -> String? {
        guard wasClamped else { return nil }
        return "format:clamped requested=\(previousResolution.label) resolved=\(resolutionLabel) reason=\(reason) format=\(format.rawValue) mode=\(mode.rawValue) available=[\(availableResolutions.map(\.label).joined(separator: ","))]"
    }

    /// Resolves the next state for a format or mode change.
    ///
    /// * `explicitResolution == nil` (the strict default state): the format's default resolution
    ///   (12 MP whenever the lens offers it, otherwise the lowest available class) is used. An
    ///   explicit upgrade from another format is deliberately dropped back to 12 MP so switching
    ///   format can never silently carry or raise a high-resolution readout.
    /// * `explicitResolution != nil` (the user explicitly selected 24 / 48 MP): the request is
    ///   preserved while the new format + lens support it; otherwise it clamps via
    ///   `CaptureProcessingMode.fallbackResolution` and `wasClamped` is `true`.
    /// * In every branch the resolver refuses to return a class above 12 MP when `12 MP` is
    ///   available and `explicitResolution` is `nil`.
    static func resolve(
        format: CaptureFormatOption,
        previousResolution: CaptureProcessingMode.Resolution,
        explicitResolution: CaptureProcessingMode.Resolution?,
        supported: [PhotoDimensions],
        supportsBayerRAW: Bool,
        supportsAppleProRAW: Bool
    ) -> CaptureFormatTransition {
        let mode = format.mode
        let available = mode.availableResolutions(
            supported: supported,
            supportsBayerRAW: supportsBayerRAW,
            supportsAppleProRAW: supportsAppleProRAW
        )
        let defaultResolution = mode.defaultResolution(
            supported: supported,
            supportsBayerRAW: supportsBayerRAW,
            supportsAppleProRAW: supportsAppleProRAW
        )
        let resolved: CaptureProcessingMode.Resolution?
        if let explicitResolution {
            if available.contains(explicitResolution) {
                resolved = explicitResolution
            } else if let fallback = mode.fallbackResolution(
                for: explicitResolution,
                supported: supported,
                supportsBayerRAW: supportsBayerRAW,
                supportsAppleProRAW: supportsAppleProRAW
            ), available.contains(fallback) {
                resolved = fallback
            } else {
                resolved = defaultResolution ?? available.first
            }
        } else {
            resolved = defaultResolution ?? available.first
        }
        let clamped = resolved != previousResolution
        return CaptureFormatTransition(
            format: format,
            mode: mode,
            previousResolution: previousResolution,
            resolvedResolution: resolved,
            wasClamped: clamped,
            availableResolutions: available
        )
    }
}
