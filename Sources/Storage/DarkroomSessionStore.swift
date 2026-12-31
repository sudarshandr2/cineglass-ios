import Foundation

/// Errors thrown by `DarkroomSessionStore`.
enum DarkroomSessionStoreError: Error, LocalizedError, Sendable, Equatable {
    case sessionNotFound(UUID)
    case missingSourceImage
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .sessionNotFound(let id):
            "Darkroom session \(id.uuidString) was not found."
        case .missingSourceImage:
            "The capture contained no RAW or companion image data to store."
        case .storageFailed(let detail):
            "Darkroom storage failed: \(detail)"
        }
    }
}

/// Lightweight row for the Darkroom session browser (no image or depth payloads loaded).
struct DarkroomSessionSummary: Sendable, Equatable, Identifiable {
    let record: DarkroomSessionRecord
    let previewURL: URL?
    let totalBytes: Int64
    let hasDepth: Bool

    var id: UUID { record.id }
}

/// Fully materialised session: record + original bytes + cached depth + preview.
struct LoadedDarkroomSession: Sendable {
    let record: DarkroomSessionRecord
    /// Primary render source (`raw.dng` for RAW captures, otherwise `source.heic` / `source.jpg`).
    let sourceData: Data?
    /// Companion processed image (`source.heic` / `source.jpg` next to `raw.dng`) used as the
    /// unrendered "Before" image of RAW captures.
    let companionData: Data?
    let depthMap: MetricDepthMap?
    let previewJPEGData: Data?
}

/// Local non-destructive Darkroom session store.
///
/// Each session lives in `Application Support/DarkroomSessions/<uuid>/`:
/// * `raw.dng` (ProRAW / Bayer RAW captures) or `source.heic` / `source.jpg` / `source.bin`
/// * `source.heic` / `source.jpg` companion next to `raw.dng` when the capture provided one
/// * `depth.bin` — cached `MetricDepthMap` (`MetricDepthCacheCodec`: width, height, focalLengthPx,
///   `DepthSource`, float16/float32 inverse-depth samples)
/// * `preview.jpg` — latest rendered preview (Before/After + session browser thumbnails)
/// * `session.json` — `DarkroomSessionRecord`
///
/// A clean LRU disk cap (`maxSessions` = 25, `maxTotalBytes` = 500 MB by default) evicts the
/// least-recently-used sessions after every save/update so RAW files never silently fill storage.
actor DarkroomSessionStore {
    static let shared = DarkroomSessionStore()
    static let defaultMaxSessions = 25
    static let defaultMaxTotalBytes: Int64 = 500 * 1024 * 1024
    static let depthFileName = "depth.bin"
    static let previewFileName = "preview.jpg"
    static let recordFileName = "session.json"
    /// Companion processed image candidates stored next to `raw.dng`.
    static let companionFileNames = ["source.heic", "source.jpg", "source.bin"]

    private let fileManager: FileManager
    let rootDirectory: URL
    let maxSessions: Int
    let maxTotalBytes: Int64
    private let depthEncoding: MetricDepthCacheCodec.Encoding

    init(
        rootDirectory: URL? = nil,
        maxSessions: Int = DarkroomSessionStore.defaultMaxSessions,
        maxTotalBytes: Int64 = DarkroomSessionStore.defaultMaxTotalBytes,
        depthEncoding: MetricDepthCacheCodec.Encoding = .float32
    ) {
        self.fileManager = FileManager.default
        self.rootDirectory = rootDirectory ?? Self.defaultRootDirectory()
        self.maxSessions = max(maxSessions, 1)
        self.maxTotalBytes = max(maxTotalBytes, 1)
        self.depthEncoding = depthEncoding
    }

    /// `Application Support/DarkroomSessions/`.
    nonisolated static func defaultRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("DarkroomSessions", isDirectory: true)
    }

    // MARK: - Save capture / import photo

    /// Persists a CineGlass capture (RAW DNG or companion HEIF/JPEG), its cached metric depth map,
    /// preview JPEG, and edit parameters. Enforces the LRU disk cap afterwards.
    @discardableResult
    func saveCaptureSession(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        payload: CapturedFramePayload,
        depthMap: MetricDepthMap?,
        previewJPEGData: Data?,
        lensId: String,
        aperture: Double,
        focusPoint: FocusPointRecord? = nil,
        focusDistanceMeters: Double? = nil,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        filmEditSidecar: FilmEditSidecar? = nil,
        depthTelemetry: DepthSessionTelemetry? = nil,
        targetFocalLengthMm: Double? = nil,
        physicalCameraBaseFocalMm: Double? = nil,
        cropZoomFactor: Double = 1.0,
        aspectRatio: AspectRatioOption = .native,
        captureOrientation: CameraInterfaceOrientation = .portrait,
        captureMode: CaptureProcessingMode? = nil,
        cameraMode: CameraMode? = nil,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        hdrGainMapEnabled: Bool = false
    ) throws -> DarkroomSessionRecord {
        let rawData = payload.rawDNGData.flatMap { $0.isEmpty ? nil : $0 }
        let companionData = payload.heifData.flatMap { $0.isEmpty ? nil : $0 }
        guard rawData != nil || companionData != nil else {
            throw DarkroomSessionStoreError.missingSourceImage
        }
        let directory = directory(for: id)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let primaryFormat: DarkroomSessionRecord.SourceFormat
            let companionFormat: DarkroomSessionRecord.SourceFormat?
            if let rawData {
                primaryFormat = .dng
                try write(rawData, to: directory.appendingPathComponent(primaryFormat.sourceFileName))
                if let companionData {
                    let detected = Self.detectFormat(companionData)
                    companionFormat = detected
                    try write(companionData, to: directory.appendingPathComponent(detected.sourceFileName))
                } else {
                    companionFormat = nil
                }
            } else if let companionData {
                let detected = Self.detectFormat(companionData)
                primaryFormat = detected
                companionFormat = nil
                try write(companionData, to: directory.appendingPathComponent(detected.sourceFileName))
            } else {
                throw DarkroomSessionStoreError.missingSourceImage
            }
            if let depthMap {
                try write(
                    MetricDepthCacheCodec.encode(depthMap, encoding: depthEncoding),
                    to: directory.appendingPathComponent(Self.depthFileName)
                )
            }
            if let previewJPEGData, !previewJPEGData.isEmpty {
                try write(previewJPEGData, to: directory.appendingPathComponent(Self.previewFileName))
            }
            // Canonical framing (Stage 9B-Fix-1B2): the persisted crop is floored by the single
            // formula `max(1, targetFocal / physicalBase)` so a capture can never be stored with an
            // uncropped 1.0× zoom while its focal target exceeds the physical lens base — keeping
            // Live View, capture, Darkroom preview and export 1:1. An explicit larger value from
            // the caller is preserved.
            let resolvedTarget = targetFocalLengthMm ?? payload.metadata.exifFocalLength35mm
            let resolvedBase = physicalCameraBaseFocalMm ?? resolvedTarget
            let canonicalCropZoom = AspectCropper.cropZoomFactor(
                targetFocalLengthMm: resolvedTarget,
                physicalBaseFocalMm: resolvedBase
            )
            let providedCropZoom = cropZoomFactor.isFinite ? max(1.0, cropZoomFactor) : 1.0
            let resolvedCropZoom = max(providedCropZoom, canonicalCropZoom)
            let record = DarkroomSessionRecord(
                id: id,
                createdAt: createdAt,
                lensId: lensId,
                aperture: aperture,
                focusPoint: focusPoint,
                focusDistanceMeters: focusDistanceMeters,
                filmStockId: filmStockId,
                labTimingOverrides: labTimingOverrides,
                pipelineMode: pipelineMode,
                captureMode: captureMode,
                cameraMode: cameraMode,
                captureMetadata: payload.metadata,
                sourceFormat: primaryFormat,
                companionFormat: companionFormat,
                pixelWidth: payload.pixelWidth,
                pixelHeight: payload.pixelHeight,
                depthSource: depthMap?.source,
                depthTelemetry: depthTelemetry,
                filmEditSidecar: filmEditSidecar,
                targetFocalLengthMm: resolvedTarget,
                physicalCameraBaseFocalMm: resolvedBase,
                cropZoomFactor: resolvedCropZoom,
                aspectRatio: aspectRatio,
                captureOrientation: captureOrientation,
                hairMatteEnabled: hairMatteEnabled,
                mistDensity: mistDensity,
                mistStartMeters: mistStartMeters,
                mistWarmth: mistWarmth,
                tiltStrength: tiltStrength,
                tiltAxisDegrees: tiltAxisDegrees,
                hdrGainMapEnabled: hdrGainMapEnabled
            )
            try writeRecord(record, in: directory)
            try enforceStorageLimits(protecting: [id])
            return record
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Creates a non-destructive session for a photo imported from the Photos library
    /// (ProRAW DNG, HEIF, or JPEG). Depth is estimated lazily on the first Darkroom render and
    /// then cached with `storeDepthMap(id:depthMap:)`.
    @discardableResult
    func importPhotoSession(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        imageData: Data,
        metadata: CaptureMetadata,
        lensId: String,
        aperture: Double,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        pixelWidth: Int,
        pixelHeight: Int,
        filmEditSidecar: FilmEditSidecar? = nil,
        targetFocalLengthMm: Double? = nil,
        physicalCameraBaseFocalMm: Double? = nil,
        cropZoomFactor: Double = 1.0,
        aspectRatio: AspectRatioOption = .native,
        captureOrientation: CameraInterfaceOrientation = .portrait,
        focusPoint: FocusPointRecord? = nil,
        captureMode: CaptureProcessingMode? = nil,
        cameraMode: CameraMode? = nil,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0,
        hdrGainMapEnabled: Bool = false
    ) throws -> DarkroomSessionRecord {
        guard !imageData.isEmpty else {
            throw DarkroomSessionStoreError.missingSourceImage
        }
        let directory = directory(for: id)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let format = Self.detectFormat(imageData)
            // Stage 9B: an external DNG (Photos / Files import) lands in the exact same untouched
            // master-negative path (`raw.dng`) that in-app Bayer RAW captures use.
            if format == .dng {
                _ = try importExternalDNG(imageData, into: directory)
            } else {
                try write(imageData, to: directory.appendingPathComponent(format.sourceFileName))
            }
            let record = DarkroomSessionRecord(
                id: id,
                createdAt: createdAt,
                lensId: lensId,
                aperture: aperture,
                focusPoint: focusPoint,
                focusDistanceMeters: metadata.focusDistanceMeters,
                filmStockId: filmStockId,
                labTimingOverrides: labTimingOverrides,
                pipelineMode: pipelineMode,
                captureMode: captureMode,
                cameraMode: cameraMode,
                captureMetadata: metadata,
                sourceFormat: format,
                companionFormat: nil,
                pixelWidth: max(pixelWidth, 0),
                pixelHeight: max(pixelHeight, 0),
                depthSource: nil,
                filmEditSidecar: filmEditSidecar,
                targetFocalLengthMm: targetFocalLengthMm,
                physicalCameraBaseFocalMm: physicalCameraBaseFocalMm,
                cropZoomFactor: cropZoomFactor,
                aspectRatio: aspectRatio,
                captureOrientation: captureOrientation,
                hairMatteEnabled: hairMatteEnabled,
                mistDensity: mistDensity,
                mistStartMeters: mistStartMeters,
                mistWarmth: mistWarmth,
                tiltStrength: tiltStrength,
                tiltAxisDegrees: tiltAxisDegrees,
                hdrGainMapEnabled: hdrGainMapEnabled
            )
            try writeRecord(record, in: directory)
            try enforceStorageLimits(protecting: [id])
            return record
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Stage 9B: imports an external `.dng` file into a fresh non-destructive Darkroom session,
    /// writing the untouched master negative to `raw.dng` inside the session directory.
    @discardableResult
    func importExternalDNG(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        dngData: Data,
        metadata: CaptureMetadata,
        lensId: String,
        aperture: Double,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        pixelWidth: Int,
        pixelHeight: Int,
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
    ) throws -> (record: DarkroomSessionRecord, negativeURL: URL) {
        guard !dngData.isEmpty else {
            throw DarkroomSessionStoreError.missingSourceImage
        }
        let directory = directory(for: id)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = try importExternalDNG(dngData, into: directory)
            let record = DarkroomSessionRecord(
                id: id,
                createdAt: createdAt,
                lensId: lensId,
                aperture: aperture,
                focusPoint: nil,
                focusDistanceMeters: metadata.focusDistanceMeters,
                filmStockId: filmStockId,
                labTimingOverrides: labTimingOverrides,
                pipelineMode: pipelineMode,
                captureMetadata: metadata,
                sourceFormat: .dng,
                companionFormat: nil,
                pixelWidth: max(pixelWidth, 0),
                pixelHeight: max(pixelHeight, 0),
                depthSource: nil,
                filmEditSidecar: filmEditSidecar,
                targetFocalLengthMm: targetFocalLengthMm,
                physicalCameraBaseFocalMm: physicalCameraBaseFocalMm,
                cropZoomFactor: cropZoomFactor,
                aspectRatio: aspectRatio,
                captureOrientation: captureOrientation,
                hairMatteEnabled: hairMatteEnabled,
                mistDensity: mistDensity,
                mistStartMeters: mistStartMeters,
                mistWarmth: mistWarmth,
                tiltStrength: tiltStrength,
                tiltAxisDegrees: tiltAxisDegrees,
                hdrGainMapEnabled: hdrGainMapEnabled
            )
            try writeRecord(record, in: directory)
            try enforceStorageLimits(protecting: [id])
            return (record, url)
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Writes an external DNG (Photos / Files import) into the session directory as the untouched
    /// master negative `raw.dng`.
    private func importExternalDNG(_ data: Data, into directory: URL) throws -> URL {
        guard !data.isEmpty else { throw DarkroomSessionStoreError.missingSourceImage }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("raw.dng")
        try data.write(to: url, options: .atomic)
        return url
    }

    // MARK: - Query / load

    /// Sidecars currently present in the managed vault for `id`: the untouched master negative
    /// (`raw.dng`) and the cached metric depth map (`depth.bin`). Used by `PHAdjustmentData`
    /// restore logging (`vault:load … sidecars=raw+depth|raw|depth|none`).
    func sidecarAvailability(for id: UUID) -> CineGlassAdjustmentPayload.SidecarAvailability {
        let sessionDirectory = directory(for: id)
        guard fileManager.fileExists(atPath: sessionDirectory.path) else { return .none }
        let hasRaw = fileManager.fileExists(atPath: sessionDirectory.appendingPathComponent("raw.dng").path)
        let hasDepth = fileManager.fileExists(atPath: sessionDirectory.appendingPathComponent(Self.depthFileName).path)
        switch (hasRaw, hasDepth) {
        case (true, true): return .rawAndDepth
        case (true, false): return .raw
        case (false, true): return .depth
        case (false, false): return .none
        }
    }

    /// Recent sessions ordered by most-recently-used first. Applies the LRU disk cap first.
    func listSessions() throws -> [DarkroomSessionSummary] {
        _ = try? enforceStorageLimits()
        var summaries: [DarkroomSessionSummary] = []
        for directory in sessionDirectories() {
            guard let id = Self.sessionID(fromDirectoryName: directory.lastPathComponent) else { continue }
            guard let record = try? readRecord(in: directory, id: id) else { continue }
            let previewURL = existingFile(in: directory, named: Self.previewFileName)
            let hasDepth = existingFile(in: directory, named: Self.depthFileName) != nil
            summaries.append(
                DarkroomSessionSummary(
                    record: record,
                    previewURL: previewURL,
                    totalBytes: directorySize(directory),
                    hasDepth: hasDepth
                )
            )
        }
        return summaries.sorted { lhs, rhs in
            let left = max(lhs.record.lastAccessedAt, lhs.record.createdAt)
            let right = max(rhs.record.lastAccessedAt, rhs.record.createdAt)
            if left != right { return left > right }
            return lhs.record.id.uuidString < rhs.record.id.uuidString
        }
    }

    /// Loads a session's record, original bytes, cached depth map, and preview, and touches its
    /// LRU timestamp.
    func loadSession(id: UUID) throws -> LoadedDarkroomSession {
        let directory = directory(for: id)
        var record = try loadRecordOrThrow(id: id, in: directory)
        let sourceData = existingFile(in: directory, named: record.sourceFormat.sourceFileName)
            .flatMap { try? Data(contentsOf: $0) }
        var companionData: Data?
        if record.sourceFormat == .dng {
            for name in Self.companionFileNames {
                if let url = existingFile(in: directory, named: name), let data = try? Data(contentsOf: url) {
                    companionData = data
                    break
                }
            }
        }
        var depthMap: MetricDepthMap?
        if let depthURL = existingFile(in: directory, named: Self.depthFileName),
           let depthData = try? Data(contentsOf: depthURL) {
            depthMap = MetricDepthCacheCodec.decode(depthData)
        }
        let previewJPEGData = existingFile(in: directory, named: Self.previewFileName)
            .flatMap { try? Data(contentsOf: $0) }
        record.lastAccessedAt = Date()
        try? writeRecord(record, in: directory)
        return LoadedDarkroomSession(
            record: record,
            sourceData: sourceData,
            companionData: companionData,
            depthMap: depthMap,
            previewJPEGData: previewJPEGData
        )
    }

    // MARK: - Update / cache / delete

    /// Persists edited Darkroom parameters (and optionally a fresh preview JPEG) for a session.
    @discardableResult
    func updateSessionParams(
        id: UUID,
        lensId: String,
        aperture: Double,
        focusPoint: FocusPointRecord?,
        focusDistanceMeters: Double?,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides,
        pipelineMode: PipelineMode,
        previewJPEGData: Data? = nil,
        filmEditSidecar: FilmEditSidecar? = nil,
        aspectRatio: AspectRatioOption? = nil,
        depthTelemetry: DepthSessionTelemetry? = nil,
        hairMatteEnabled: Bool? = nil,
        mistDensity: Float? = nil,
        mistStartMeters: Float? = nil,
        mistWarmth: Float? = nil,
        tiltStrength: Float? = nil,
        tiltAxisDegrees: Float? = nil,
        hdrGainMapEnabled: Bool? = nil
    ) throws -> DarkroomSessionRecord {
        let directory = directory(for: id)
        var record = try loadRecordOrThrow(id: id, in: directory)
        let now = Date()
        record.lensId = lensId
        record.aperture = aperture
        record.focusPoint = focusPoint
        record.focusDistanceMeters = focusDistanceMeters
        record.filmStockId = filmStockId
        record.labTimingOverrides = labTimingOverrides
        record.pipelineMode = pipelineMode
        if let aspectRatio {
            record.aspectRatio = aspectRatio
        }
        if let hairMatteEnabled {
            record.hairMatteEnabled = hairMatteEnabled
        }
        if let mistDensity {
            record.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        }
        if let mistStartMeters {
            record.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        }
        if let mistWarmth {
            record.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        }
        if let tiltStrength {
            record.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        }
        if let tiltAxisDegrees {
            record.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
        }
        if let hdrGainMapEnabled {
            record.hdrGainMapEnabled = hdrGainMapEnabled
        }
        if let filmEditSidecar {
            record.filmEditSidecar = filmEditSidecar
        }
        if let depthTelemetry {
            record.depthTelemetry = depthTelemetry
            if let source = depthTelemetry.source {
                record.depthSource = source
            }
        }
        record.updatedAt = now
        record.lastAccessedAt = now
        do {
            if let previewJPEGData, !previewJPEGData.isEmpty {
                try write(previewJPEGData, to: directory.appendingPathComponent(Self.previewFileName))
            }
            try writeRecord(record, in: directory)
            try enforceStorageLimits(protecting: [id])
            return record
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Lightweight record-only read of a session's persisted Photos asset link (does not load the
    /// RAW / companion binaries) — Darkroom export re-checks the link cheaply before choosing the
    /// in-place `PHContentEditingOutput` edit path.
    func photosAssetIdentifier(for id: UUID) -> String? {
        let sessionDirectory = directory(for: id)
        guard let record = try? readRecord(in: sessionDirectory, id: id) else { return nil }
        return Self.validatedPhotosAssetIdentifier(record.photosAssetIdentifier)
    }

    /// Persists the linked Photos asset `localIdentifier` on a session (Slice 9D vault) so
    /// Darkroom exports re-edit that exact Photos asset in place through `PHContentEditingOutput`
    /// instead of creating a duplicate library entry. Empty / sentinel (`"unknown"`) identifiers
    /// are rejected so the record can never feed `assetId=unknown` into a Photos save.
    @discardableResult
    func setPhotosAssetIdentifier(id: UUID, assetIdentifier: String) throws -> DarkroomSessionRecord {
        guard let validated = Self.validatedPhotosAssetIdentifier(assetIdentifier) else {
            throw DarkroomSessionStoreError.storageFailed("Invalid Photos asset identifier.")
        }
        let directory = directory(for: id)
        var record = try loadRecordOrThrow(id: id, in: directory)
        guard record.photosAssetIdentifier != validated else { return record }
        record.photosAssetIdentifier = validated
        record.updatedAt = Date()
        record.lastAccessedAt = Date()
        do {
            try writeRecord(record, in: directory)
            return record
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Trims and rejects empty / sentinel (`"unknown"`) Photos local identifiers.
    nonisolated static func validatedPhotosAssetIdentifier(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "unknown" else { return nil }
        return trimmed
    }

    /// Legacy Stage 9B sidecar writer (no longer called by app paths; retained for store API
    /// compatibility and tests of the legacy data model).
    @discardableResult
    func storeFilmEditSidecar(id: UUID, sidecar: FilmEditSidecar?) throws -> DarkroomSessionRecord {
        let directory = directory(for: id)
        var record = try loadRecordOrThrow(id: id, in: directory)
        record.filmEditSidecar = sidecar
        record.updatedAt = Date()
        do {
            try writeRecord(record, in: directory)
            try enforceStorageLimits(protecting: [id])
            return record
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Caches a newly estimated `MetricDepthMap` (first render of an imported photo, or a
    /// re-estimate after Depth Pro 2 was installed) and records its `DepthSource` plus exact
    /// Depth Pro 2 tier / input resolution / inference-ms telemetry.
    func storeDepthMap(
        id: UUID,
        depthMap: MetricDepthMap,
        telemetry: DepthSessionTelemetry? = nil
    ) throws {
        let directory = directory(for: id)
        var record = try loadRecordOrThrow(id: id, in: directory)
        do {
            try write(
                MetricDepthCacheCodec.encode(depthMap, encoding: depthEncoding),
                to: directory.appendingPathComponent(Self.depthFileName)
            )
            record.depthSource = depthMap.source
            if let telemetry {
                record.depthTelemetry = telemetry
            }
            record.updatedAt = Date()
            try writeRecord(record, in: directory)
        } catch let error as DarkroomSessionStoreError {
            throw error
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Deletes a session directory (idempotent: deleting an absent session succeeds).
    func deleteSession(id: UUID) throws {
        let directory = directory(for: id)
        guard fileManager.fileExists(atPath: directory.path) else { return }
        do {
            try fileManager.removeItem(at: directory)
        } catch {
            throw DarkroomSessionStoreError.storageFailed(error.localizedDescription)
        }
    }

    /// Total bytes occupied by all stored sessions.
    func totalDiskUsageBytes() -> Int64 {
        sessionDirectories().reduce(Int64(0)) { $0 + directorySize($1) }
    }

    /// Evicts least-recently-used sessions until both caps hold. Sessions in `protectedIDs` are
    /// never evicted. Returns the number of removed sessions.
    @discardableResult
    func enforceStorageLimits(protecting protectedIDs: Set<UUID> = []) throws -> Int {
        var entries: [(id: UUID, url: URL, bytes: Int64, sortDate: Date)] = []
        for directory in sessionDirectories() {
            guard let id = Self.sessionID(fromDirectoryName: directory.lastPathComponent) else { continue }
            let record = try? readRecord(in: directory, id: id)
            let sortDate = record.map { max($0.lastAccessedAt, $0.createdAt) } ?? .distantPast
            entries.append((id, directory, directorySize(directory), sortDate))
        }
        var totalBytes = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard entries.count > maxSessions || totalBytes > maxTotalBytes else { return 0 }
        let ordered = entries.sorted { lhs, rhs in
            if lhs.sortDate != rhs.sortDate { return lhs.sortDate < rhs.sortDate }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        var removed = 0
        for entry in ordered {
            let overCount = entries.count > maxSessions
            let overBytes = totalBytes > maxTotalBytes
            guard overCount || overBytes else { break }
            if protectedIDs.contains(entry.id) { continue }
            do {
                try fileManager.removeItem(at: entry.url)
            } catch {
                continue
            }
            entries.removeAll { $0.id == entry.id }
            totalBytes -= entry.bytes
            removed += 1
        }
        return removed
    }

    // MARK: - Format detection

    /// Magic-byte format sniffing for capture companions and imported photo bytes.
    nonisolated static func detectFormat(_ data: Data) -> DarkroomSessionRecord.SourceFormat {
        let bytes = [UInt8](data.prefix(16))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return .jpeg
        }
        if bytes.count >= 4 {
            // TIFF little-endian (`II*\0` / BigTIFF `II+\0`) or big-endian (`MM\0*`) → DNG/RAW container.
            if bytes[0] == 0x49, bytes[1] == 0x49, bytes[3] == 0x00, bytes[2] == 0x2A || bytes[2] == 0x2B {
                return .dng
            }
            if bytes[0] == 0x4D, bytes[1] == 0x4D, bytes[2] == 0x00, bytes[3] == 0x2A || bytes[3] == 0x2B {
                return .dng
            }
        }
        if bytes.count >= 12 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
            if brand.hasPrefix("hei") || brand.hasPrefix("mif1") || brand.hasPrefix("msf1") {
                return .heic
            }
        }
        return .unknown
    }

    // MARK: - Disk helpers

    private func directory(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    nonisolated private static func sessionID(fromDirectoryName name: String) -> UUID? {
        UUID(uuidString: name)
    }

    private func sessionDirectories() -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return contents.filter { url in
            Self.sessionID(fromDirectoryName: url.lastPathComponent) != nil && isDirectory(url)
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private func existingFile(in directory: URL, named name: String) -> URL? {
        let url = directory.appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    private func directorySize(_ directory: URL) -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator where !isDirectory(url) {
            if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
               let size = (attributes[.size] as? NSNumber)?.int64Value {
                total += size
            }
        }
        return total
    }

    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    private func readRecord(in directory: URL, id: UUID) throws -> DarkroomSessionRecord {
        let url = directory.appendingPathComponent(Self.recordFileName)
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(DarkroomSessionRecord.self, from: data) else {
            throw DarkroomSessionStoreError.sessionNotFound(id)
        }
        return record
    }

    private func loadRecordOrThrow(id: UUID, in directory: URL) throws -> DarkroomSessionRecord {
        guard fileManager.fileExists(atPath: directory.path) else {
            throw DarkroomSessionStoreError.sessionNotFound(id)
        }
        return try readRecord(in: directory, id: id)
    }

    private func writeRecord(_ record: DarkroomSessionRecord, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try write(data, to: directory.appendingPathComponent(Self.recordFileName))
    }
}
