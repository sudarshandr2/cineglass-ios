import Foundation

/// Two clean user-facing camera modes (replacing the four overlapping legacy capture modes).
///
/// * `.film` — Film: defaults to the active Film Stock + Lens profile and captures RAW/DNG +
///   Depth for full non-destructive Darkroom editing.
/// * `.normal` — Normal: fast everyday camera defaulting to `Lens: None` and `Film: None`
///   (fast HEIF shutter, zero forced bokeh/film overhead) while still allowing any Lens or Film
///   effect to be turned on at any time.
///
/// Persisted as canonical `"film"` / `"normal"`. Decoding is backward compatible with every
/// legacy persisted identifier (`native-film`, `process-zero`, `proraw-max`, `apple-max`,
/// `processZero`, `nativeFilm`, `appleProRAW`, `appleMaxProcessed`, display names and short
/// codes) so existing `session.json` files keep opening cleanly.
enum CameraMode: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case film = "film"
    case normal = "normal"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .film: "Film"
        case .normal: "Normal"
        }
    }

    var shortLabel: String {
        switch self {
        case .film: "FILM"
        case .normal: "NORMAL"
        }
    }

    var subtitle: String {
        switch self {
        case .film:
            "Active Film Stock + Lens · RAW/DNG + Depth for full Darkroom editing"
        case .normal:
            "Fast everyday camera · Lens None and Film None by default"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .film:
            "Film mode. Active film stock and lens, RAW and depth capture for full Darkroom editing."
        case .normal:
            "Normal mode. Fast everyday capture with no lens or film effect by default."
        }
    }

    /// Maps any persisted legacy capture-mode string onto the two-mode taxonomy.
    static func fromPersistedIdentifier(_ raw: String) -> CameraMode? {
        let normalized = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        switch normalized {
        case "film", "nativefilm", "nativefilmraw", "filmraw", "processzero", "process0", "linear", "linearraw":
            return .film
        case "normal", "applemax", "applemaxprocessed", "prorawmax", "proraw", "appleproraw", "heif":
            return .normal
        default:
            return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        // Legacy / unknown identifiers never break an existing saved session.
        self = CameraMode.fromPersistedIdentifier(raw) ?? .normal
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// Legacy `CaptureProcessingMode` mapping used when deriving a mode for old session records.
    init(legacyProcessingMode mode: CaptureProcessingMode) {
        switch mode {
        case .nativeFilm, .processZero: self = .film
        case .appleProRAW, .appleMaxProcessed: self = .normal
        }
    }
}

/// Canonical "None" selection identifiers shared by the Lens and Film pickers (Live View and
/// Darkroom). Stored as a plain string id so existing `lensId` / `filmStockId` session fields stay
/// backward compatible.
enum CameraNoneSelection {
    static let id = "none"
    static let displayName = "None"

    static func isNone(_ id: String?) -> Bool {
        guard let id else { return true }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty || trimmed == "none"
    }
}
