import Foundation

/// Versioned, compact Apple Photos non-destructive adjustment recipe (Slice 9D).
///
/// Stored inside `PHAdjustmentData.data` as compact JSON (budget `< 64 KB`). Heavy RAW DNG and
/// metric-depth binaries are **never** embedded — they are referenced by `sessionID` in the app's
/// managed `DarkroomSessionStore` vault directory, so Apple Photos stays lightweight while a later
/// CineGlass re-edit can resolve the exact master negative, cached depth map and Film Lab look.
struct CineGlassAdjustmentPayload: Sendable, Codable, Equatable {
    /// Managed sidecars currently present in the vault for `sessionID`.
    enum SidecarAvailability: String, Sendable, Codable, Equatable {
        case none
        case raw
        case depth
        case rawAndDepth = "raw+depth"

        var label: String { rawValue }
    }

    static let formatIdentifier = "com.cineglass.adjustment"
    static let formatVersion = "1.0"
    /// Hard budget for the encoded `PHAdjustmentData.data` JSON (never embed heavy binaries).
    static let maximumEncodedBytes = 64 * 1024

    var formatIdentifier: String
    var formatVersion: String
    /// Vault session directory identifier (`Application Support/DarkroomSessions/<sessionID>/`).
    var sessionID: String
    var captureMode: CaptureProcessingMode
    var lensID: String
    var aperture: Double
    var filmStockID: String
    /// Print stock / emulation name resolved from the film stock profile (`2383` / `3513` / …).
    var printEmulation: String?
    var pipelineMode: PipelineMode
    var filmLab: FilmLabSettings
    /// Exact Stage 9C `FramingGeometry` snapshot (viewfinder ↔ capture ↔ Darkroom 1:1 FOV).
    var framing: FramingGeometry
    /// Normalized tap-to-focus coordinate (`0...1`) when one was set.
    var focusPoint: FocusPointRecord?
    /// Metric focus distance at `focusPoint` / focus plane (meters) when known.
    var focusDistanceMeters: Double?
    var aspectRatio: AspectRatioOption
    var captureOrientation: CameraInterfaceOrientation
    var targetFocalLengthMm: Double
    var physicalCameraBaseFocalMm: Double
    var cropZoomFactor: Double
    /// Which vault sidecars existed in the local managed vault when the payload was written.
    var sidecars: SidecarAvailability
    var capturedAt: Date?

    init(
        formatIdentifier: String = CineGlassAdjustmentPayload.formatIdentifier,
        formatVersion: String = CineGlassAdjustmentPayload.formatVersion,
        sessionID: String,
        captureMode: CaptureProcessingMode,
        lensID: String,
        aperture: Double,
        filmStockID: String,
        printEmulation: String? = nil,
        pipelineMode: PipelineMode = .cinemaFull,
        filmLab: FilmLabSettings = FilmLabSettings(),
        framing: FramingGeometry,
        focusPoint: FocusPointRecord? = nil,
        focusDistanceMeters: Double? = nil,
        aspectRatio: AspectRatioOption = .native,
        captureOrientation: CameraInterfaceOrientation = .portrait,
        targetFocalLengthMm: Double? = nil,
        physicalCameraBaseFocalMm: Double? = nil,
        cropZoomFactor: Double = 1.0,
        sidecars: SidecarAvailability = .none,
        capturedAt: Date? = nil
    ) {
        self.formatIdentifier = formatIdentifier
        self.formatVersion = formatVersion
        self.sessionID = sessionID
        self.captureMode = captureMode
        self.lensID = lensID
        self.aperture = aperture.isFinite ? max(aperture, 0) : 2.8
        self.filmStockID = filmStockID
        self.printEmulation = printEmulation
        self.pipelineMode = pipelineMode
        self.filmLab = filmLab
        self.framing = framing
        self.focusPoint = focusPoint
        self.focusDistanceMeters = focusDistanceMeters.flatMap { $0.isFinite ? $0 : nil }
        self.aspectRatio = aspectRatio
        self.captureOrientation = captureOrientation
        let rawTarget = targetFocalLengthMm ?? 24
        let target = rawTarget.isFinite && rawTarget > 0 ? rawTarget : 24
        let rawBase = physicalCameraBaseFocalMm ?? target
        let base = rawBase.isFinite && rawBase > 0 ? rawBase : target
        self.targetFocalLengthMm = target
        self.physicalCameraBaseFocalMm = max(base, 1)
        self.cropZoomFactor = cropZoomFactor.isFinite ? max(1.0, cropZoomFactor) : 1.0
        self.sidecars = sidecars
        self.capturedAt = capturedAt
    }
}

/// Result of inspecting a Photos asset's `PHAdjustmentData` (or raw adjustment bytes).
enum CineGlassAdjustmentDecodeResult: Sendable, Equatable {
    case missing
    case unrecognizedFormat(String)
    case unsupportedVersion(String)
    case invalidData
    case restored(CineGlassAdjustmentPayload)

    var restoredPayload: CineGlassAdjustmentPayload? {
        if case .restored(let payload) = self { return payload }
        return nil
    }

    var isRestored: Bool { restoredPayload != nil }
}

/// Pure encode / decode contract for `PHAdjustmentData` payloads.
enum CineGlassAdjustmentCodec {
    /// Compact sorted-keys JSON (no whitespace) — always well under `maximumEncodedBytes`.
    static func encode(_ payload: CineGlassAdjustmentPayload) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload)
    }

    /// True when Photos should hand CineGlass the ORIGINAL asset version for re-editing
    /// (`PHContentEditingInputRequestOptions.canHandleAdjustmentData`).
    static func canHandle(formatIdentifier: String?, formatVersion: String?) -> Bool {
        formatIdentifier == CineGlassAdjustmentPayload.formatIdentifier
            && formatVersion == CineGlassAdjustmentPayload.formatVersion
    }

    /// Decodes raw adjustment bytes after validating the outer `PHAdjustmentData` identifier and
    /// version. Never throws: missing / foreign / version-mismatched payloads return a typed result
    /// so the Darkroom falls back to a standard non-destructive edit.
    static func decode(
        formatIdentifier: String?,
        formatVersion: String?,
        data: Data?
    ) -> CineGlassAdjustmentDecodeResult {
        guard let data, !data.isEmpty, let formatIdentifier, !formatIdentifier.isEmpty else {
            return .missing
        }
        guard formatIdentifier == CineGlassAdjustmentPayload.formatIdentifier else {
            return .unrecognizedFormat(formatIdentifier)
        }
        guard let formatVersion, formatVersion == CineGlassAdjustmentPayload.formatVersion else {
            return .unsupportedVersion(formatVersion ?? "unknown")
        }
        guard data.count <= CineGlassAdjustmentPayload.maximumEncodedBytes else {
            return .invalidData
        }
        guard let payload = try? JSONDecoder().decode(CineGlassAdjustmentPayload.self, from: data) else {
            return .invalidData
        }
        guard payload.formatIdentifier == CineGlassAdjustmentPayload.formatIdentifier else {
            return .unrecognizedFormat(payload.formatIdentifier)
        }
        guard payload.formatVersion == CineGlassAdjustmentPayload.formatVersion else {
            return .unsupportedVersion(payload.formatVersion)
        }
        return .restored(payload)
    }
}
