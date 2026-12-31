import Foundation

/// Normalized tap-to-focus coordinate (`0...1` across the rendered frame, origin top-leading).
struct FocusPointRecord: Sendable, Codable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = min(max(x.isFinite ? x : 0.5, 0), 1)
        self.y = min(max(y.isFinite ? y : 0.5, 0), 1)
    }

    static let center = FocusPointRecord(x: 0.5, y: 0.5)
}

/// Non-destructive Darkroom session metadata persisted as `session.json` inside
/// `Application Support/DarkroomSessions/<uuid>/`.
///
/// Alongside this record the session directory holds the original bytes (`raw.dng` for RAW
/// captures, otherwise `source.heic` / `source.jpg` / `source.bin`), the optional companion
/// preview (`source.heic` / `source.jpg`), the cached metric depth (`depth.bin`, see
/// `MetricDepthCacheCodec`), and the latest rendered preview (`preview.jpg`).
struct DarkroomSessionRecord: Sendable, Codable, Equatable, Identifiable {
    /// On-disk format of the original image bytes.
    enum SourceFormat: String, Sendable, Codable, Equatable {
        case dng
        case heic
        case jpeg
        case unknown

        /// Primary source file name inside the session directory.
        var sourceFileName: String {
            switch self {
            case .dng: "raw.dng"
            case .heic: "source.heic"
            case .jpeg: "source.jpg"
            case .unknown: "source.bin"
            }
        }
    }

    var id: UUID
    var createdAt: Date
    var updatedAt: Date
    /// LRU timestamp (touched on open / update) used by `DarkroomSessionStore.enforceStorageLimits`.
    var lastAccessedAt: Date
    var lensId: String
    var aperture: Double
    var focusPoint: FocusPointRecord?
    /// Metric focus distance sampled at `focusPoint` (meters), for the reticle readout.
    var focusDistanceMeters: Double?
    var filmStockId: String
    var labTimingOverrides: LabTimingOverrides
    var pipelineMode: PipelineMode
    /// Slice 9D: capture & processing mode restored from the `PHAdjustmentData` vault or capture
    /// session (optional so every legacy `session.json` decodes cleanly without a mode).
    var captureMode: CaptureProcessingMode?
    /// Two clean user-facing modes (`film` / `normal`). Optional so legacy `session.json` files
    /// (written before the two-mode taxonomy) decode cleanly; backward-compatible decoding maps
    /// every legacy `captureMode` identifier onto `.film` / `.normal`.
    var cameraMode: CameraMode?
    /// Slice 9D: Photos asset `localIdentifier` linked to this session (saved capture or imported
    /// photo) so Darkroom exports re-edit that exact asset via `PHContentEditingOutput` instead of
    /// creating duplicate library entries. Optional for legacy `session.json` decoding.
    var photosAssetIdentifier: String?
    var captureMetadata: CaptureMetadata
    /// Primary render source format (`raw.dng` for RAW captures; `source.*` for imports).
    var sourceFormat: SourceFormat
    /// Companion processed format (`source.heic` / `source.jpg` next to `raw.dng`), when present.
    var companionFormat: SourceFormat?
    var pixelWidth: Int
    var pixelHeight: Int
    /// Provenance of the cached `depth.bin` map (`nil` = depth not estimated yet).
    var depthSource: DepthSource?
    /// Exact Depth Pro 2 tier / input resolution / inference ms telemetry for the cached depth map.
    var depthTelemetry: DepthSessionTelemetry?
    /// Legacy Stage 9B sidecar field retained in `session.json` for backward compatibility only.
    var filmEditSidecar: FilmEditSidecar?
    /// Stage 9B-Fix-1B 1:1 framing metadata: selected 35mm-equivalent focal length.
    var targetFocalLengthMm: Double
    /// Native 35mm-equivalent focal length of the active physical lens (`13` / `24` / `100`).
    var physicalCameraBaseFocalMm: Double
    /// Exact centered digital crop `max(1, targetFocalLengthMm / physicalCameraBaseFocalMm)`
    /// applied in Live View, Darkroom preview and full-resolution export.
    var cropZoomFactor: Double
    /// Working aspect ratio selected at capture time.
    var aspectRatio: AspectRatioOption
    /// Interface orientation at capture time (upright crop/rotation reference).
    var captureOrientation: CameraInterfaceOrientation
    /// Stage 13A: Vision hair-sharp bokeh matte (strictly false when Lens: None).
    var hairMatteEnabled: Bool
    /// Stage 13A: volumetric mist density (`0...1`), start plane (m), warmth (`-1...1`).
    var mistDensity: Float
    var mistStartMeters: Float
    var mistWarmth: Float
    /// Stage 13A: computational Scheimpflug tilt-shift strength / axis degrees.
    var tiltStrength: Float
    var tiltAxisDegrees: Float
    /// Stage 13A: ISO 21496-1 HDR gain map export enabled for this session.
    var hdrGainMapEnabled: Bool

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        lastAccessedAt: Date? = nil,
        lensId: String,
        aperture: Double,
        focusPoint: FocusPointRecord? = nil,
        focusDistanceMeters: Double? = nil,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        captureMode: CaptureProcessingMode? = nil,
        cameraMode: CameraMode? = nil,
        photosAssetIdentifier: String? = nil,
        captureMetadata: CaptureMetadata,
        sourceFormat: SourceFormat,
        companionFormat: SourceFormat? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        depthSource: DepthSource? = nil,
        depthTelemetry: DepthSessionTelemetry? = nil,
        filmEditSidecar: FilmEditSidecar? = nil,
        targetFocalLengthMm: Double? = nil,
        physicalCameraBaseFocalMm: Double? = nil,
        cropZoomFactor: Double = 1.0,
        aspectRatio: AspectRatioOption = .native,
        captureOrientation: CameraInterfaceOrientation = .portrait,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        hdrGainMapEnabled: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.lastAccessedAt = lastAccessedAt ?? createdAt
        self.lensId = lensId
        self.aperture = aperture
        self.focusPoint = focusPoint
        self.focusDistanceMeters = focusDistanceMeters
        self.filmStockId = filmStockId
        self.labTimingOverrides = labTimingOverrides
        self.pipelineMode = pipelineMode
        self.captureMode = captureMode
        self.cameraMode = cameraMode ?? captureMode.map(CameraMode.init(legacyProcessingMode:))
        self.photosAssetIdentifier = photosAssetIdentifier
        self.captureMetadata = captureMetadata
        self.sourceFormat = sourceFormat
        self.companionFormat = companionFormat
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.depthSource = depthSource
        self.depthTelemetry = depthTelemetry
        self.filmEditSidecar = filmEditSidecar
        let resolvedTarget = targetFocalLengthMm ?? captureMetadata.exifFocalLength35mm
        self.targetFocalLengthMm = resolvedTarget
        self.physicalCameraBaseFocalMm = physicalCameraBaseFocalMm ?? resolvedTarget
        self.cropZoomFactor = cropZoomFactor.isFinite ? max(1.0, cropZoomFactor) : 1.0
        self.aspectRatio = aspectRatio
        self.captureOrientation = captureOrientation
        self.hairMatteEnabled = hairMatteEnabled
        self.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        self.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        self.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
        self.hdrGainMapEnabled = hdrGainMapEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, createdAt, updatedAt, lastAccessedAt
        case lensId, aperture, focusPoint, focusDistanceMeters
        case filmStockId, labTimingOverrides, pipelineMode, captureMode, cameraMode, photosAssetIdentifier, captureMetadata
        case sourceFormat, companionFormat, pixelWidth, pixelHeight, depthSource
        case depthTelemetry
        case filmEditSidecar
        case targetFocalLengthMm, physicalCameraBaseFocalMm, cropZoomFactor
        case aspectRatio, captureOrientation
        case hairMatteEnabled, mistDensity, mistStartMeters, mistWarmth
        case tiltStrength, tiltAxisDegrees, hdrGainMapEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        lastAccessedAt = try container.decodeIfPresent(Date.self, forKey: .lastAccessedAt) ?? createdAt
        lensId = try container.decode(String.self, forKey: .lensId)
        aperture = try container.decode(Double.self, forKey: .aperture)
        focusPoint = try container.decodeIfPresent(FocusPointRecord.self, forKey: .focusPoint)
        focusDistanceMeters = try container.decodeIfPresent(Double.self, forKey: .focusDistanceMeters)
        filmStockId = try container.decode(String.self, forKey: .filmStockId)
        labTimingOverrides = try container.decodeIfPresent(LabTimingOverrides.self, forKey: .labTimingOverrides) ?? LabTimingOverrides()
        pipelineMode = try container.decodeIfPresent(PipelineMode.self, forKey: .pipelineMode) ?? .cinemaFull
        let legacyMode = try container.decodeIfPresent(CaptureProcessingMode.self, forKey: .captureMode)
        captureMode = legacyMode
        if let decodedCameraMode = try container.decodeIfPresent(CameraMode.self, forKey: .cameraMode) {
            cameraMode = decodedCameraMode
        } else {
            cameraMode = legacyMode.map(CameraMode.init(legacyProcessingMode:))
        }
        photosAssetIdentifier = try container.decodeIfPresent(String.self, forKey: .photosAssetIdentifier)
        captureMetadata = try container.decode(CaptureMetadata.self, forKey: .captureMetadata)
        sourceFormat = try container.decode(SourceFormat.self, forKey: .sourceFormat)
        companionFormat = try container.decodeIfPresent(SourceFormat.self, forKey: .companionFormat)
        pixelWidth = try container.decodeIfPresent(Int.self, forKey: .pixelWidth) ?? 0
        pixelHeight = try container.decodeIfPresent(Int.self, forKey: .pixelHeight) ?? 0
        depthSource = try container.decodeIfPresent(DepthSource.self, forKey: .depthSource)
        depthTelemetry = try container.decodeIfPresent(DepthSessionTelemetry.self, forKey: .depthTelemetry)
        filmEditSidecar = try container.decodeIfPresent(FilmEditSidecar.self, forKey: .filmEditSidecar)
        let decodedTarget = try container.decodeIfPresent(Double.self, forKey: .targetFocalLengthMm)
            ?? captureMetadata.exifFocalLength35mm
        targetFocalLengthMm = decodedTarget
        physicalCameraBaseFocalMm = try container.decodeIfPresent(Double.self, forKey: .physicalCameraBaseFocalMm)
            ?? decodedTarget
        let decodedZoom = try container.decodeIfPresent(Double.self, forKey: .cropZoomFactor) ?? 1.0
        cropZoomFactor = decodedZoom.isFinite ? max(1.0, decodedZoom) : 1.0
        aspectRatio = try container.decodeIfPresent(AspectRatioOption.self, forKey: .aspectRatio) ?? .native
        let decodedWidth = pixelWidth
        let decodedHeight = pixelHeight
        // Legacy sessions written before captureOrientation existed infer it from the stored
        // pixel-buffer dimensions so landscape sessions never open rotated 90°.
        captureOrientation = try container.decodeIfPresent(CameraInterfaceOrientation.self, forKey: .captureOrientation)
            ?? (decodedWidth > decodedHeight ? .landscapeRight : .portrait)
        // Stage 13A backward-compatible neutral defaults for legacy session.json files.
        hairMatteEnabled = try container.decodeIfPresent(Bool.self, forKey: .hairMatteEnabled) ?? false
        let decodedMist = try container.decodeIfPresent(Float.self, forKey: .mistDensity) ?? 0.0
        mistDensity = decodedMist.isFinite ? min(max(decodedMist, 0.0), 1.0) : 0.0
        let decodedStart = try container.decodeIfPresent(Float.self, forKey: .mistStartMeters) ?? 2.0
        mistStartMeters = decodedStart.isFinite ? min(max(decodedStart, 0.5), 15.0) : 2.0
        let decodedWarmth = try container.decodeIfPresent(Float.self, forKey: .mistWarmth) ?? 0.0
        mistWarmth = decodedWarmth.isFinite ? min(max(decodedWarmth, -1.0), 1.0) : 0.0
        let decodedTilt = try container.decodeIfPresent(Float.self, forKey: .tiltStrength) ?? 0.0
        tiltStrength = decodedTilt.isFinite ? min(max(decodedTilt, 0.0), 1.0) : 0.0
        let decodedAxis = try container.decodeIfPresent(Float.self, forKey: .tiltAxisDegrees) ?? 0.0
        tiltAxisDegrees = decodedAxis.isFinite ? min(max(decodedAxis, -90.0), 90.0) : 0.0
        hdrGainMapEnabled = try container.decodeIfPresent(Bool.self, forKey: .hdrGainMapEnabled) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(lastAccessedAt, forKey: .lastAccessedAt)
        try container.encode(lensId, forKey: .lensId)
        try container.encode(aperture, forKey: .aperture)
        try container.encodeIfPresent(focusPoint, forKey: .focusPoint)
        try container.encodeIfPresent(focusDistanceMeters, forKey: .focusDistanceMeters)
        try container.encode(filmStockId, forKey: .filmStockId)
        try container.encode(labTimingOverrides, forKey: .labTimingOverrides)
        try container.encode(pipelineMode, forKey: .pipelineMode)
        try container.encodeIfPresent(captureMode, forKey: .captureMode)
        try container.encodeIfPresent(cameraMode, forKey: .cameraMode)
        try container.encodeIfPresent(photosAssetIdentifier, forKey: .photosAssetIdentifier)
        try container.encode(captureMetadata, forKey: .captureMetadata)
        try container.encode(sourceFormat, forKey: .sourceFormat)
        try container.encodeIfPresent(companionFormat, forKey: .companionFormat)
        try container.encode(pixelWidth, forKey: .pixelWidth)
        try container.encode(pixelHeight, forKey: .pixelHeight)
        try container.encodeIfPresent(depthSource, forKey: .depthSource)
        try container.encodeIfPresent(depthTelemetry, forKey: .depthTelemetry)
        try container.encodeIfPresent(filmEditSidecar, forKey: .filmEditSidecar)
        try container.encode(targetFocalLengthMm, forKey: .targetFocalLengthMm)
        try container.encode(physicalCameraBaseFocalMm, forKey: .physicalCameraBaseFocalMm)
        try container.encode(cropZoomFactor, forKey: .cropZoomFactor)
        try container.encode(aspectRatio, forKey: .aspectRatio)
        try container.encode(captureOrientation, forKey: .captureOrientation)
        try container.encode(hairMatteEnabled, forKey: .hairMatteEnabled)
        try container.encode(mistDensity, forKey: .mistDensity)
        try container.encode(mistStartMeters, forKey: .mistStartMeters)
        try container.encode(mistWarmth, forKey: .mistWarmth)
        try container.encode(tiltStrength, forKey: .tiltStrength)
        try container.encode(tiltAxisDegrees, forKey: .tiltAxisDegrees)
        try container.encode(hdrGainMapEnabled, forKey: .hdrGainMapEnabled)
    }
}
