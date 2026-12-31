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
    /// Stage 13A backward-compatible recipe fields (legacy payloads decode to neutral defaults).
    var hairMatteEnabled: Bool
    var mistDensity: Float
    var mistStartMeters: Float
    var mistWarmth: Float
    var tiltStrength: Float
    var tiltAxisDegrees: Float
    var hdrGainMapEnabled: Bool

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
        capturedAt: Date? = nil,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        hdrGainMapEnabled: Bool = false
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
        self.hairMatteEnabled = hairMatteEnabled
        self.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        self.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        self.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
        self.hdrGainMapEnabled = hdrGainMapEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case formatIdentifier, formatVersion, sessionID, captureMode, lensID, aperture
        case filmStockID, printEmulation, pipelineMode, filmLab, framing, focusPoint
        case focusDistanceMeters, aspectRatio, captureOrientation, targetFocalLengthMm
        case physicalCameraBaseFocalMm, cropZoomFactor, sidecars, capturedAt
        case hairMatteEnabled, mistDensity, mistStartMeters, mistWarmth
        case tiltStrength, tiltAxisDegrees, hdrGainMapEnabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        formatIdentifier = try c.decode(String.self, forKey: .formatIdentifier)
        formatVersion = try c.decode(String.self, forKey: .formatVersion)
        sessionID = try c.decode(String.self, forKey: .sessionID)
        captureMode = try c.decode(CaptureProcessingMode.self, forKey: .captureMode)
        lensID = try c.decode(String.self, forKey: .lensID)
        aperture = try c.decode(Double.self, forKey: .aperture)
        filmStockID = try c.decode(String.self, forKey: .filmStockID)
        printEmulation = try c.decodeIfPresent(String.self, forKey: .printEmulation)
        pipelineMode = try c.decodeIfPresent(PipelineMode.self, forKey: .pipelineMode) ?? .cinemaFull
        filmLab = try c.decodeIfPresent(FilmLabSettings.self, forKey: .filmLab) ?? FilmLabSettings()
        framing = try c.decode(FramingGeometry.self, forKey: .framing)
        focusPoint = try c.decodeIfPresent(FocusPointRecord.self, forKey: .focusPoint)
        focusDistanceMeters = try c.decodeIfPresent(Double.self, forKey: .focusDistanceMeters)
        aspectRatio = try c.decodeIfPresent(AspectRatioOption.self, forKey: .aspectRatio) ?? .native
        captureOrientation = try c.decodeIfPresent(CameraInterfaceOrientation.self, forKey: .captureOrientation) ?? .portrait
        let target = try c.decodeIfPresent(Double.self, forKey: .targetFocalLengthMm) ?? 24
        targetFocalLengthMm = target.isFinite && target > 0 ? target : 24
        let base = try c.decodeIfPresent(Double.self, forKey: .physicalCameraBaseFocalMm) ?? targetFocalLengthMm
        physicalCameraBaseFocalMm = max(base.isFinite && base > 0 ? base : targetFocalLengthMm, 1)
        let zoom = try c.decodeIfPresent(Double.self, forKey: .cropZoomFactor) ?? 1.0
        cropZoomFactor = zoom.isFinite ? max(1.0, zoom) : 1.0
        sidecars = try c.decodeIfPresent(SidecarAvailability.self, forKey: .sidecars) ?? .none
        capturedAt = try c.decodeIfPresent(Date.self, forKey: .capturedAt)
        hairMatteEnabled = try c.decodeIfPresent(Bool.self, forKey: .hairMatteEnabled) ?? false
        let decodedMist = try c.decodeIfPresent(Float.self, forKey: .mistDensity) ?? 0.0
        mistDensity = decodedMist.isFinite ? min(max(decodedMist, 0.0), 1.0) : 0.0
        let decodedStart = try c.decodeIfPresent(Float.self, forKey: .mistStartMeters) ?? 2.0
        mistStartMeters = decodedStart.isFinite ? min(max(decodedStart, 0.5), 15.0) : 2.0
        let decodedWarmth = try c.decodeIfPresent(Float.self, forKey: .mistWarmth) ?? 0.0
        mistWarmth = decodedWarmth.isFinite ? min(max(decodedWarmth, -1.0), 1.0) : 0.0
        let decodedTilt = try c.decodeIfPresent(Float.self, forKey: .tiltStrength) ?? 0.0
        tiltStrength = decodedTilt.isFinite ? min(max(decodedTilt, 0.0), 1.0) : 0.0
        let decodedAxis = try c.decodeIfPresent(Float.self, forKey: .tiltAxisDegrees) ?? 0.0
        tiltAxisDegrees = decodedAxis.isFinite ? min(max(decodedAxis, -90.0), 90.0) : 0.0
        hdrGainMapEnabled = try c.decodeIfPresent(Bool.self, forKey: .hdrGainMapEnabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(formatIdentifier, forKey: .formatIdentifier)
        try c.encode(formatVersion, forKey: .formatVersion)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encode(captureMode, forKey: .captureMode)
        try c.encode(lensID, forKey: .lensID)
        try c.encode(aperture, forKey: .aperture)
        try c.encode(filmStockID, forKey: .filmStockID)
        try c.encodeIfPresent(printEmulation, forKey: .printEmulation)
        try c.encode(pipelineMode, forKey: .pipelineMode)
        try c.encode(filmLab, forKey: .filmLab)
        try c.encode(framing, forKey: .framing)
        try c.encodeIfPresent(focusPoint, forKey: .focusPoint)
        try c.encodeIfPresent(focusDistanceMeters, forKey: .focusDistanceMeters)
        try c.encode(aspectRatio, forKey: .aspectRatio)
        try c.encode(captureOrientation, forKey: .captureOrientation)
        try c.encode(targetFocalLengthMm, forKey: .targetFocalLengthMm)
        try c.encode(physicalCameraBaseFocalMm, forKey: .physicalCameraBaseFocalMm)
        try c.encode(cropZoomFactor, forKey: .cropZoomFactor)
        try c.encode(sidecars, forKey: .sidecars)
        try c.encodeIfPresent(capturedAt, forKey: .capturedAt)
        try c.encode(hairMatteEnabled, forKey: .hairMatteEnabled)
        try c.encode(mistDensity, forKey: .mistDensity)
        try c.encode(mistStartMeters, forKey: .mistStartMeters)
        try c.encode(mistWarmth, forKey: .mistWarmth)
        try c.encode(tiltStrength, forKey: .tiltStrength)
        try c.encode(tiltAxisDegrees, forKey: .tiltAxisDegrees)
        try c.encode(hdrGainMapEnabled, forKey: .hdrGainMapEnabled)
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
