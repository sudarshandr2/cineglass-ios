import Foundation

/// One photo frame size offered by the active physical lens / capture format.
///
/// Pure `Sendable` value type (no CoreMedia dependency) so the hardware catalog and the
/// resolution filtering rules are unit-testable on Windows and on the iOS Simulator.
struct PhotoDimensions: Sendable, Equatable, Codable, Hashable, Identifiable {
    let width: Int
    let height: Int

    init(width: Int, height: Int) {
        self.width = max(width, 0)
        self.height = max(height, 0)
    }

    var id: String { "\(width)x\(height)" }
    var pixelCount: Int { width * height }
    var megapixels: Double { Double(pixelCount) / 1_000_000.0 }
    var longEdge: Int { max(width, height) }
    var shortEdge: Int { min(width, height) }
    var isValid: Bool { width > 0 && height > 0 }

    /// Nearest standard capture class (`12`, `24`, `48` MP) for this frame size.
    var resolutionClass: CaptureProcessingMode.Resolution? {
        guard isValid else { return nil }
        let mp = megapixels
        if mp >= 36.0 { return .mp48 }
        if mp >= 18.0 { return .mp24 }
        if mp >= 7.0 { return .mp12 }
        return nil
    }

    /// Standard `12MP` / `24MP` / `48MP` label (falls back to rounded megapixels for odd sizes).
    var label: String {
        if let resolutionClass { return resolutionClass.label }
        return "\(Int(megapixels.rounded()))MP"
    }
}

/// The four user-facing capture & processing modes delivered by Stage 9A and normalised by the
/// Slice 9D 4-mode rename / clean taxonomy ("Process Zero", "Native Film", "ProRAW Max",
/// "Apple Max").
///
/// 1. `.processZero` — Process Zero: single-frame 12-bit Bayer RAW, pure linear develop.
/// 2. `.nativeFilm` — Native Film: single-frame 12-bit Bayer RAW (or ProRAW at 24/48MP)
///    developed through Film V2 (+ optional 23-stage Optical Lens engine), DNG + HEIF saved paired.
/// 3. `.appleProRAW` — ProRAW Max: highest-quality Apple ProRAW DNG (up to 48MP), untouched.
/// 4. `.appleMaxProcessed` — Apple Max: highest-quality Apple 10-bit HEIF / JPEG (12 / 24 / 48MP).
///
/// **Persisted identifiers:** Slice 9D renamed the canonical `rawValue` identifiers to a clean
/// kebab-case taxonomy (`process-zero` / `native-film` / `proraw-max` / `apple-max`). Decoding is
/// backward compatible: every legacy raw value (`processZero`, `nativeFilm`, `appleProRAW`,
/// `appleMaxProcessed`), display-name spelling and short code maps cleanly onto the renamed mode.
enum CaptureProcessingMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case processZero = "process-zero"
    case nativeFilm = "native-film"
    case appleProRAW = "proraw-max"
    case appleMaxProcessed = "apple-max"

    /// Standard sensor resolution classes exposed by the dynamic resolution selector.
    enum Resolution: Int, CaseIterable, Codable, Sendable, Identifiable {
        case mp12 = 12
        case mp24 = 24
        case mp48 = 48

        var id: Int { rawValue }
        var megapixels: Int { rawValue }
        var label: String { "\(rawValue)MP" }
        /// Lower bound of the pixel count that belongs to this class.
        var minimumPixelCount: Int { rawValue * 900_000 }
        /// Width/height tie-break cap used when filtering `supportedMaxPhotoDimensions`.
        var upperPixelCountExclusive: Int {
            switch self {
            case .mp12: 18_000_000
            case .mp24: 34_000_000
            case .mp48: Int.max
            }
        }
    }

    /// RAW flavour requested from `AVCapturePhotoOutput` for one capture.
    enum RawKind: String, Codable, Sendable, Equatable {
        case none
        case bayerRAW
        case appleProRAW
    }

    /// Coarse photo-quality prioritization (mapped to AVFoundation in `CapturePipeline`).
    enum QualityPriority: String, Codable, Sendable, Equatable {
        case speed
        case balanced
        case quality
    }

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .processZero: "Process Zero"
        case .nativeFilm: "Native Film"
        case .appleProRAW: "ProRAW Max"
        case .appleMaxProcessed: "Apple Max"
        }
    }

    /// Uppercase mode label shared by the top-bar format picker, HUD badges and Darkroom pills.
    var shortLabel: String {
        switch self {
        case .processZero: "PROCESS ZERO"
        case .nativeFilm: "NATIVE FILM"
        case .appleProRAW: "PRORAW MAX"
        case .appleMaxProcessed: "APPLE MAX"
        }
    }

    /// Compact format + process badge shown in the format menu and Darkroom metadata.
    var badgeLabel: String {
        switch self {
        case .processZero: "LINEAR RAW"
        case .nativeFilm: "FILM RAW"
        case .appleProRAW: "APPLE PRORAW"
        case .appleMaxProcessed: "APPLE HEIF"
        }
    }

    // MARK: Clean mode taxonomy + backward-compatible Codable

    /// Normalizes any persisted identifier (Slice 9D canonical raw value, Stage 9A legacy raw
    /// value, display name or short code) onto the renamed mode. Case-, space-, `-` and `_`-
    /// insensitive so `"appleProRAW"`, `"proraw-max"`, `"ProRAW Max"` all restore `.appleProRAW`.
    static func fromPersistedIdentifier(_ raw: String) -> CaptureProcessingMode? {
        let normalized = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        switch normalized {
        case "processzero", "process0", "p0", "linear", "linearraw":
            return .processZero
        case "nativefilm", "film", "filmraw", "nativefilmraw":
            return .nativeFilm
        case "prorawmax", "proraw", "appleproraw", "appleprorawmax":
            return .appleProRAW
        case "applemax", "applemaxprocessed", "heif", "appleheif":
            return .appleMaxProcessed
        default:
            return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let mode = Self.fromPersistedIdentifier(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unrecognized CineGlass capture mode identifier: \(raw)"
            )
        }
        self = mode
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var subtitle: String {
        switch self {
        case .processZero:
            "Single-frame 12-bit Bayer RAW · pure linear develop · zero denoise / sharpen / Smart HDR · DNG + HEIF"
        case .nativeFilm:
            "Single-frame 12-bit Bayer RAW (ProRAW at 24/48MP) · Film V2 + optional Optical 23 · DNG + 10-bit HEIF"
        case .appleProRAW:
            "Highest-quality Apple ProRAW Max up to 48MP · untouched full-resolution DNG saved to Photos"
        case .appleMaxProcessed:
            "Highest-quality Apple 10-bit HEIF / JPEG up to 48MP · saved directly to Photos"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .processZero: "Process Zero, pure 12-bit Bayer RAW developed linearly with zero denoising or sharpening"
        case .nativeFilm: "Native Film, RAW developed through Film V2 with optional optical lens engine"
        case .appleProRAW: "Apple ProRAW Max, highest quality up to 48 megapixels"
        case .appleMaxProcessed: "Apple Max Processed, highest quality HEIF or JPEG up to 48 megapixels"
        }
    }

    /// Value embedded in the PhotoKit EXIF `UserComment` `"pipeline"` field / session record.
    var pipelineTag: String {
        switch self {
        case .processZero: "ProcessZero"
        case .nativeFilm: "NativeFilm+RAW"
        case .appleProRAW: "AppleProRAW"
        case .appleMaxProcessed: "AppleMaxProcessed"
        }
    }

    /// `true` when the untouched RAW DNG is written into Photos as the paired primary resource.
    var savesUntouchedRAWToPhotos: Bool {
        switch self {
        case .processZero, .nativeFilm, .appleProRAW: true
        case .appleMaxProcessed: false
        }
    }

    /// `true` when CineGlass renders the captured linear sensor data itself.
    var rendersThroughCineGlass: Bool {
        switch self {
        case .processZero, .nativeFilm: true
        case .appleProRAW, .appleMaxProcessed: false
        }
    }

    /// `true` when the mode uses the dedicated Process Zero linear developer.
    var usesProcessZeroDeveloper: Bool { self == .processZero }

    /// Frame-rate/quality prioritization requested from the photo output.
    var qualityPriority: QualityPriority {
        switch self {
        case .processZero: .speed
        case .nativeFilm: .balanced
        case .appleProRAW, .appleMaxProcessed: .quality
        }
    }

    /// `true` when simultaneous RAW + depth is never requested (we rely on Depth Pro 2 instead).
    var avoidsRawDepthConflict: Bool { usesRAW }

    /// `true` when this mode can ever request a RAW DNG.
    var usesRAW: Bool {
        switch self {
        case .processZero, .nativeFilm, .appleProRAW: true
        case .appleMaxProcessed: false
        }
    }

    /// Highest resolution class this mode may request (nil = every class the lens supports).
    var maximumResolutionClass: Resolution? {
        switch self {
        case .processZero: .mp12
        case .nativeFilm, .appleProRAW, .appleMaxProcessed: nil
        }
    }

    // MARK: - Dynamic resolution & RAW-kind resolution

    /// Resolution classes actually offered for this mode on a lens exposing `supported` frame sizes.
    ///
    /// * Process Zero is always capped at **12MP** (single-frame 12-bit Bayer RAW).
    /// * Native Film uses **12MP Bayer RAW** and allows **24MP / 48MP** only when Apple ProRAW is
    ///   available on that physical lens.
    /// * ProRAW Max exposes every ProRAW class up to 48MP (24MP / 48MP only with ProRAW).
    /// * Apple Max Processed exposes every class the lens can shoot in HEIF / JPEG.
    func availableResolutions(
        supported: [PhotoDimensions],
        supportsBayerRAW: Bool,
        supportsAppleProRAW: Bool
    ) -> [Resolution] {
        let classes = Set(supported.compactMap(\.resolutionClass))
        return Resolution.allCases.filter { resolution in
            guard classes.contains(resolution) else { return false }
            if let cap = maximumResolutionClass, resolution.rawValue > cap.rawValue {
                return false
            }
            switch self {
            case .processZero:
                return resolution == .mp12 && (supportsBayerRAW || supportsAppleProRAW)
            case .nativeFilm:
                if resolution == .mp12 {
                    return supportsBayerRAW || supportsAppleProRAW
                }
                return supportsAppleProRAW
            case .appleProRAW:
                return supportsAppleProRAW
            case .appleMaxProcessed:
                return true
            }
        }
    }

    /// The concrete frame dimensions to request for `resolution` on a lens exposing `supported`.
    ///
    /// Chooses the supported size inside the resolution class, preferring 4:3 aspect (largest
    /// pixel count) so 24MP (`5712×4284`) and 48MP (`8064×6048`) land on the sensor's native frames.
    func targetDimensions(for resolution: Resolution, supported: [PhotoDimensions]) -> PhotoDimensions? {
        if let cap = maximumResolutionClass, resolution.rawValue > cap.rawValue {
            return nil
        }
        let candidates = supported.filter { $0.isValid && $0.resolutionClass == resolution }
        let preferred = candidates.sorted { lhs, rhs in
            let lhsRatio = Double(lhs.longEdge) / Double(max(lhs.shortEdge, 1))
            let rhsRatio = Double(rhs.longEdge) / Double(max(rhs.shortEdge, 1))
            let lhsIs43 = abs(lhsRatio - 4.0 / 3.0) < 0.08
            let rhsIs43 = abs(rhsRatio - 4.0 / 3.0) < 0.08
            if lhsIs43 != rhsIs43 { return lhsIs43 }
            if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount > rhs.pixelCount }
            return lhs.id < rhs.id
        }
        return preferred.first
    }

    /// Stage 9C strict default: **12MP always** across every lens and capture mode. 24MP and 48MP
    /// activate only when the user explicitly selects them in the resolution control. When a
    /// lens cannot offer 12MP the lowest available class is used.
    func defaultResolution(
        supported: [PhotoDimensions],
        supportsBayerRAW: Bool,
        supportsAppleProRAW: Bool
    ) -> Resolution? {
        let available = availableResolutions(
            supported: supported,
            supportsBayerRAW: supportsBayerRAW,
            supportsAppleProRAW: supportsAppleProRAW
        )
        if available.contains(.mp12) { return .mp12 }
        return available.first
    }

    /// RAW flavour the hardware will actually produce for a requested resolution class.
    ///
    /// 12MP prefers true single-frame **Bayer RAW** when the lens offers it (Bayer is not fused and
    /// is not Apple's partially processed ProRAW), while 24MP / 48MP and ProRAW Max use Apple ProRAW.
    func rawKind(
        for resolution: Resolution,
        supportsBayerRAW: Bool,
        supportsAppleProRAW: Bool
    ) -> RawKind {
        switch self {
        case .processZero:
            if supportsBayerRAW { return .bayerRAW }
            return supportsAppleProRAW ? .appleProRAW : .none
        case .nativeFilm:
            if resolution == .mp12, supportsBayerRAW { return .bayerRAW }
            if supportsAppleProRAW { return .appleProRAW }
            return supportsBayerRAW ? .bayerRAW : .none
        case .appleProRAW:
            return supportsAppleProRAW ? .appleProRAW : .none
        case .appleMaxProcessed:
            return .none
        }
    }

    /// Resolution class to request when a user-selected class is no longer supported by a newly
    /// selected physical lens (e.g. 48MP ProRAW on a 12MP telephoto).
    func fallbackResolution(
        for requested: Resolution,
        supported: [PhotoDimensions],
        supportsBayerRAW: Bool,
        supportsAppleProRAW: Bool
    ) -> Resolution? {
        let available = availableResolutions(
            supported: supported,
            supportsBayerRAW: supportsBayerRAW,
            supportsAppleProRAW: supportsAppleProRAW
        )
        if available.contains(requested) { return requested }
        // The strict 12MP default falls back to the lowest class a lens actually offers (e.g.
        // .mp24 on a 24/48-only sensor); explicit 24/48MP requests clamp to the highest available
        // class **at or below** the requested one (clamping may never silently upgrade above it),
        // or to the lowest available class when no lower class exists.
        if requested == .mp12 {
            return available.first ?? defaultResolution(
                supported: supported,
                supportsBayerRAW: supportsBayerRAW,
                supportsAppleProRAW: supportsAppleProRAW
            )
        }
        if let clampedDown = available
            .filter({ $0.rawValue <= requested.rawValue })
            .max(by: { $0.rawValue < $1.rawValue }) {
            return clampedDown
        }
        return available.first ?? defaultResolution(
            supported: supported,
            supportsBayerRAW: supportsBayerRAW,
            supportsAppleProRAW: supportsAppleProRAW
        )
    }
}
