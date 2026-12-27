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
    private let opticalPipeline: OpticalPipeline

    init(
        filmPipeline: FilmPipeline? = nil,
        opticalPipeline: OpticalPipeline? = nil,
        depthEstimator: (any DepthEstimatorProtocol)? = nil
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
            return result
        } catch {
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
            return result
        } catch {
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
    /// `MemoryBudgetMonitor`): `6000 px` on ≥ 10 GB devices (~24 MP at 3:2), `3072 px` on 8 GB
    /// devices and `2048 px` on ≤ 6 GB devices. Depth Pro 2 is unloaded before export and the
    /// optical arena recycles consumed transients so 48 MP captures export safely below Jetsam.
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

            // Keep the cached depth in FULL-sensor coordinates: estimate on the uncropped texture
            // first when needed, then crop/rotate ONCE for this dispatch to the exact cropped
            // working dimensions so the depth map aligns 1:1 with the cropped RGB pixels. The
            // full-sensor map is returned in `MasterRenderResult` for caching and cropped
            // identically (never double-cropped) by each later preview/export. Depth Pro 2 sees
            // the full (uncropped) frame, so its metric `f_px` must use that frame's physical
            // focal (`target / cropZoomFactor`) — never the zoomed target focal — otherwise
            // metric distances are off by the focal crop factor.
            let fullDepthMap: MetricDepthMap?
            if let depthMap {
                fullDepthMap = depthMap
            } else if !isIdentityCrop, request.mode != .filmOnly {
                breadcrumb?("depth")
                let targetFocal35mm = metadata?.exifFocalLength35mm ?? request.lens.equivalentFocalLength35mm
                let fullFrameFocal35mm = request.fullFrameFocalLength35mm
                    ?? (targetFocal35mm / max(geometry.cropZoomFactor, 1.0))
                fullDepthMap = try await opticalPipeline.estimateMetricDepth(
                    from: QueueConfinedBox(sourceTexture),
                    exifFocalLength35mm: fullFrameFocal35mm,
                    depthArchive: depthArchive,
                    qualityTier: request.qualityTier
                )
            } else {
                if isIdentityCrop, request.mode != .filmOnly {
                    // Identity crop: `OpticalPipeline.render` estimates depth internally after the
                    // `guided` marker; emit the stage marker for stream completeness.
                    breadcrumb?("depth")
                }
                fullDepthMap = nil
            }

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

            // Crop/rotate the cached depth map to match the rendered crop exactly — but keep the
            // native depth resolution inside the crop region (never upsample the depth map to
            // 24 MP). Full-sensor depth is estimated from the ≤ 768 px optical probe (e.g. ~768×576
            // for 4:3), so a 3:2 Q3 43 crop spans ~429×286 coarse samples; the Metal
            // `GuidedDepthUpsampler` refines that coarse map against the full-resolution cropped RGB
            // guide before Signed CoC, so edges snap to the guide instead of inheriting bilinear
            // blur (Stage 9B-Fix-2).
            let croppedDepth: MetricDepthMap?
            if let fullDepthMap, !isIdentityCrop {
                let rect = geometry.normalizedRect
                let swapsAxes = geometry.rotationSteps % 2 == 1
                let nativeWidth = Double(swapsAxes ? fullDepthMap.height : fullDepthMap.width)
                let nativeHeight = Double(swapsAxes ? fullDepthMap.width : fullDepthMap.height)
                let nativeCropWidth = max(Int((nativeWidth * Double(rect.width)).rounded()), 1)
                let nativeCropHeight = max(Int((nativeHeight * Double(rect.height)).rounded()), 1)
                let nativeLongEdge = max(nativeCropWidth, nativeCropHeight)
                let targetLongEdge = max(targetWidth, targetHeight)
                let depthWidth = nativeLongEdge > targetLongEdge ? targetWidth : nativeCropWidth
                let depthHeight = nativeLongEdge > targetLongEdge ? targetHeight : nativeCropHeight
                croppedDepth = AspectCropper.cropDepthMap(
                    fullDepthMap,
                    geometry: geometry,
                    outputWidth: depthWidth,
                    outputHeight: depthHeight
                )
            } else {
                croppedDepth = fullDepthMap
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
                depthMap: croppedDepth,
                depthArchive: depthArchive,
                request: croppedRequest,
                progress: progress,
                breadcrumb: breadcrumb,
                demosaicMilliseconds: demosaicMilliseconds
            )
            // Return the full-sensor depth map for caching; only the working copy was cropped.
            if let fullDepthMap, !isIdentityCrop {
                return MasterRenderResult(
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
                    depthMap: fullDepthMap,
                    refinedDepthMap: rendered.refinedDepthMap,
                    opticalMilliseconds: rendered.opticalMilliseconds,
                    filmMilliseconds: rendered.filmMilliseconds,
                    totalMilliseconds: rendered.totalMilliseconds,
                    pipelineTag: rendered.pipelineTag
                )
            }
            return rendered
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
                let workingTexture: MTLTexture = try autoreleasepool {
                    try Self.makeLinearTexture(
                        rgb: resized.rgb,
                        width: resized.width,
                        height: resized.height,
                        device: device
                    )
                }
                frame.texture = nil
                // Releases the over-cap full-sensor frame immediately (last local binding).
                sourceTexture = workingTexture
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
                return try await dispatchResolved(
                    inputTexture: workingTexture,
                    metadata: metadata,
                    depthMap: depthMap,
                    depthArchive: depthArchive,
                    request: workingRequest,
                    progress: progress,
                    breadcrumb: breadcrumb,
                    demosaicMilliseconds: demosaicMilliseconds
                )
            }
        }
        return try await dispatchResolved(
            inputTexture: sourceTexture,
            metadata: metadata,
            depthMap: depthMap,
            depthArchive: depthArchive,
            request: request,
            progress: progress,
            breadcrumb: breadcrumb,
            demosaicMilliseconds: demosaicMilliseconds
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
            guidedDepthUpsampleStrength: request.guidedDepthUpsampleStrength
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
        switch request.mode {
        case .filmOnly:
            return try await runFilmOnly(
                inputTexture: inputTexture,
                metadata: metadata,
                request: request,
                demosaicMilliseconds: demosaicMilliseconds,
                breadcrumb: breadcrumb
            )
        case .opticalOnly:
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

    private func runFilmOnly(
        inputTexture: sending MTLTexture,
        metadata: CaptureMetadata?,
        request: RenderRequest,
        demosaicMilliseconds: Double,
        breadcrumb: (@Sendable (String) -> Void)?
    ) async throws -> MasterRenderResult {
        breadcrumb?("film")
        let film: FilmRenderOutput
        do {
            film = try await filmPipeline.render(
                linearTexture: inputTexture,
                stock: request.stock,
                metadata: metadata,
                overrides: request.overrides,
                pipelineTag: PipelineMode.filmOnly.pipelineTag,
                onPhase: breadcrumb
            )
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        return MasterRenderResult(
            mode: .filmOnly,
            width: film.width,
            height: film.height,
            displayTexture: film.displayTexture,
            linearOutTexture: film.linearOutTexture,
            cgImage: film.cgImage,
            encodedData: film.encodedData,
            filmRender: film,
            optical: nil,
            depthSource: nil,
            depthMap: nil,
            refinedDepthMap: nil,
            opticalMilliseconds: 0,
            filmMilliseconds: film.renderMilliseconds,
            totalMilliseconds: demosaicMilliseconds + film.renderMilliseconds,
            pipelineTag: PipelineMode.filmOnly.pipelineTag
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
            unloadDepthModelAfterGuided: request.qualityTier == .fullCinemaExport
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
                lensId: metadata.lensID,
                filmStockId: request.stock.id,
                printStock: request.stock.printStock.name,
                printerLightsRGB: [25.0, 25.0, 25.0],
                pipeline: PipelineMode.opticalOnly.pipelineTag
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: optical.width,
                height: optical.height,
                metadata: metadata,
                filmTag: filmTag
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
            pipelineTag: PipelineMode.opticalOnly.pipelineTag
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
        // Film V2 Steps 2-5: Light Analysis → Lab Timing → CAT16 + Virtual Exposure.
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
        // Optical Stages 1-23 operate on scene-linear exposed light. The request (which retains
        // `prepared.linearTexture`) is scoped to this block so its reference is released right
        // after the optical render completes, before `releasePreparedInput`.
        let optical: OpticalRenderResult
        do {
            let opticalRequest = OpticalRenderRequest(
                linearTexture: prepared.linearTexture,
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
                unloadDepthModelAfterGuided: request.qualityTier == .fullCinemaExport
            )
            if request.resolvedGuidedDepthUpsampleStrength > 1e-4 {
                breadcrumb?("guided")
            }
            do {
                optical = try await opticalPipeline.render(request: opticalRequest, progress: progress)
            } catch {
                throw MasterRenderError.renderingFailed(error.localizedDescription)
            }
        }
        // Extract the context first so `prepared` (which retains the Step 5 exposure texture) is
        // no longer referenced after `releasePreparedInput`.
        let context = prepared.context
        // Stage 9B-Fix-2B: the Step 5 scene-linear exposure copy (pool-owned, px × 16 B —
        // 216 MB at the 24 MP cap) is dead once the optical engine has produced its own result;
        // release it before the finishing phase allocates its Steps 6–15 intermediates.
        await filmPipeline.releasePreparedInput(prepared)
        // Film V2 Steps 6-15: Halation → Negative/DIR/Grain/Fade → Print → Viewing →
        // Oklab Hunt → Dye Matrix + Export (EXIF pipeline "Optical23+FilmV2").
        breadcrumb?("film")
        let film: FilmRenderOutput
        do {
            film = try await filmPipeline.finishFromLinearExposure(
                linearTexture: optical.linearTexture,
                context: context,
                onPhase: breadcrumb
            )
        } catch {
            throw MasterRenderError.renderingFailed(error.localizedDescription)
        }
        return MasterRenderResult(
            mode: .cinemaFull,
            width: film.width,
            height: film.height,
            displayTexture: film.displayTexture,
            linearOutTexture: film.linearOutTexture,
            cgImage: film.cgImage,
            encodedData: film.encodedData,
            filmRender: film,
            optical: optical,
            depthSource: optical.depthSource,
            depthMap: optical.depthMap,
            refinedDepthMap: optical.refinedDepthMap,
            opticalMilliseconds: optical.renderMilliseconds,
            filmMilliseconds: film.renderMilliseconds,
            totalMilliseconds: demosaicMilliseconds + optical.renderMilliseconds + film.renderMilliseconds,
            pipelineTag: PipelineMode.cinemaFull.pipelineTag
        )
    }

    // MARK: - Helpers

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
