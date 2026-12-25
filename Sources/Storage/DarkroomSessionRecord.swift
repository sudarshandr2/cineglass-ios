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
    var captureMetadata: CaptureMetadata
    /// Primary render source format (`raw.dng` for RAW captures; `source.*` for imports).
    var sourceFormat: SourceFormat
    /// Companion processed format (`source.heic` / `source.jpg` next to `raw.dng`), when present.
    var companionFormat: SourceFormat?
    var pixelWidth: Int
    var pixelHeight: Int
    /// Provenance of the cached `depth.bin` map (`nil` = depth not estimated yet).
    var depthSource: DepthSource?
    /// Stage 9B non-destructive Chromagraph film-edit sidecar (primary grade, crossover,
    /// halation, optional 3D LUT, grain) persisted alongside the untouched `raw.dng`.
    var filmEditSidecar: FilmEditSidecar?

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
        captureMetadata: CaptureMetadata,
        sourceFormat: SourceFormat,
        companionFormat: SourceFormat? = nil,
        pixelWidth: Int,
        pixelHeight: Int,
        depthSource: DepthSource? = nil,
        filmEditSidecar: FilmEditSidecar? = nil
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
        self.captureMetadata = captureMetadata
        self.sourceFormat = sourceFormat
        self.companionFormat = companionFormat
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.depthSource = depthSource
        self.filmEditSidecar = filmEditSidecar
    }
}
