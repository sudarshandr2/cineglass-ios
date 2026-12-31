import Foundation
@preconcurrency import Photos
import UIKit

/// Concrete Stage 12B batch runner used by `BatchRenderCoordinator` for mass Batch Edit, mass
/// Export to Photos and mass Share. Reuses one `MasterRenderCoordinator`; the coordinator owns
/// serialization, cancellation, cache purges and single Depth Pro 2 load/teardown.
@MainActor
final class GalleryBatchRunner: BatchRenderRunner {
    enum Operation: Sendable {
        case edit(look: CopiedLook, categories: CopiedLookCategories)
        case exportToPhotos(look: CopiedLook?, categories: CopiedLookCategories)
        case exportToFiles(look: CopiedLook?, categories: CopiedLookCategories, directory: URL)
    }

    enum RunnerError: Error, LocalizedError, Sendable {
        case missingAsset
        case missingSourceData
        case renderUnavailable

        var errorDescription: String? {
            switch self {
            case .missingAsset: "The selected photo is no longer available."
            case .missingSourceData: "Couldn't load the selected photo."
            case .renderUnavailable: "The render pipeline is unavailable."
            }
        }
    }

    private let assetsByID: [String: PHAsset]
    private let sessionLinks: [String: UUID]
    private let sessionStore: DarkroomSessionStore
    private let photoSaver: PhotoKitSaver
    private let coordinator: MasterRenderCoordinator?
    private let library: GalleryPhotoLibrary
    private let lenses: [LensProfile]
    private let lensCatalog: [LensProfile]
    private let filmStocks: [FilmStockProfile]
    private let filmCatalog: [FilmStockProfile]
    private let operation: Operation

    private(set) var exportedURLs: [URL] = []
    private(set) var updatedLinks: [String: UUID] = [:]

    init(
        assets: [PHAsset],
        sessionLinks: [String: UUID],
        operation: Operation,
        sessionStore: DarkroomSessionStore = .shared,
        photoSaver: PhotoKitSaver = .shared,
        coordinator: MasterRenderCoordinator? = MasterRenderCoordinator.shared,
        library: GalleryPhotoLibrary = .shared,
        lenses: [LensProfile] = LensProfileLoader.loadAll(from: .main),
        lensCatalog: [LensProfile] = LensProfileLoader.loadAllCatalog(from: .main),
        filmStocks: [FilmStockProfile] = FilmStockLoader.loadAll(from: .main),
        filmCatalog: [FilmStockProfile] = FilmStockLoader.loadCatalog(from: .main)
    ) {
        self.assetsByID = Dictionary(assets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        self.sessionLinks = sessionLinks
        self.operation = operation
        self.sessionStore = sessionStore
        self.photoSaver = photoSaver
        self.coordinator = coordinator
        self.library = library
        self.lenses = lenses
        self.lensCatalog = lensCatalog
        self.filmStocks = filmStocks
        self.filmCatalog = filmCatalog
    }

    func render(itemID: String, requiresDepth: Bool) async throws {
        guard let asset = assetsByID[itemID] else { throw RunnerError.missingAsset }
        var record: DarkroomSessionRecord
        var sourceData: Data
        var companionData: Data?
        var depthMap: MetricDepthMap?
        var isPersistedSession = false

        if let sessionId = sessionLinks[itemID] ?? updatedLinks[itemID],
           let loaded = try? await sessionStore.loadSession(id: sessionId),
           let loadedSource = loaded.sourceData, !loadedSource.isEmpty {
            record = loaded.record
            sourceData = loadedSource
            companionData = loaded.companionData
            depthMap = loaded.depthMap
            isPersistedSession = true
        } else {
            guard let data = await library.requestImageData(for: asset) else {
                throw RunnerError.missingSourceData
            }
            sourceData = data
            companionData = nil
            let format = DarkroomSessionStore.detectFormat(data)
            let allLenses = lensCatalog.isEmpty ? lenses : lensCatalog
            let allStocks = filmCatalog.isEmpty ? filmStocks : filmCatalog
            let look = lookForOperation
            let initialLens: LensProfile? = look.flatMap { copied in
                allLenses.first(where: { lens in lens.id == copied.lensProfileId })
            }
            let initialStock: FilmStockProfile? = look.flatMap { copied in
                allStocks.first(where: { stock in stock.id == copied.filmStockId })
            }
            let initialAperture = look?.aperture ?? initialLens?.defaultAperture ?? 2.8
            let initialLensID = initialLens?.id ?? CameraNoneSelection.id
            let initialStockID = initialStock?.id ?? CameraNoneSelection.id
            let metadata = defaultMetadata(asset: asset, lens: initialLens, aperture: initialAperture)
            if case .edit = operation {
                let created = try await sessionStore.importPhotoSession(
                    imageData: data,
                    metadata: metadata,
                    lensId: initialLensID,
                    aperture: initialAperture,
                    filmStockId: initialStockID,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    aspectRatio: look?.aspect ?? .native,
                    captureOrientation: asset.pixelWidth > asset.pixelHeight ? .landscapeRight : .portrait
                )
                _ = try? await sessionStore.setPhotosAssetIdentifier(id: created.id, assetIdentifier: asset.localIdentifier)
                record = created
                isPersistedSession = true
            } else {
                record = DarkroomSessionRecord(
                    lensId: initialLensID,
                    aperture: initialAperture,
                    filmStockId: initialStockID,
                    captureMetadata: metadata,
                    sourceFormat: format,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    aspectRatio: look?.aspect ?? .native,
                    captureOrientation: asset.pixelWidth > asset.pixelHeight ? .landscapeRight : .portrait
                )
            }
        }

        // Apply the requested look selectively to the record (same pure helper as DarkroomState).
        if let look = lookForOperation {
            let state = CopiedLookState(
                filmStockId: record.filmStockId,
                lensProfileId: record.lensId,
                aperture: record.aperture,
                aspect: record.aspectRatio,
                lab: FilmLabSettings(record.labTimingOverrides),
                tiltStrength: record.tiltStrength,
                tiltAxisDegrees: record.tiltAxisDegrees,
                mistDensity: record.mistDensity,
                mistStartMeters: record.mistStartMeters,
                mistWarmth: record.mistWarmth,
                hairMatteEnabled: record.hairMatteEnabled
            )
            let applied = look.applying(
                to: state,
                categories: categoriesForOperation,
                lensCatalog: lensCatalog.isEmpty ? lenses : lensCatalog,
                filmCatalog: filmCatalog.isEmpty ? filmStocks : filmCatalog
            )
            record.lensId = applied.lensProfileId
            record.aperture = applied.aperture
            record.filmStockId = applied.filmStockId
            record.aspectRatio = applied.aspect
            record.labTimingOverrides = applied.lab.toOverrides()
            record.tiltStrength = applied.tiltStrength
            record.tiltAxisDegrees = applied.tiltAxisDegrees
            record.mistDensity = applied.mistDensity
            record.mistStartMeters = applied.mistStartMeters
            record.mistWarmth = applied.mistWarmth
            record.hairMatteEnabled = applied.hairMatteEnabled && !CameraNoneSelection.isNone(record.lensId)
        }

        switch operation {
        case .edit:
            if isPersistedSession {
                let updated = try await sessionStore.updateSessionParams(
                    id: record.id,
                    lensId: record.lensId,
                    aperture: record.aperture,
                    focusPoint: record.focusPoint,
                    focusDistanceMeters: record.focusDistanceMeters,
                    filmStockId: record.filmStockId,
                    labTimingOverrides: record.labTimingOverrides,
                    pipelineMode: record.pipelineMode,
                    previewJPEGData: nil,
                    aspectRatio: record.aspectRatio,
                    hairMatteEnabled: record.hairMatteEnabled,
                    mistDensity: record.mistDensity,
                    mistStartMeters: record.mistStartMeters,
                    mistWarmth: record.mistWarmth,
                    tiltStrength: record.tiltStrength,
                    tiltAxisDegrees: record.tiltAxisDegrees,
                    hdrGainMapEnabled: record.hdrGainMapEnabled
                )
                updatedLinks[itemID] = updated.id
            }
        case .exportToPhotos, .exportToFiles:
            guard let coordinator else { throw RunnerError.renderUnavailable }
            let resolved = try resolveProfiles(for: record)
            let metadata = resolvedMetadata(for: record, lens: resolved.lens, applyOptical: resolved.applyOptical)
            let payload = CapturedFramePayload(
                rawDNGData: record.sourceFormat == .dng ? sourceData : nil,
                heifData: record.sourceFormat == .dng ? companionData : sourceData,
                depthMapData: nil,
                metadata: metadata,
                pixelWidth: record.pixelWidth,
                pixelHeight: record.pixelHeight
            )
            var focusTapX: Int?
            var focusTapY: Int?
            if let point = record.focusPoint, record.pixelWidth > 0, record.pixelHeight > 0 {
                focusTapX = min(max(Int((point.x * Double(record.pixelWidth)).rounded()), 0), max(record.pixelWidth - 1, 0))
                focusTapY = min(max(Int((point.y * Double(record.pixelHeight)).rounded()), 0), max(record.pixelHeight - 1, 0))
            }
            let canonicalCrop = AspectCropper.cropZoomFactor(
                targetFocalLengthMm: record.targetFocalLengthMm,
                physicalBaseFocalMm: record.physicalCameraBaseFocalMm
            )
            let request = RenderRequest(
                mode: record.pipelineMode,
                stock: resolved.stock,
                lens: resolved.lens,
                aperture: record.aperture,
                manualFocusDistanceMeters: nil,
                focusTapX: focusTapX,
                focusTapY: focusTapY,
                overrides: record.labTimingOverrides,
                qualityTier: .fullCinemaExport,
                cropZoomFactor: max(max(1.0, record.cropZoomFactor), canonicalCrop),
                aspectRatioOption: record.aspectRatio,
                lensNativeGuide: nativeGuide(for: record),
                captureOrientation: record.captureOrientation,
                focusPointNormalized: record.focusPoint.map { SIMD2<Float>(Float($0.x), Float($0.y)) },
                fullFrameFocalLength35mm: record.physicalCameraBaseFocalMm,
                applyOptical: resolved.applyOptical,
                applyFilm: resolved.applyFilm,
                filmEngineVersion: FilmEngineVersion.current,
                retainDepthModelAfterGuided: true,
                hairMatteEnabled: resolved.applyOptical && record.hairMatteEnabled,
                mistDensity: record.mistDensity,
                mistStartMeters: record.mistStartMeters,
                mistWarmth: record.mistWarmth,
                tiltStrength: resolved.applyOptical ? record.tiltStrength : 0.0,
                tiltAxisDegrees: record.tiltAxisDegrees,
                hdrGainMapEnabled: record.hdrGainMapEnabled || ProOpticsSettings.load().hdrGainMapEnabled,
                hdrHeadroomStops: ProOpticsSettings.load().hdrHeadroomStops
            )
            let result = try await coordinator.render(
                payload: payload,
                request: request,
                cachedDepthMap: depthMap
            )
            let lights = record.labTimingOverrides.printerLightsRGB ?? SIMD3<Float>(25, 25, 25)
            let encoded = try DarkroomState.encodeExportData(
                from: result,
                metadata: metadata,
                lens: resolved.lens,
                stock: resolved.stock,
                printerLights: lights,
                lensIdOverride: resolved.applyOptical ? nil : CameraNoneSelection.id,
                filmStockIdOverride: resolved.applyFilm ? nil : CameraNoneSelection.id,
                printStockOverride: resolved.applyFilm ? nil : CameraNoneSelection.displayName,
                gainMap: result.hdrGainMap
            )
            switch operation {
            case .exportToPhotos:
                _ = try await photoSaver.save(encodedData: encoded)
            case .exportToFiles(_, _, let directory):
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let safeID = asset.localIdentifier.unicodeScalars.map { scalar -> String in
                    let v = scalar.value
                    let alnum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
                    return alnum ? String(scalar) : "_"
                }.joined()
                let url = directory.appendingPathComponent("CineGlass_Batch_\(safeID.prefix(40)).jpg")
                try encoded.write(to: url, options: .atomic)
                exportedURLs.append(url)
            case .edit:
                break
            }
        }
    }

    func purgeBetweenItems() async {
        if let coordinator {
            _ = await coordinator.purgeIdleRenderCaches()
        }
    }

    private var lookForOperation: CopiedLook? {
        switch operation {
        case .edit(let look, _): look
        case .exportToPhotos(let look, _), .exportToFiles(let look, _, _): look
        }
    }

    private var categoriesForOperation: CopiedLookCategories {
        switch operation {
        case .edit(_, let categories), .exportToPhotos(_, let categories), .exportToFiles(_, let categories, _):
            categories
        }
    }

    private func resolveProfiles(
        for record: DarkroomSessionRecord
    ) throws -> (lens: LensProfile, stock: FilmStockProfile, applyOptical: Bool, applyFilm: Bool) {
        let allLenses = lensCatalog.isEmpty ? lenses : lensCatalog
        let allStocks = filmCatalog.isEmpty ? filmStocks : filmCatalog
        guard let fallbackLens = allLenses.first, let fallbackStock = allStocks.first else {
            throw RunnerError.renderUnavailable
        }
        let applyOptical = !CameraNoneSelection.isNone(record.lensId)
        let applyFilm = !CameraNoneSelection.isNone(record.filmStockId)
        let lens = allLenses.first(where: { $0.id == record.lensId }) ?? fallbackLens
        let stock = allStocks.first(where: { $0.id == record.filmStockId }) ?? fallbackStock
        return (lens, stock, applyOptical, applyFilm)
    }

    private func nativeGuide(for record: DarkroomSessionRecord) -> String {
        let capturedID = record.captureMetadata.lensID
        if !CameraNoneSelection.isNone(capturedID),
           let lens = (lensCatalog.isEmpty ? lenses : lensCatalog).first(where: { $0.id == capturedID }) {
            return lens.aspectRatioGuide
        }
        return "4:3"
    }

    private func resolvedMetadata(
        for record: DarkroomSessionRecord,
        lens: LensProfile,
        applyOptical: Bool
    ) -> CaptureMetadata {
        let base = record.captureMetadata
        return CaptureMetadata(
            lensID: applyOptical ? lens.id : CameraNoneSelection.id,
            lensEngraving: applyOptical ? lens.engravingLabel : CameraNoneSelection.displayName,
            exifFocalLength35mm: lens.equivalentFocalLength35mm,
            hardwareZoomFactor: base.hardwareZoomFactor,
            aperture: record.aperture,
            shutterSeconds: base.shutterSeconds,
            iso: base.iso,
            ev100: base.ev100,
            focusMode: record.focusPoint == nil ? .auto : .manual,
            focusDistanceMeters: record.focusDistanceMeters ?? base.focusDistanceMeters,
            whiteBalanceKelvin: base.whiteBalanceKelvin,
            whiteBalanceTint: base.whiteBalanceTint,
            timestamp: base.timestamp
        )
    }

    private func defaultMetadata(asset: PHAsset, lens: LensProfile?, aperture: Double) -> CaptureMetadata {
        CaptureMetadata(
            lensID: lens?.id ?? CameraNoneSelection.id,
            lensEngraving: lens?.engravingLabel ?? CameraNoneSelection.displayName,
            exifFocalLength35mm: lens?.equivalentFocalLength35mm ?? 24,
            hardwareZoomFactor: 1.0,
            aperture: aperture,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 0,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: asset.creationDate ?? Date()
        )
    }
}
