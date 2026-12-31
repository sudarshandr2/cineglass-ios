import CoreGraphics
import Foundation
import ImageIO
import Metal

/// Errors raised by the Stage 6 master radiometric render coordinator.
enum MasterRenderError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case invalidInput(String)
    case renderingFailed(String)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .invalidInput(let detail): "Invalid render input: \(detail)"
        case .renderingFailed(let detail): "Render failed: \(detail)"
        case .encodingFailed: "CineGlass could not encode the rendered image."
        }
    }
}

/// Output bundle of one master render across any `PipelineMode`.
struct MasterRenderResult: @unchecked Sendable {
    let mode: PipelineMode
    let width: Int
    let height: Int
    /// Display-encoded sRGB output (`rgba16Float`, values in `[0, 1]`).
    let displayTexture: MTLTexture
    /// Linear export texture (film linear export, or the finished optical linear frame).
    let linearOutTexture: MTLTexture
    let cgImage: CGImage
    /// Encoded HEIC / JPEG bytes with CineGlass EXIF (when metadata was supplied).
    let encodedData: Data?
    let filmRender: FilmRenderOutput?
    let optical: OpticalRenderResult?
    let depthSource: DepthSource?
    /// The metric depth map consumed by the optical stages (cacheable for non-destructive re-edits).
    let depthMap: MetricDepthMap?
    /// Guided-refined working-resolution depth map for the live Darkroom Depth Map View
    /// (interactive previews only; `nil` on full exports).
    let refinedDepthMap: MetricDepthMap?
    let opticalMilliseconds: Double
    let filmMilliseconds: Double
    let totalMilliseconds: Double
    let pipelineTag: String
    /// Stage 13A: ISO 21496-1 HDR gain map bitmap computed for this full export (nil when off /
    /// no specular content). The SDR `cgImage` / `encodedData` base is untouched.
    let hdrGainMap: HDRGainMapBitmap?
}

/// Non-`MainActor` actor implementing the master radiometric render pipeline:
///
/// * `.cinemaFull` (default): Film V2 Steps 1–5 (linear exposure) → Optical
///   Stages 1–23 (scene-linear optics) → Film V2 Steps 6–15 (halation → export).
/// * `.opticalOnly`: Linear demosaic → Optical Stages 1–23 → sRGB export.
/// * `.filmOnly`: existing Stage 4 Film V2 path.
final class MasterRenderCoordinator: Sendable {
    static let shared: MasterRenderCoordinator? = try? MasterRenderCoordinator()

    private let filmPipeline: FilmPipeline
    private let spectralPipeline: SpectralFilmV3Pipeline?
    private let opticalPipeline: OpticalPipeline

    init(
        filmPipeline: FilmPipeline? = nil,
        opticalPipeline: OpticalPipeline? = nil,
        depthEstimator: (any DepthEstimatorProtocol)? = nil,
        spectralPipeline: SpectralFilmV3Pipeline? = nil
    ) throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw MasterRenderError.metalUnavailable
        }
        if let filmPipeline {
            self.filmPipeline = filmPipeline
        } else {
            do {
                self.filmPipeline = try FilmPipeline()
            } catch {
                throw MasterRenderError.renderingFailed("FilmPipeline: \(error.localizedDescription)")
            }
        }
        if let opticalPipeline {
            self.opticalPipeline = opticalPipeline
        } else {
            do {
                self.opticalPipeline = try OpticalPipeline(depthEstimator: depthEstimator)
            } catch {
                throw MasterRenderError.renderingFailed("OpticalPipeline: \(error.localizedDescription)")
            }
        }
        // Spectral V3 is opt-in (default `.v2`); a missing V3 shader set never disables V2.
        self.spectralPipeline = spectralPipeline ?? (try? SpectralFilmV3Pipeline())
    }

    /// Resolves which film engine renders the film stage. `Film: None` (`applyFilm == false`)
    /// bypasses both V2 and V3 regardless of the persisted engine version.
    static func resolvedFilmEngine(applyFilm: Bool, version: FilmEngineVersion) -> FilmEngineVersion? {
        applyFilm ? version : nil
    }

    /// Releases idle render caches across Film V2, Spectral V3/V4 and Optical 23 (transient texture
    /// pools + baked PSF atlas / distortion LUT caches). Called at the end of every master render,
    /// after the background capture queue drains (`queue:done remaining=0`) and on memory warnings
    /// so idle viewfinder RAM returns to baseline instead of holding dead 48 MP Metal textures.
    /// `clearOpticalCaches` is false for interactive Darkroom previews so PSF atlases / distortion
    /// LUTs stay cached while scrubbing sliders; full exports and queue drain / memory warnings
    /// clear them.
    @discardableResult
    func purgeIdleRenderCaches(clearOpticalCaches: Bool = true) async -> Int {
        var released = await filmPipeline.purgeIdleTextures()
        if let spectralPipeline {
            released += await spectralPipeline.purgeIdleTextures()
        }
        if clearOpticalCaches {
            released += await opticalPipeline.purgeIdleCaches()
        }
        return released
    }

    /// PhotoKit EXIF `"pipeline"` tag for the selected film engine.
    static func filmPipelineTag(for mode: PipelineMode, version: FilmEngineVersion) -> String {
        guard mode != .opticalOnly else { return mode.pipelineTag }
        switch (version, mode) {
        case (.v3, .cinemaFull): return "Optical23+SpectralV3"
        case (.v3, .filmOnly): return "SpectralV3"
        case (.v4, .cinemaFull): return "Optical23+SpectralV4"
        case (.v4, .filmOnly): return "SpectralV4"
        default: return mode.pipelineTag
        }
    }

    /// Resolves the actual active engine label for `export:start` / `capture:begin` logs from the
    /// Lens/Film bypass flags and selected film engine — mirrors `dispatchResolved` routing so
    /// logs never hardcode `Optical23+FilmV2` when Spectral V3, Neutral or Optical-only runs.
    static func resolvedPipelineTag(
        mode: PipelineMode,
        applyOptical: Bool,
        applyFilm: Bool,
        filmEngineVersion: FilmEngineVersion
    ) -> String {
        switch mode {
        case .filmOnly:
            if !applyFilm && !applyOptical { return "Neutral" }
            if !applyFilm { return PipelineMode.opticalOnly.pipelineTag }
            return filmPipelineTag(for: .filmOnly, version: filmEngineVersion)
        case .opticalOnly:
            return applyOptical ? PipelineMode.opticalOnly.pipelineTag : "Neutral"
        case .cinemaFull:
            if !applyOptical && !applyFilm { return "Neutral" }
            if !applyOptical { return filmPipelineTag(for: .filmOnly, version: filmEngineVersion) }
            if !applyFilm { return PipelineMode.opticalOnly.pipelineTag }
            return filmPipelineTag(for: .cinemaFull, version: filmEngineVersion)
        }
    }

    private func logFilmEngine(
        version: FilmEngineVersion,
        stock: FilmStockProfile,
        elapsedMilliseconds: Double,
        tier: RenderQualityTier
    ) {
        guard tier == .fullCinemaExport else { return }
        let coupler: Float
        let printGamma: Float
        if version == .v3 || version == .v4 {
            let params = SpectralFilmV3Stocks.params(for: stock)
            coupler = params.couplerStrength
            printGamma = params.printGamma
        } else {
            coupler = Float(stock.dirCoupler.densityModulation)
            printGamma = Float(stock.printStock.gammaRGB.first ?? 0)
        }
        AppSessionLogger.shared.log(
            .capture,
            "film:engine version=\(version.rawValue) stock=\(stock.id) coupler=\(String(format: "%.2f", coupler)) printGamma=\(String(format: "%.2f", printGamma)) elapsedMs=\(Int(elapsedMilliseconds.rounded()))",
            flushImmediately: true
        )
    }

    // MARK: - Public entry points

    /// Renders a captured frame through the requested pipeline mode.
    ///
    /// `cachedDepthMap` lets the Darkroom reuse a persisted `MetricDepthMap` (from a saved session
    /// or a previous interactive render) so lens / aperture / focus / film edits never re-run
    /// CoreML depth inference. When `nil`, the optical pipeline estimates depth itself.
    func render(
        payload: CapturedFramePayload,
        request: RenderRequest,
        cachedDepthMap: MetricDepthMap? = nil,
        progress: (@Sendable (OpticalStageProgress) -> Void)? = nil,
        breadcrumb: (@Sendable (String) -> Void)? = nil
    ) async throws -> MasterRenderResult {
        let clock = ContinuousClock()
        let start = clock.now
        let isFullExport = request.qualityTier == .fullCinemaExport
        if isFullExport {
            AppSessionLogger.shared.log(
                .capture,
                "render:start mode=\(request.mode.rawValue) tier=fullCinemaExport lens=\(request.lens.id) stock=\(request.stock.id) frame=\(payload.pixelWidth)x\(payload.pixelHeight) cachedDepth=\(cachedDepthMap != nil)",
                flushImmediately: true
            )
        }
        guard let metalDevice = MTLCreateSystemDefaultDevice() else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "render:failed mode=\(request.mode.rawValue) Metal unavailable",
                flushImmediately: true
            )
            throw MasterRenderError.metalUnavailable
        }
        breadcrumb?("decode")
        var decoded: MTLTexture?
        do {
            // `.up`: decode the raw landscape sensor buffer so `captureCropGeometry` applies the
            // single centered capture-orientation rotation + focal/aspect crop (Stage 9B-Fix-1B2).
            decoded = try autoreleasepool {
                try RawDemosaic.makeLinearTexture(from: payload, device: metalDevice, orientationOverride: .up)
            }
        } catch {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "render:decode-failed mode=\(request.mode.rawValue) frame=\(payload.pixelWidth)x\(payload.pixelHeight) — \(error.localizedDescription)",
                flushImmediately: true
            )
            throw MasterRenderError.invalidInput(error.localizedDescription)
        }
        let demosaicMilliseconds = OpticalPipeline.milliseconds(from: start, to: clock.now)
        let frame = RenderFrameSlot(decoded)
        decoded = nil
        var depthArchive: DepthMapArchive?
        if let depthData = payload.depthMapData {
            depthArchive = try? PropertyListDecoder().decode(DepthMapArchive.self, from: depthData)
        }
        do {
            let result = try await renderResolved(
                frame: frame,
                metadata: payload.metadata,
                depthMap: cachedDepthMap,
                depthArchive: depthArchive,
                request: request,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: demosaicMilliseconds
            )
            if isFullExport {
                AppSessionLogger.shared.log(
                    .capture,
                    "render:done mode=\(result.mode.rawValue) \(result.width)x\(result.height) depth=\(result.depthSource?.rawValue ?? "none") demosaic=\(Int(demosaicMilliseconds.rounded()))ms optical=\(Int(result.opticalMilliseconds.rounded()))ms film=\(Int(result.filmMilliseconds.rounded()))ms total=\(Int(result.totalMilliseconds.rounded()))ms pipeline=\(result.pipelineTag) encoded=\(result.encodedData?.count ?? 0)B",
                    flushImmediately: true
                )
            }
            _ = await purgeIdleRenderCaches(clearOpticalCaches: request.qualityTier == .fullCinemaExport)
            return result
        } catch {
            _ = await purgeIdleRenderCaches(clearOpticalCaches: request.qualityTier == .fullCinemaExport)
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "render:failed mode=\(request.mode.rawValue) tier=\(request.qualityTier.rawValue) frame=\(payload.pixelWidth)x\(payload.pixelHeight) — \(error.localizedDescription)",
                flushImmediately: true
            )
            throw error
        }
    }

    /// Demosaics `payload` once and returns a ≤ `maxLongEdge` linear RGB preview source for the
    /// Darkroom's `.interactivePreview` render loop. The full-resolution dimensions are reported so
    /// tap-to-focus pixel coordinates can be mapped correctly for `.fullCinemaExport`.
    func makePreviewSource(
        payload: CapturedFramePayload,
        maxLongEdge: Int = 1024
    ) async throws -> LinearPreviewSource {
        guard let metalDevice = MTLCreateSystemDefaultDevice() else {
            throw MasterRenderError.metalUnavailable
        }
        let fullTexture: MTLTexture
        do {
            // Same `.up` raw landscape decode as `render(payload:)` so the Darkroom preview
            // source and the full-resolution export share one orientation and crop frame.
            fullTexture = try autoreleasepool {
                try RawDemosaic.makeLinearTexture(from: payload, device: metalDevice, orientationOverride: .up)
            }
        } catch {
            throw MasterRenderError.invalidInput(error.localizedDescription)
        }
        let sourceWidth = fullTexture.width
        let sourceHeight = fullTexture.height
        guard sourceWidth > 0, sourceHeight > 0 else {
            throw MasterRenderError.invalidInput("Demosaiced preview texture has zero dimensions.")
        }
        let resized: (rgb: [Float], width: Int, height: Int)
        do {
            resized = try await opticalPipeline.readDownsampledTextureRGB(
                fullTexture,
                maxLongEdge: max(maxLongEdge, 1)
            )
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        return LinearPreviewSource(
            rgb: resized.rgb,
            width: resized.width,
            height: resized.height,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight
        )
    }

    /// Renders a pre-demosaiced linear RGB frame (synthetic / test / Darkroom path).
    func renderLinear(
        linearRGB: [Float],
        width: Int,
        height: Int,
        depthMap: MetricDepthMap? = nil,
        metadata: CaptureMetadata? = nil,
        request: RenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)? = nil,
        breadcrumb: (@Sendable (String) -> Void)? = nil
    ) async throws -> MasterRenderResult {
        guard width > 0, height > 0, linearRGB.count == width * height * 3 else {
            throw MasterRenderError.invalidInput("Linear RGB buffer must be width * height * 3.")
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "render:failed mode=\(request.mode.rawValue) linear \(width)x\(height) Metal unavailable",
                flushImmediately: true
            )
            throw MasterRenderError.metalUnavailable
        }
        var decoded: MTLTexture? = try Self.makeLinearTexture(rgb: linearRGB, width: width, height: height, device: device)
        let frame = RenderFrameSlot(decoded)
        decoded = nil
        let isFullExport = request.qualityTier == .fullCinemaExport
        if isFullExport {
            AppSessionLogger.shared.log(
                .capture,
                "render:start mode=\(request.mode.rawValue) tier=fullCinemaExport linear=\(width)x\(height) lens=\(request.lens.id) stock=\(request.stock.id) cachedDepth=\(depthMap != nil)",
                flushImmediately: true
            )
        }
        do {
            let result = try await renderResolved(
                frame: frame,
                metadata: metadata,
                depthMap: depthMap,
                depthArchive: nil,
                request: request,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: 0
            )
            if isFullExport {
                AppSessionLogger.shared.log(
                    .capture,
                    "render:done mode=\(result.mode.rawValue) \(result.width)x\(result.height) depth=\(result.depthSource?.rawValue ?? "none") optical=\(Int(result.opticalMilliseconds.rounded()))ms film=\(Int(result.filmMilliseconds.rounded()))ms total=\(Int(result.totalMilliseconds.rounded()))ms pipeline=\(result.pipelineTag)",
                    flushImmediately: true
                )
            }
            _ = await purgeIdleRenderCaches(clearOpticalCaches: request.qualityTier == .fullCinemaExport)
            return result
        } catch {
            _ = await purgeIdleRenderCaches(clearOpticalCaches: request.qualityTier == .fullCinemaExport)
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "render:failed mode=\(request.mode.rawValue) tier=\(request.qualityTier.rawValue) linear=\(width)x\(height) — \(error.localizedDescription)",
                flushImmediately: true
            )
            throw error
        }
    }

    // MARK: - Mode dispatch

    /// Working long-edge cap for `.fullCinemaExport` (canonical policy lives in
    /// `MemoryBudgetMonitor`): `8192 px` on ≥ 10 GB devices (full 48MP 4:3 `8064×6048` and 48MP
    /// crops render uncapped; 12MP default is untouched), `3072 px` on 8 GB devices and `2048 px`
    /// on ≤ 6 GB devices. Depth Pro 2 is unloaded before export and the optical arena recycles
    /// consumed transients so 48 MP captures export safely below Jetsam.
    static func fullExportWorkingLongEdge(totalPhysicalBytes: UInt64) -> Int {
        MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: totalPhysicalBytes)
    }

    private func renderResolved(
        frame: RenderFrameSlot,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        depthArchive: DepthMapArchive?,
        request: RenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        breadcrumb: (@Sendable (String) -> Void)?,
        demosaicMilliseconds: Double
    ) async throws -> MasterRenderResult {
        guard var sourceTexture = frame.texture else {
            throw MasterRenderError.invalidInput("Decoded frame texture was released before render.")
        }
        let sourceWidth = max(sourceTexture.width, 1)
        let sourceHeight = max(sourceTexture.height, 1)
        // A non-landscape-right capture orientation also needs the centered geometry pass: the
        // coordinator decodes RAW `.up` (raw landscape buffer), so `.portrait` / `.landscapeLeft`
        // / `.portraitUpsideDown` must go through `captureCropGeometry` to land upright.
        let requiresOrientation = request.captureOrientation != .unknown
            && request.captureOrientation != .landscapeRight
        let hasCropRequest = request.aspectRatioOption != nil
            || request.cropZoomFactor > 1.0 + 1e-6
            || requiresOrientation

        if hasCropRequest {
            let aspectRatio: Double? = request.aspectRatioOption.map {
                AspectCropper.resolvedLandscapeAspectRatio(
                    option: $0,
                    lensNativeGuide: request.lensNativeGuide
                )
            }
            let geometry = AspectCropper.captureCropGeometry(
                sourceWidth: sourceWidth,
                sourceHeight: sourceHeight,
                orientation: request.captureOrientation,
                aspectLandscapeRatio: aspectRatio,
                lensNativeGuide: request.lensNativeGuide,
                cropZoomFactor: request.cropZoomFactor
            )
            let qualityCap = request.qualityTier == .fullCinemaExport
                ? Self.fullExportWorkingLongEdge(totalPhysicalBytes: MemoryBudgetMonitor.current().totalPhysicalBytes)
                : (request.qualityTier.maxLongEdge ?? Int.max)
            var targetWidth = geometry.outputWidth
            var targetHeight = geometry.outputHeight
            if max(targetWidth, targetHeight) > qualityCap {
                let scale = Double(qualityCap) / Double(max(targetWidth, targetHeight))
                targetWidth = max(Int((Double(targetWidth) * scale).rounded()), 1)
                targetHeight = max(Int((Double(targetHeight) * scale).rounded()), 1)
            }
            if request.qualityTier == .fullCinemaExport {
                AppSessionLogger.shared.log(
                    .capture,
                    "render:crop source=\(sourceWidth)x\(sourceHeight) target=\(targetWidth)x\(targetHeight) cap=\(qualityCap)px rotation=\(geometry.rotationSteps) cropZoom=\(request.cropZoomFactor) aspect=\(request.aspectRatioOption?.rawValue ?? "native") depth=\(depthMap != nil ? "cached" : "estimate")",
                    flushImmediately: true
                )
            }
            let rect = geometry.normalizedRect
            let isIdentityCrop = geometry.rotationSteps == 0
                && abs(rect.origin.x) < 1e-6 && abs(rect.origin.y) < 1e-6
                && abs(rect.width - 1.0) < 1e-6 && abs(rect.height - 1.0) < 1e-6
                && targetWidth == sourceWidth && targetHeight == sourceHeight

            // Produce the upright cropped working texture FIRST so Depth Pro 2 always receives the
            // exact upright image the user sees (never a 90°-sideways portrait or a 4:3/16:9
            // anamorphic squash) and the metric focal matches that cropped image.
            let textureToRender: MTLTexture
            if isIdentityCrop {
                textureToRender = sourceTexture
            } else {
                textureToRender = try await opticalPipeline.cropResample(
                    texture: sourceTexture,
                    cropNormalized: rect,
                    rotationSteps: geometry.rotationSteps,
                    targetWidth: targetWidth,
                    targetHeight: targetHeight
                )
                // Stage 9B-Fix-2B: the full-sensor demosaiced frame (≈390 MB at 48 MP) is dead
                // once the centered crop exists; drop every reference before film / optical
                // allocate their 24 MP heaps. Reassigning `sourceTexture` (the last strong local
                // binding of the full-sensor frame) releases it immediately, not at scope exit.
                frame.texture = nil
                sourceTexture = textureToRender
            }

            // Effective 35 mm-equivalent focal of the ACTUAL upright cropped frame:
            // physical base (e.g. 24 mm Main) × focal crop (Q3 43 → 43/24) adjusted by the
            // aspect long-axis fraction. A Q3 43 crop therefore uses 43 mm, never 24 mm.
            let targetFocal35mm = metadata?.exifFocalLength35mm ?? request.lens.equivalentFocalLength35mm
            let physicalBase35mm = request.fullFrameFocalLength35mm
                ?? (targetFocal35mm / max(geometry.cropZoomFactor, 1.0))
            let longAxisFraction = DepthPro2MetricMath.longAxisCropFraction(
                orientedWidth: geometry.orientedWidth,
                orientedHeight: geometry.orientedHeight,
                normalizedWidth: Double(rect.width),
                normalizedHeight: Double(rect.height)
            )
            let effectiveFocal35mm = DepthPro2MetricMath.effectiveFocalLength35mm(
                physicalBaseFocal35mm: physicalBase35mm,
                longAxisCropFraction: longAxisFraction
            )

            // Depth is stored in the same upright cropped coordinates as the working frame. The
            // caller passes the IMMUTABLE base depth map; the cropped working view is always
            // derived fresh from it (never from a previously cropped map) so repeated renders can
            // never compound-crop the map.
            let resolvedDepth: MetricDepthMap?
            if let depthMap {
                resolvedDepth = Self.derivedCroppedDepthMap(depthMap, geometry: geometry)
            } else if (request.applyOptical && request.mode != .filmOnly) || request.hasMist {
                breadcrumb?("depth")
                resolvedDepth = try await opticalPipeline.estimateMetricDepth(
                    from: QueueConfinedBox(textureToRender),
                    exifFocalLength35mm: effectiveFocal35mm,
                    depthArchive: depthArchive,
                    qualityTier: request.qualityTier
                )
            } else {
                resolvedDepth = nil
            }

            // Transform tap-to-focus into the cropped working texture.
            var tapX = request.focusTapX
            var tapY = request.focusTapY
            if let point = request.focusPointNormalized {
                tapX = min(max(Int((Double(point.x) * Double(targetWidth)).rounded()), 0), max(targetWidth - 1, 0))
                tapY = min(max(Int((Double(point.y) * Double(targetHeight)).rounded()), 0), max(targetHeight - 1, 0))
            } else if let sourceTapX = request.focusTapX, let sourceTapY = request.focusTapY {
                let normalized = CGPoint(
                    x: Double(sourceTapX) / Double(sourceWidth),
                    y: Double(sourceTapY) / Double(sourceHeight)
                )
                if let mapped = AspectCropper.sourcePointInCroppedFrame(normalized, geometry: geometry) {
                    tapX = min(max(Int((Double(mapped.x) * Double(targetWidth)).rounded()), 0), max(targetWidth - 1, 0))
                    tapY = min(max(Int((Double(mapped.y) * Double(targetHeight)).rounded()), 0), max(targetHeight - 1, 0))
                } else {
                    tapX = nil
                    tapY = nil
                }
            }
            let croppedRequest = Self.withFocusTap(
                request,
                focusTapX: tapX,
                focusTapY: tapY
            )
            let rendered = try await dispatchResolved(
                inputTexture: textureToRender,
                metadata: metadata,
                depthMap: resolvedDepth,
                depthArchive: depthArchive,
                request: croppedRequest,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: demosaicMilliseconds
            )
            return Self.replacingDepth(in: rendered, with: resolvedDepth ?? rendered.depthMap)
        }

        // Legacy path (no session crop): cap `.fullCinemaExport` working resolution BEFORE Film V2
        // / Optical allocate textures. A 48MP rgba32Float frame alone is 774 MB, so 5–6 transient
        // stages would exceed 6 GB.
        if request.qualityTier == .fullCinemaExport,
           max(sourceWidth, sourceHeight) > 1,
           let device = MTLCreateSystemDefaultDevice() {
            let cap = Self.fullExportWorkingLongEdge(
                totalPhysicalBytes: MemoryBudgetMonitor.current().totalPhysicalBytes
            )
            if max(sourceWidth, sourceHeight) > cap {
                AppSessionLogger.shared.log(
                    .capture,
                    "render:cap source=\(sourceWidth)x\(sourceHeight) cap=\(cap)px tier=fullCinemaExport",
                    flushImmediately: true
                )
                let resized = try await opticalPipeline.readDownsampledTextureRGB(
                    sourceTexture,
                    maxLongEdge: cap
                )
                let capped: MTLTexture = try autoreleasepool {
                    try Self.makeLinearTexture(
                        rgb: resized.rgb,
                        width: resized.width,
                        height: resized.height,
                        device: device
                    )
                }
                frame.texture = nil
                // Tap-to-focus pixels are expressed in source-sensor coordinates: rescale them
                // into the capped working texture so retroactive focus stays on the tapped subject.
                let scaleX = Double(resized.width) / Double(sourceWidth)
                let scaleY = Double(resized.height) / Double(sourceHeight)
                let workingRequest = Self.withFocusTap(
                    request,
                    focusTapX: request.focusTapX.map {
                        min(max(Int((Double($0) * scaleX).rounded()), 0), max(resized.width - 1, 0))
                    },
                    focusTapY: request.focusTapY.map {
                        min(max(Int((Double($0) * scaleY).rounded()), 0), max(resized.height - 1, 0))
                    }
                )
                var legacyDepth = depthMap
                if legacyDepth == nil, (workingRequest.applyOptical && workingRequest.mode != .filmOnly) || workingRequest.hasMist {
                    breadcrumb?("depth")
                    let targetFocal35mm = metadata?.exifFocalLength35mm
                        ?? workingRequest.lens.equivalentFocalLength35mm
                    let physicalBase35mm = workingRequest.fullFrameFocalLength35mm ?? targetFocal35mm
                    let effectiveFocal35mm = DepthPro2MetricMath.effectiveFocalLength35mm(
                        physicalBaseFocal35mm: physicalBase35mm,
                        longAxisCropFraction: 1.0
                    )
                    legacyDepth = try await opticalPipeline.estimateMetricDepth(
                        from: QueueConfinedBox(capped),
                        exifFocalLength35mm: effectiveFocal35mm,
                        depthArchive: depthArchive,
                        qualityTier: workingRequest.qualityTier
                    )
                }
                let rendered = try await dispatchResolved(
                    inputTexture: capped,
                    metadata: metadata,
                    depthMap: legacyDepth,
                    depthArchive: depthArchive,
                    request: workingRequest,
                    progress: progress,
                    breadcrumb: breadcrumb,
                    demosaicMilliseconds: demosaicMilliseconds
                )
                return Self.replacingDepth(in: rendered, with: legacyDepth ?? rendered.depthMap)
            }
        }
        var resolvedLegacyDepth = depthMap
        if resolvedLegacyDepth == nil, (request.applyOptical && request.mode != .filmOnly) || request.hasMist {
            breadcrumb?("depth")
            let targetFocal35mm = metadata?.exifFocalLength35mm
                ?? request.lens.equivalentFocalLength35mm
            let physicalBase35mm = request.fullFrameFocalLength35mm ?? targetFocal35mm
            let effectiveFocal35mm = DepthPro2MetricMath.effectiveFocalLength35mm(
                physicalBaseFocal35mm: physicalBase35mm,
                longAxisCropFraction: 1.0
            )
            resolvedLegacyDepth = try await opticalPipeline.estimateMetricDepth(
                from: QueueConfinedBox(sourceTexture),
                exifFocalLength35mm: effectiveFocal35mm,
                depthArchive: depthArchive,
                qualityTier: request.qualityTier
            )
        }
        let rendered = try await dispatchResolved(
            inputTexture: sourceTexture,
            metadata: metadata,
            depthMap: resolvedLegacyDepth,
            depthArchive: depthArchive,
            request: request,
            progress: progress,
            breadcrumb: breadcrumb,
            demosaicMilliseconds: demosaicMilliseconds
        )
        return Self.replacingDepth(in: rendered, with: resolvedLegacyDepth ?? rendered.depthMap)
    }

    /// Derives the upright cropped working-frame depth view for `geometry` from the **immutable**
    /// base depth map (`baseDepthMap`). Maps already in cropped working coordinates pass through
    /// untouched; full-sensor base maps are cropped fresh on every call — the derivation is pure
    /// and deterministic, so repeated preview / refocus / lens-switch renders on the same base
    /// always produce identical dimensions (never a compounding 1/cropZoom shrink).
    ///
    /// Callers must NEVER overwrite the base map with the returned view (Stage 10C Bug 1).
    static func derivedCroppedDepthMap(
        _ map: MetricDepthMap,
        geometry: CaptureCropGeometry
    ) -> MetricDepthMap {
        if map.matchesCroppedFrame(geometry) {
            return map
        }
        let rect = geometry.normalizedRect
        let swapsAxes = geometry.rotationSteps % 2 == 1
        let nativeWidth = Double(swapsAxes ? map.height : map.width)
        let nativeHeight = Double(swapsAxes ? map.width : map.height)
        let cropWidth = max(Int((nativeWidth * Double(rect.width)).rounded()), 1)
        let cropHeight = max(Int((nativeHeight * Double(rect.height)).rounded()), 1)
        return AspectCropper.cropDepthMap(
            map,
            geometry: geometry,
            outputWidth: cropWidth,
            outputHeight: cropHeight
        )
    }

    private static func replacingDepth(
        in rendered: MasterRenderResult,
        with depthMap: MetricDepthMap?
    ) -> MasterRenderResult {
        MasterRenderResult(
            mode: rendered.mode,
            width: rendered.width,
            height: rendered.height,
            displayTexture: rendered.displayTexture,
            linearOutTexture: rendered.linearOutTexture,
            cgImage: rendered.cgImage,
            encodedData: rendered.encodedData,
            filmRender: rendered.filmRender,
            optical: rendered.optical,
            depthSource: rendered.depthSource,
            depthMap: depthMap,
            refinedDepthMap: rendered.refinedDepthMap,
            opticalMilliseconds: rendered.opticalMilliseconds,
            filmMilliseconds: rendered.filmMilliseconds,
            totalMilliseconds: rendered.totalMilliseconds,
            pipelineTag: rendered.pipelineTag,
            hdrGainMap: rendered.hdrGainMap
        )
    }

    private static func withFocusTap(
        _ request: RenderRequest,
        focusTapX: Int?,
        focusTapY: Int?
    ) -> RenderRequest {
        RenderRequest(
            mode: request.mode,
            stock: request.stock,
            lens: request.lens,
            aperture: request.aperture,
            manualFocalLengthMM: request.manualFocalLengthMM,
            manualFocusDistanceMeters: request.manualFocusDistanceMeters,
            focusTapX: focusTapX,
            focusTapY: focusTapY,
            overrides: request.overrides,
            qualityTier: request.qualityTier,
            applyGlare: request.applyGlare,
            applyDistortion: request.applyDistortion,
            maxCoCPx: request.maxCoCPx,
            backgroundSamplesOverride: request.backgroundSamplesOverride,
            foregroundSamplesOverride: request.foregroundSamplesOverride,
            cropZoomFactor: request.cropZoomFactor,
            aspectRatioOption: request.aspectRatioOption,
            lensNativeGuide: request.lensNativeGuide,
            captureOrientation: request.captureOrientation,
            focusPointNormalized: nil,
            fullFrameFocalLength35mm: request.fullFrameFocalLength35mm,
            guidedDepthUpsampleEnabled: request.guidedDepthUpsampleEnabled,
            guidedDepthUpsampleStrength: request.guidedDepthUpsampleStrength,
            applyOptical: request.applyOptical,
            applyFilm: request.applyFilm,
            filmEngineVersion: request.filmEngineVersion,
            retainDepthModelAfterGuided: request.retainDepthModelAfterGuided,
            hairMatteEnabled: request.hairMatteEnabled,
            mistDensity: request.mistDensity,
            mistStartMeters: request.mistStartMeters,
            mistWarmth: request.mistWarmth,
            tiltStrength: request.tiltStrength,
            tiltAxisDegrees: request.tiltAxisDegrees,
            hdrGainMapEnabled: request.hdrGainMapEnabled,
            hdrHeadroomStops: request.hdrHeadroomStops
        )
    }

    private func dispatchResolved(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        depthArchive: DepthMapArchive?,
        request: RenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        breadcrumb: (@Sendable (String) -> Void)?,
        demosaicMilliseconds: Double
    ) async throws -> MasterRenderResult {
        // Lens: None / Film: None pipeline bypass. Optical23 (depth + bokeh + finishing) is skipped
        // when `applyOptical == false`; Film V2 is skipped when `applyFilm == false`; both off
        // produces a clean neutral sRGB export straight from the demosaiced linear frame.
        switch request.mode {
        case .filmOnly:
            if !request.applyFilm && !request.applyOptical {
                return try await runNeutral(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    request: request,
                    demosaicMilliseconds: demosaicMilliseconds,
                    breadcrumb: breadcrumb
                )
            }
            if !request.applyFilm {
                return try await runOpticalOnly(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    depthArchive: depthArchive,
                    request: request,
                    progress: progress,
                    breadcrumb: breadcrumb,
                    demosaicMilliseconds: demosaicMilliseconds
                )
            }
            return try await runFilmOnly(
                inputTexture: inputTexture,
                metadata: metadata,
                depthMap: depthMap,
                request: request,
                demosaicMilliseconds: demosaicMilliseconds,
                breadcrumb: breadcrumb
            )
        case .opticalOnly:
            if !request.applyOptical {
                return try await runNeutral(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    request: request,
                    demosaicMilliseconds: demosaicMilliseconds,
                    breadcrumb: breadcrumb
                )
            }
            return try await runOpticalOnly(
                inputTexture: inputTexture,
                metadata: metadata,
                depthMap: depthMap,
                depthArchive: depthArchive,
                request: request,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: demosaicMilliseconds
            )
        case .cinemaFull:
            if !request.applyOptical && !request.applyFilm {
                return try await runNeutral(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    request: request,
                    demosaicMilliseconds: demosaicMilliseconds,
                    breadcrumb: breadcrumb
                )
            }
            if !request.applyOptical {
                return try await runFilmOnly(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    request: request,
                    demosaicMilliseconds: demosaicMilliseconds,
                    breadcrumb: breadcrumb
                )
            }
            if !request.applyFilm {
                return try await runOpticalOnly(
                    inputTexture: inputTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    depthArchive: depthArchive,
                    request: request,
                    progress: progress,
                    breadcrumb: breadcrumb,
                    demosaicMilliseconds: demosaicMilliseconds
                )
            }
            return try await runCinemaFull(
                inputTexture: inputTexture,
                metadata: metadata,
                depthMap: depthMap,
                depthArchive: depthArchive,
                request: request,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: demosaicMilliseconds
            )
        }
    }

    /// Clean neutral pass-through (Lens: None + Film: None): linear demosaic → working crop →
    /// sRGB OETF → CGImage/encode. No depth inference, no Optical23, no Film V2.
    private func runNeutral(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        request: RenderRequest,
        demosaicMilliseconds: Double,
        breadcrumb: (@Sendable (String) -> Void)?
    ) async throws -> MasterRenderResult {
        breadcrumb?("encode")
        let start = ContinuousClock.now
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MasterRenderError.metalUnavailable
        }
        var resized: (rgb: [Float], width: Int, height: Int)
        do {
            let edge = max(inputTexture.width, inputTexture.height)
            resized = try await opticalPipeline.readDownsampledTextureRGB(
                inputTexture,
                maxLongEdge: max(edge, 1)
            )
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        // Stage 13A: volumetric mist in scene-linear space before the sRGB OETF (CPU mirror; the
        // depth map was lazily estimated by the coordinator when `request.hasMist` is true).
        if request.hasMist, let depthMap {
            // In-place CPU mirror avoids duplicating the full working-res RGB buffer at 48 MP.
            VolumetricMistMath.applyInPlace(
                rgb: &resized.rgb,
                width: resized.width,
                height: resized.height,
                depthMap: depthMap,
                density: request.mistDensity,
                startMeters: request.mistStartMeters,
                warmth: request.mistWarmth
            )
        }
        let placeholderTexture = try Self.makeLinearTexture(
            rgb: [0, 0, 0],
            width: 1,
            height: 1,
            device: device
        )
        let displayRGB = resized.rgb
            .map(Self.linearToSRGB)
            .map(PhotoKitSaver.sanitizedDisplayValue)
        let gainMap: HDRGainMapBitmap? = request.wantsHDRGainMap
            ? HDRGainMapExporter.makeGainMapCPU(
                hdrLinearRGB: resized.rgb,
                sdrDisplayRGB: displayRGB,
                width: resized.width,
                height: resized.height,
                headroomStops: request.hdrHeadroomStops
            )
            : nil
        let cgImage: CGImage
        do {
            cgImage = try autoreleasepool {
                try PhotoKitSaver.makeSRGBImage(
                    fromRGB: displayRGB,
                    width: resized.width,
                    height: resized.height
                )
            }
        } catch {
            throw MasterRenderError.encodingFailed
        }
        let encodedData: Data? = try autoreleasepool {
            guard let metadata else { return nil }
            let tag = FilmExifTag(
                lensId: metadata.lensID,
                filmStockId: CameraNoneSelection.id,
                printStock: CameraNoneSelection.displayName,
                printerLightsRGB: [25.0, 25.0, 25.0],
                pipeline: "Neutral"
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: resized.width,
                height: resized.height,
                metadata: metadata,
                filmTag: tag,
                gainMap: gainMap
            )
        }
        let total = demosaicMilliseconds + OpticalPipeline.milliseconds(from: start, to: ContinuousClock.now)
        return MasterRenderResult(
            mode: request.mode,
            width: resized.width,
            height: resized.height,
            displayTexture: placeholderTexture,
            linearOutTexture: placeholderTexture,
            cgImage: cgImage,
            encodedData: encodedData,
            filmRender: nil,
            optical: nil,
            depthSource: nil,
            depthMap: nil,
            refinedDepthMap: nil,
            opticalMilliseconds: 0,
            filmMilliseconds: 0,
            totalMilliseconds: total,
            pipelineTag: "Neutral",
            hdrGainMap: gainMap
        )
    }

    /// Pure linear → sRGB display encoding (OETF) used by the neutral bypass export.
    static func linearToSRGB(_ value: Float) -> Float {
        let clamped = min(max(value.isFinite ? value : 0, 0), 1)
        if clamped <= 0.0031308 { return clamped * 12.92 }
        return 1.055 * pow(clamped, 1.0 / 2.4) - 0.055
    }

    private func runFilmOnly(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        request: RenderRequest,
        demosaicMilliseconds: Double,
        breadcrumb: (@Sendable (String) -> Void)?
    ) async throws -> MasterRenderResult {
        let engine = Self.resolvedFilmEngine(applyFilm: request.applyFilm, version: request.filmEngineVersion) ?? .v2
        breadcrumb?("film")
        let pipelineTag = Self.filmPipelineTag(for: .filmOnly, version: engine)
        let filmInput = try await applyMistIfNeeded(
            inputTexture: inputTexture,
            depthMap: depthMap,
            request: request
        )
        // Keep a pre-display scene-linear reference across the `sending` film-pipeline handoff ONLY
        // when an HDR gain map is requested; released immediately after the gain map is computed so
        // HDR-off Film Only renders keep the exact baseline 48 MP memory profile.
        var filmInputBox: RenderTextureBox? = request.wantsHDRGainMap ? RenderTextureBox(filmInput) : nil
        let film: FilmRenderOutput
        do {
            if engine == .v3 || engine == .v4 {
                guard let spectralPipeline else {
                    throw MasterRenderError.renderingFailed("Spectral film pipeline is unavailable on this device.")
                }
                // Stage 10E: Spectral V3/V4 use neutral scene-linear preparation (virtual
                // exposure only) — the V2 CAT16 stock-gel chromatic warping is skipped so balanced
                // whites stay genuinely clean and all stock colour comes from the 3D spectral +
                // OKLab pipeline. V2's own prepare path below is untouched.
                let prepared = try await filmPipeline.prepareNeutralExposure(
                    linearTexture: filmInput,
                    stock: request.stock,
                    overrides: request.overrides
                )
                do {
                    film = try await spectralPipeline.render(
                        linearTexture: prepared.linearTexture,
                        stock: request.stock,
                        overrides: request.overrides,
                        metadata: metadata,
                        pipelineTag: pipelineTag,
                        applyEVOverride: false,
                        version: engine,
                        preview: request.qualityTier.isInteractive,
                        onPhase: breadcrumb
                    )
                } catch {
                    await filmPipeline.releaseNeutralExposure(prepared)
                    throw error
                }
                await filmPipeline.releaseNeutralExposure(prepared)
            } else {
                film = try await filmPipeline.render(
                    linearTexture: filmInput,
                    stock: request.stock,
                    metadata: metadata,
                    overrides: request.overrides,
                    pipelineTag: pipelineTag,
                    onPhase: breadcrumb
                )
            }
        } catch let error as MasterRenderError {
            throw error
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        logFilmEngine(
            version: engine,
            stock: request.stock,
            elapsedMilliseconds: film.renderMilliseconds,
            tier: request.qualityTier
        )
        var encodedData = film.encodedData
        var gainMap: HDRGainMapBitmap?
        if let box = filmInputBox {
            gainMap = await hdrGainMapIfNeeded(
                hdrLinearTexture: box.texture,
                sdrDisplayTexture: film.displayTexture,
                request: request
            )
        }
        filmInputBox = nil
        if let gainMap, let metadata {
            let filmTag = FilmExifTag(
                lensId: metadata.lensID,
                filmStockId: request.stock.id,
                printStock: request.stock.printStock.name,
                printerLightsRGB: [
                    film.timing.printerLightsRGB.x,
                    film.timing.printerLightsRGB.y,
                    film.timing.printerLightsRGB.z
                ],
                pipeline: pipelineTag
            )
            // Re-encode through the same 10-bit deep HEIC path (displayRGB) so enabling HDR never
            // downgrades the SDR base to the 8-bit preview `cgImage`.
            if let hdrEncoded = try? autoreleasepool(invoking: { () -> Data in
                let displayRGB = film.displayRGB()
                guard !displayRGB.isEmpty else { throw PhotoKitSaveError.encodingFailed }
                return try PhotoKitSaver.encodeImageWithMetadata(
                    displayRGB: displayRGB,
                    width: film.width,
                    height: film.height,
                    metadata: metadata,
                    filmTag: filmTag,
                    gainMap: gainMap
                )
            }) {
                encodedData = hdrEncoded
            }
        }
        return MasterRenderResult(
            mode: .filmOnly,
            width: film.width,
            height: film.height,
            displayTexture: film.displayTexture,
            linearOutTexture: film.linearOutTexture,
            cgImage: film.cgImage,
            encodedData: encodedData,
            filmRender: film,
            optical: nil,
            depthSource: depthMap?.source,
            depthMap: depthMap,
            refinedDepthMap: nil,
            opticalMilliseconds: 0,
            filmMilliseconds: film.renderMilliseconds,
            totalMilliseconds: demosaicMilliseconds + film.renderMilliseconds,
            pipelineTag: pipelineTag,
            hdrGainMap: gainMap
        )
    }

    private func runOpticalOnly(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        depthArchive: DepthMapArchive?,
        request: RenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        breadcrumb: (@Sendable (String) -> Void)?,
        demosaicMilliseconds: Double
    ) async throws -> MasterRenderResult {
        let opticalRequest = OpticalRenderRequest(
            linearTexture: inputTexture,
            lens: request.lens,
            aperture: request.aperture,
            focusTapX: request.focusTapX,
            focusTapY: request.focusTapY,
            manualFocusDistanceMeters: request.manualFocusDistanceMeters,
            manualFocalLengthMM: request.manualFocalLengthMM,
            maxCoCPx: request.maxCoCPx,
            qualityTier: request.qualityTier,
            backgroundSamples: request.backgroundSamplesOverride,
            foregroundSamples: request.foregroundSamplesOverride,
            rlIterations: nil,
            applyGlare: request.applyGlare,
            applyDistortion: request.applyDistortion,
            produceDisplayOutput: true,
            depthMap: depthMap,
            depthArchive: depthArchive,
            exifFocalLength35mm: metadata?.exifFocalLength35mm,
            depthRGBLinear: nil,
            guidedDepthUpsampleStrength: request.resolvedGuidedDepthUpsampleStrength,
            captureRefinedDepth: request.qualityTier == .interactivePreview,
            unloadDepthModelAfterGuided: request.qualityTier == .fullCinemaExport && !request.retainDepthModelAfterGuided,
            hairMatteEnabled: request.hairMatteEnabled,
            mistDensity: request.mistDensity,
            mistStartMeters: request.mistStartMeters,
            mistWarmth: request.mistWarmth,
            tiltStrength: request.tiltStrength,
            tiltAxisDegrees: request.tiltAxisDegrees
        )
        if request.resolvedGuidedDepthUpsampleStrength > 1e-4 {
            breadcrumb?("guided")
        }
        let optical: OpticalRenderResult
        do {
            optical = try await opticalPipeline.render(request: opticalRequest, progress: progress)
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        guard let displayTexture = optical.displayTexture else {
            throw MasterRenderError.renderingFailed("Optical pipeline did not produce a display texture.")
        }
        let displayRGBA: [Float]
        do {
            displayRGBA = try await opticalPipeline.readResultTextureRGBA(optical, display: true)
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        // Stage 9A P0: clamp every display sample to a finite [0, 1] before CGImage / HEIC encoding.
        let displayRGB = OpticalPipeline.rgbFromRGBA(displayRGBA).map(PhotoKitSaver.sanitizedDisplayValue)
        var gainMap: HDRGainMapBitmap?
        if request.wantsHDRGainMap, let displayTex = optical.displayTexture {
            gainMap = await hdrGainMapIfNeeded(
                hdrLinearTexture: optical.linearTexture,
                sdrDisplayTexture: displayTex,
                request: request
            )
        }
        breadcrumb?("encode")
        let cgImage: CGImage
        do {
            cgImage = try autoreleasepool {
                try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: optical.width, height: optical.height)
            }
        } catch {
            throw MasterRenderError.encodingFailed
        }
        let encodedData: Data? = try autoreleasepool {
            guard let metadata else { return nil }
            let filmTag = FilmExifTag(
                lensId: request.applyOptical ? metadata.lensID : CameraNoneSelection.id,
                filmStockId: request.applyFilm ? request.stock.id : CameraNoneSelection.id,
                printStock: request.applyFilm ? request.stock.printStock.name : CameraNoneSelection.displayName,
                printerLightsRGB: [25.0, 25.0, 25.0],
                pipeline: PipelineMode.opticalOnly.pipelineTag
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: optical.width,
                height: optical.height,
                metadata: metadata,
                filmTag: filmTag,
                gainMap: gainMap
            )
        }
        return MasterRenderResult(
            mode: .opticalOnly,
            width: optical.width,
            height: optical.height,
            displayTexture: displayTexture,
            linearOutTexture: optical.linearTexture,
            cgImage: cgImage,
            encodedData: encodedData,
            filmRender: nil,
            optical: optical,
            depthSource: optical.depthSource,
            depthMap: optical.depthMap,
            refinedDepthMap: optical.refinedDepthMap,
            opticalMilliseconds: optical.renderMilliseconds,
            filmMilliseconds: 0,
            totalMilliseconds: demosaicMilliseconds + optical.renderMilliseconds,
            pipelineTag: PipelineMode.opticalOnly.pipelineTag,
            hdrGainMap: gainMap
        )
    }

    private func runCinemaFull(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        depthArchive: DepthMapArchive?,
        request: RenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        breadcrumb: (@Sendable (String) -> Void)?,
        demosaicMilliseconds: Double
    ) async throws -> MasterRenderResult {
        let engine = Self.resolvedFilmEngine(applyFilm: request.applyFilm, version: request.filmEngineVersion) ?? .v2
        let usesSpectral = engine == .v3 || engine == .v4
        let optical: OpticalRenderResult
        var v2Context: FilmSessionContext?
        do {
            if usesSpectral {
                // Stage 10E: neutral scene-linear preparation for V3/V4 (virtual exposure only;
                // no CAT16 stock-gel chromatic warping). Optical 23 operates on neutral exposed light.
                let neutral = try await filmPipeline.prepareNeutralExposure(
                    linearTexture: inputTexture,
                    stock: request.stock,
                    overrides: request.overrides
                )
                do {
                    if request.resolvedGuidedDepthUpsampleStrength > 1e-4 {
                        breadcrumb?("guided")
                    }
                    optical = try await opticalPipeline.render(
                        request: makeCinemaOpticalRequest(
                            linearTexture: neutral.linearTexture,
                            metadata: metadata,
                            depthMap: depthMap,
                            depthArchive: depthArchive,
                            request: request
                        ),
                        progress: progress
                    )
                } catch {
                    await filmPipeline.releaseNeutralExposure(neutral)
                    throw error
                }
                await filmPipeline.releaseNeutralExposure(neutral)
            } else {
                // Film V2 Steps 2-5 (unchanged): Light Analysis → Lab Timing → CAT16 + Virtual Exposure.
                let prepared: FilmLinearExposure
                do {
                    prepared = try await filmPipeline.prepareLinearExposure(
                        linearTexture: inputTexture,
                        stock: request.stock,
                        metadata: metadata,
                        overrides: request.overrides,
                        pipelineTag: PipelineMode.cinemaFull.pipelineTag,
                        priorMilliseconds: 0
                    )
                } catch {
                    throw MasterRenderError.renderingFailed(error.localizedDescription)
                }
                v2Context = prepared.context
                do {
                    if request.resolvedGuidedDepthUpsampleStrength > 1e-4 {
                        breadcrumb?("guided")
                    }
                    optical = try await opticalPipeline.render(
                        request: makeCinemaOpticalRequest(
                            linearTexture: prepared.linearTexture,
                            metadata: metadata,
                            depthMap: depthMap,
                            depthArchive: depthArchive,
                            request: request
                        ),
                        progress: progress
                    )
                } catch {
                    await filmPipeline.releasePreparedInput(prepared)
                    throw error
                }
                // Stage 9B-Fix-2B: release the Step 5 scene-linear exposure copy before finishing.
                await filmPipeline.releasePreparedInput(prepared)
            }
        } catch let error as MasterRenderError {
            throw error
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        // Film stage: V2 Steps 6-15 (default) or Spectral V3/V4 (opt-in 3D color science).
        let pipelineTag = Self.filmPipelineTag(for: .cinemaFull, version: engine)
        breadcrumb?("film")
        let film: FilmRenderOutput
        do {
            if usesSpectral {
                guard let spectralPipeline else {
                    throw MasterRenderError.renderingFailed("Spectral film pipeline is unavailable on this device.")
                }
                // The neutral prepare above already applied manual negative EV, so the spectral
                // engine runs with `applyEVOverride: false`.
                film = try await spectralPipeline.render(
                    linearTexture: optical.linearTexture,
                    stock: request.stock,
                    overrides: request.overrides,
                    metadata: metadata,
                    pipelineTag: pipelineTag,
                    applyEVOverride: false,
                    version: engine,
                    preview: request.qualityTier.isInteractive,
                    onPhase: breadcrumb
                )
            } else {
                guard let context = v2Context else {
                    throw MasterRenderError.renderingFailed("Missing Film V2 session context.")
                }
                film = try await filmPipeline.finishFromLinearExposure(
                    linearTexture: optical.linearTexture,
                    context: context,
                    onPhase: breadcrumb
                )
            }
        } catch let error as MasterRenderError {
            throw error
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        logFilmEngine(
            version: engine,
            stock: request.stock,
            elapsedMilliseconds: film.renderMilliseconds,
            tier: request.qualityTier
        )
        var encodedData = film.encodedData
        let gainMap = await hdrGainMapIfNeeded(
            hdrLinearTexture: optical.linearTexture,
            sdrDisplayTexture: film.displayTexture,
            request: request
        )
        if let gainMap, let metadata {
            let filmTag = FilmExifTag(
                lensId: request.applyOptical ? metadata.lensID : CameraNoneSelection.id,
                filmStockId: request.applyFilm ? request.stock.id : CameraNoneSelection.id,
                printStock: request.applyFilm ? request.stock.printStock.name : CameraNoneSelection.displayName,
                printerLightsRGB: [
                    film.timing.printerLightsRGB.x,
                    film.timing.printerLightsRGB.y,
                    film.timing.printerLightsRGB.z
                ],
                pipeline: pipelineTag
            )
            if let hdrEncoded = try? autoreleasepool(invoking: { () -> Data in
                let displayRGB = film.displayRGB()
                guard !displayRGB.isEmpty else { throw PhotoKitSaveError.encodingFailed }
                return try PhotoKitSaver.encodeImageWithMetadata(
                    displayRGB: displayRGB,
                    width: film.width,
                    height: film.height,
                    metadata: metadata,
                    filmTag: filmTag,
                    gainMap: gainMap
                )
            }) {
                encodedData = hdrEncoded
            }
        }
        return MasterRenderResult(
            mode: .cinemaFull,
            width: film.width,
            height: film.height,
            displayTexture: film.displayTexture,
            linearOutTexture: film.linearOutTexture,
            cgImage: film.cgImage,
            encodedData: encodedData,
            filmRender: film,
            optical: optical,
            depthSource: optical.depthSource,
            depthMap: optical.depthMap,
            refinedDepthMap: optical.refinedDepthMap,
            opticalMilliseconds: optical.renderMilliseconds,
            filmMilliseconds: film.renderMilliseconds,
            totalMilliseconds: demosaicMilliseconds + optical.renderMilliseconds + film.renderMilliseconds,
            pipelineTag: pipelineTag,
            hdrGainMap: gainMap
        )
    }

    private func makeCinemaOpticalRequest(
        linearTexture: MTLTexture,
        metadata: CaptureMetadata?,
        depthMap: MetricDepthMap?,
        depthArchive: DepthMapArchive?,
        request: RenderRequest
    ) -> OpticalRenderRequest {
        OpticalRenderRequest(
            linearTexture: linearTexture,
            lens: request.lens,
            aperture: request.aperture,
            focusTapX: request.focusTapX,
            focusTapY: request.focusTapY,
            manualFocusDistanceMeters: request.manualFocusDistanceMeters,
            manualFocalLengthMM: request.manualFocalLengthMM,
            maxCoCPx: request.maxCoCPx,
            qualityTier: request.qualityTier,
            backgroundSamples: request.backgroundSamplesOverride,
            foregroundSamples: request.foregroundSamplesOverride,
            rlIterations: nil,
            applyGlare: request.applyGlare,
            applyDistortion: request.applyDistortion,
            produceDisplayOutput: false,
            depthMap: depthMap,
            depthArchive: depthArchive,
            exifFocalLength35mm: metadata?.exifFocalLength35mm,
            depthRGBLinear: nil,
            guidedDepthUpsampleStrength: request.resolvedGuidedDepthUpsampleStrength,
            captureRefinedDepth: request.qualityTier == .interactivePreview,
            unloadDepthModelAfterGuided: request.qualityTier == .fullCinemaExport && !request.retainDepthModelAfterGuided,
            hairMatteEnabled: request.hairMatteEnabled,
            mistDensity: request.mistDensity,
            mistStartMeters: request.mistStartMeters,
            mistWarmth: request.mistWarmth,
            tiltStrength: request.tiltStrength,
            tiltAxisDegrees: request.tiltAxisDegrees
        )
    }

    // MARK: - Stage 13A helpers

    /// Applies volumetric mist to a scene-linear texture when requested (0-cost identity otherwise).
    private func applyMistIfNeeded(
        inputTexture: MTLTexture,
        depthMap: MetricDepthMap?,
        request: RenderRequest
    ) async throws -> MTLTexture {
        guard request.hasMist else { return inputTexture }
        guard let depthMap, let mistPass = VolumetricMistPass.shared else {
            throw MasterRenderError.renderingFailed("Volumetric mist pass or depth map is unavailable.")
        }
        return try await mistPass.apply(
            to: inputTexture,
            depthMap: depthMap,
            density: request.mistDensity,
            startMeters: request.mistStartMeters,
            warmth: request.mistWarmth
        )
    }

    /// Computes the compact quarter-res HDR gain map for full exports when enabled (nil otherwise
    /// or when the scene has no specular content above SDR white).
    private func hdrGainMapIfNeeded(
        hdrLinearTexture: MTLTexture,
        sdrDisplayTexture: MTLTexture,
        request: RenderRequest
    ) async -> HDRGainMapBitmap? {
        guard request.wantsHDRGainMap, let hdrExporter = HDRGainMapExporter.shared else { return nil }
        do {
            let bitmap = try await hdrExporter.makeGainMap(
                hdrLinearTexture: hdrLinearTexture,
                sdrDisplayTexture: sdrDisplayTexture,
                headroomStops: request.hdrHeadroomStops
            )
            if let bitmap {
                AppSessionLogger.shared.log(
                    .export,
                    "hdr:gainmap dims=\(bitmap.width)x\(bitmap.height) stops=\(String(format: "%.1f", bitmap.headroomStops)) mapBytes=\(bitmap.pixels.count) specular=true"
                )
            }
            return bitmap
        } catch {
            AppSessionLogger.shared.log(
                .export,
                level: .warning,
                "hdr:gainmap-failed \(error.localizedDescription)"
            )
            return nil
        }
    }

    // MARK: - Helpers

    /// Sendable reference box for an immutable Metal texture that must stay readable after being
    /// handed to an actor as a `sending` parameter (Stage 13A HDR gain map pre-display input).
    private final class RenderTextureBox: @unchecked Sendable {
        let texture: MTLTexture

        init(_ texture: MTLTexture) {
            self.texture = texture
        }
    }

    /// Single-owner slot for the full-sensor demosaiced frame so the coordinator can drop it as
    /// soon as the centered crop / working-cap texture exists (frees ≈390 MB for a 48 MP capture
    /// before the film pool and optical heaps allocate).
    private final class RenderFrameSlot: @unchecked Sendable {
        var texture: MTLTexture?

        init(_ texture: MTLTexture?) {
            self.texture = texture
        }
    }

    private static func makeLinearTexture(
        rgb: [Float],
        width: Int,
        height: Int,
        device: MTLDevice
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MasterRenderError.renderingFailed("Unable to allocate the linear input texture.")
        }
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        let copied: Bool = rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
            return true
        }
        guard copied else {
            throw MasterRenderError.invalidInput("Unable to upload the linear input texture.")
        }
        return texture
    }
}
