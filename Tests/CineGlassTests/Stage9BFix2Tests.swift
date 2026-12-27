import Foundation
import Metal
import Testing
import UIKit
@testable import CineGlass

/// Stage 9B-Fix-2 verification suite:
/// 1. Real-Metal RGB-guided depth upsampling tightens a coarse depth edge onto a sharp RGB
///    boundary (transition ≤ 2 px) without shifting flat-region metric depth (< 0.01 m).
/// 2. `MemoryBudgetMonitor` 6000 px (24 MP) export cap on ≥ 10 GB devices + Auto-48MP crop math
///    for Q3 43 → ~4500×3000 from 8064×6048 (instead of ~2250×1500 from a 12 MP readout).
/// 3. Depth Pro 2 catalog (S/B/L/H+, 5 resolution presets, shared `depthpro2-fov` head).
/// 4. Darkroom Depth Map View colormap / focus-band math and the guided-upsample hook defaults.
@Suite("Stage 9B-Fix-2 guided depth upsample, 24 MP export cap, Auto-48MP & Depth Pro 2 catalog")
struct Stage9BFix2Tests {
    // MARK: - Helpers

    private static func makeMetal() throws -> (device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        return (device, queue, library)
    }

    private static func transitionColumnCount(
        row: [Float],
        low: Float,
        high: Float,
        lowerFraction: Float = 0.05,
        upperFraction: Float = 0.95
    ) -> Int {
        let lowThreshold = low + lowerFraction * (high - low)
        let highThreshold = low + upperFraction * (high - low)
        return row.filter { $0 > lowThreshold && $0 < highThreshold }.count
    }

    // MARK: - 1. Real Metal guided depth upsampling

    @Test("RGB-guided depth upsampling snaps a coarse depth edge to the RGB boundary (<= 2 px) and preserves flat depth")
    func guidedDepthUpsampleEdgeSharpness() async throws {
        let metal = try Self.makeMetal()
        let upsampler = try GuidedDepthUpsampler(device: metal.device, library: metal.library)
        // Production-like 2400×1600 frame: Fast Guided Filter working grid downsamples to
        // 1024×683 and the 480×320 coarse depth map gives ~2.1 working px per coarse texel
        // (~1.8× coarser than the 576→683 production ratio on a 4000×6000 frame; radius 10
        // still snaps the depth step to the RGB edge with a 0 px transition).
        let width = 2400
        let height = 1600
        let coarseWidth = 480
        let coarseHeight = 320
        let nearDepth: Float = 2.0
        let farDepth: Float = 5.0
        let edgeX = width / 2

        // Sharp vertical RGB step edge in the full-resolution guide.
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let value: Float = x < edgeX ? 0.02 : 0.90
                let index = (y * width + x) * 3
                rgb[index] = value
                rgb[index + 1] = value * 0.96
                rgb[index + 2] = value * 0.90
            }
        }
        let guide = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            rgb: rgb,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )

        // Coarse (480×320) depth step: 2 m on the left half, 5 m on the right half.
        var coarse = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                coarse[y * coarseWidth + x] = x < coarseWidth / 2 ? nearDepth : farDepth
            }
        }
        let output = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: metal.device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        let guidedOptions = GuidedDepthUpsampleOptions(
            isEnabled: true,
            strength: 1.0,
            radius: 10,
            sigmaSpatial: 1.0,
            sigmaRange: 0.10
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: output,
            options: guidedOptions,
            commandQueue: metal.queue
        )
        let refined = try #require(GuidedDepthUpsampler.readDepthMeters(from: output))
        #expect(refined.count == width * height)
        #expect(refined.allSatisfy { $0.isFinite && $0 > 0 })

        let middleRow = Array(refined[(height / 2) * width..<((height / 2) + 1) * width])
        let transitionWidth = Self.transitionColumnCount(row: middleRow, low: nearDepth, high: farDepth)
        #expect(transitionWidth <= 2, "guided edge transition \(transitionWidth) px")

        // Flat interior depths must not shift (error < 0.01 m on both sides, outside the
        // 10-working-px box radius ≈ 24 full-res px).
        var maxLeftError: Float = 0
        var maxRightError: Float = 0
        for y in 0..<height {
            for x in 0..<width {
                let value = refined[y * width + x]
                if x < edgeX - 80 {
                    maxLeftError = max(maxLeftError, abs(value - nearDepth))
                } else if x > edgeX + 80 {
                    maxRightError = max(maxRightError, abs(value - farDepth))
                }
            }
        }
        #expect(maxLeftError < 0.01, "left interior depth error \(maxLeftError)") 
        #expect(maxRightError < 0.01, "right interior depth error \(maxRightError)")

        // The depth step aligns with the RGB boundary (within 2 px).
        let firstFarColumn = middleRow.firstIndex(where: { $0 >= (nearDepth + farDepth) * 0.5 }) ?? -1
        #expect(abs(firstFarColumn - edgeX) <= 2, "edge landed at column \(firstFarColumn), RGB edge at \(edgeX)")

        // The hook is real: strength 0 falls back to plain bilinear resampling (wider transition).
        let baselineOutput = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: metal.device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: baselineOutput,
            options: GuidedDepthUpsampleOptions(isEnabled: false, strength: 0.0),
            commandQueue: metal.queue
        )
        let baseline = try #require(GuidedDepthUpsampler.readDepthMeters(from: baselineOutput))
        let baselineRow = Array(baseline[(height / 2) * width..<((height / 2) + 1) * width])
        let baselineTransition = Self.transitionColumnCount(row: baselineRow, low: nearDepth, high: farDepth)
        #expect(baselineTransition > transitionWidth, "bilinear baseline \(baselineTransition) px vs guided \(transitionWidth) px")
        #expect(baselineTransition >= 3, "bilinear blend must span the coarse cell boundary")
    }

    // MARK: - 2. 24 MP export cap + Auto-48MP crop math

    @Test("MemoryBudgetMonitor caps full export at 6000 px on >=10 GB, 3072 px on 8 GB and 2048 px on <=6 GB")
    func fullExportCapPolicy() {
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 16_000_000_000) == 6000)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 12_000_000_000) == 6000)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 11_400_000_000) == 6000)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 10_000_000_000) == 6000)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 9_999_999_999) == 3072)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 8_000_000_000) == 3072)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 6_000_000_000) == 2048)
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 4_000_000_000) == 2048)
        // MasterRenderCoordinator delegates to the canonical MemoryBudgetMonitor policy.
        #expect(MasterRenderCoordinator.fullExportWorkingLongEdge(totalPhysicalBytes: 11_400_000_000) == 6000)
        #expect(MasterRenderCoordinator.fullExportWorkingLongEdge(totalPhysicalBytes: 8_000_000_000) == 3072)
        #expect(MemoryBudgetMonitor.fullExportHighMemoryLongEdge == 6000)
    }

    @Test("Auto-48MP crop math yields ~4500x3000 for Q3 43 from 8064x6048 instead of ~2250x1500")
    func auto48MPCropAndPolicy() throws {
        let q3Zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: 43, physicalBaseFocalMm: 24)
        #expect(abs(q3Zoom - 43.0 / 24.0) < 1e-9)
        #expect(q3Zoom > Auto48MPReadoutPolicy.cropZoomThreshold)

        let landscape48 = AspectCropper.captureCropGeometry(
            sourceWidth: 8064,
            sourceHeight: 6048,
            orientation: .landscapeRight,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "3:2",
            cropZoomFactor: q3Zoom
        )
        let megapixels48 = Double(landscape48.outputWidth * landscape48.outputHeight) / 1_000_000.0
        #expect(abs(landscape48.outputWidth - 4500) <= 2, "48MP Q3 43 width \(landscape48.outputWidth)")
        #expect(abs(landscape48.outputHeight - 3000) <= 2, "48MP Q3 43 height \(landscape48.outputHeight)")
        #expect(megapixels48 > 13.4 && megapixels48 < 13.6)

        let landscape12 = AspectCropper.captureCropGeometry(
            sourceWidth: 4032,
            sourceHeight: 3024,
            orientation: .landscapeRight,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "3:2",
            cropZoomFactor: q3Zoom
        )
        #expect(landscape12.outputWidth == 2250)
        #expect(landscape12.outputHeight == 1500)
        let megapixels12 = Double(landscape12.outputWidth * landscape12.outputHeight) / 1_000_000.0
        #expect(megapixels12 > 3.3 && megapixels12 < 3.5)
        #expect(megapixels48 / megapixels12 > 3.8, "48 MP readout yields ~4x the cropped pixels")

        // Portrait Q3 43: ~3000x4500 from 48 MP vs 1500x2250 from 12 MP.
        let portrait48 = AspectCropper.captureCropGeometry(
            sourceWidth: 8064,
            sourceHeight: 6048,
            orientation: .portrait,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "3:2",
            cropZoomFactor: q3Zoom
        )
        #expect(abs(portrait48.outputWidth - 3000) <= 2)
        #expect(abs(portrait48.outputHeight - 4500) <= 2)
        let portrait12 = AspectCropper.captureCropGeometry(
            sourceWidth: 4032,
            sourceHeight: 3024,
            orientation: .portrait,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "3:2",
            cropZoomFactor: q3Zoom
        )
        #expect(portrait12.outputWidth == 1500)
        #expect(portrait12.outputHeight == 2250)

        // Policy: Native Film cropped on the 24 mm Main sensor auto-selects 48 MP ProRAW readout.
        let fullResolutions = [
            PhotoDimensions(width: 4032, height: 3024),
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 8064, height: 6048)
        ]
        let autoResolved = Auto48MPReadoutPolicy.resolvedResolution(
            mode: .nativeFilm,
            requested: .mp12,
            supported: fullResolutions,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: q3Zoom,
            userSelectedResolutionExplicitly: false
        )
        #expect(autoResolved == .mp48)
        for focal in [28.0, 35.0, 43.0, 50.0, 51.0] {
            let zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: focal, physicalBaseFocalMm: 24)
            #expect(Auto48MPReadoutPolicy.shouldAutoRequest48MP(
                mode: .nativeFilm,
                isMainSensor: true,
                nativeFocalLength35mm: 24,
                cropZoomFactor: zoom,
                available: [.mp12, .mp24, .mp48],
                userSelectedResolutionExplicitly: false
            ), "expected auto-48MP at \(focal)mm")
        }

        // No crop (24 mm) / below threshold zoom does not trigger auto-48MP.
        #expect(!Auto48MPReadoutPolicy.shouldAutoRequest48MP(
            mode: .nativeFilm,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: 1.0,
            available: [.mp12, .mp24, .mp48],
            userSelectedResolutionExplicitly: false
        ))
        #expect(!Auto48MPReadoutPolicy.shouldAutoRequest48MP(
            mode: .nativeFilm,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: 1.12,
            available: [.mp12, .mp24, .mp48],
            userSelectedResolutionExplicitly: false
        ))

        // Explicit user resolution override is respected.
        let explicit12 = Auto48MPReadoutPolicy.resolvedResolution(
            mode: .nativeFilm,
            requested: .mp12,
            supported: fullResolutions,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: q3Zoom,
            userSelectedResolutionExplicitly: true
        )
        #expect(explicit12 == .mp12)

        // Telephoto / Ultra Wide sensors never trigger the Main-sensor 48MP override.
        #expect(!Auto48MPReadoutPolicy.shouldAutoRequest48MP(
            mode: .nativeFilm,
            isMainSensor: false,
            nativeFocalLength35mm: 100,
            cropZoomFactor: 2.0,
            available: [.mp12, .mp24, .mp48],
            userSelectedResolutionExplicitly: false
        ))

        // Process Zero stays 12 MP Bayer RAW even when cropped on the Main sensor.
        let processZero = Auto48MPReadoutPolicy.resolvedResolution(
            mode: .processZero,
            requested: .mp12,
            supported: fullResolutions,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: q3Zoom,
            userSelectedResolutionExplicitly: false
        )
        #expect(processZero == .mp12)

        // Low-light / non-48MP active format: graceful fallback to 12 MP without throwing.
        let twelveOnly = [PhotoDimensions(width: 4032, height: 3024)]
        let lowLight = Auto48MPReadoutPolicy.resolvedResolution(
            mode: .nativeFilm,
            requested: .mp12,
            supported: twelveOnly,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: q3Zoom,
            userSelectedResolutionExplicitly: false
        )
        #expect(lowLight == .mp12)
        let lowLightProRAW = Auto48MPReadoutPolicy.resolvedResolution(
            mode: .appleProRAW,
            requested: .mp48,
            supported: twelveOnly,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            isMainSensor: true,
            nativeFocalLength35mm: 24,
            cropZoomFactor: q3Zoom,
            userSelectedResolutionExplicitly: false
        )
        #expect(lowLightProRAW == .mp12)
    }

    // MARK: - 3. Depth Pro 2 catalog (referenced here for gate completeness)

    @Test("Depth Pro 2 catalog resolves S/B/L/H+, 5 resolution presets and shared depthpro2-fov")
    func depthPro2Catalog() throws {
        #expect(DepthPro2ModelTier.allCases.map(\.shortName) == ["S", "B", "L", "H+"])
        #expect(DepthPro2ModelTier.h.rawValue == "depthpro2-h_w4")
        #expect(DepthPro2ResolutionFunction.allCases.count == 5)
        #expect(DepthPro2ResolutionPreference.presets.count == 5)
        #expect(DepthPro2FOVModel.shared.modelID == "depthpro2-fov_512x896")
        #expect(ModelManifest.depthPro2FOV.packageDirectoryName == "depthpro2-fov_512x896.mlpackage")
        for tier in DepthPro2ModelTier.allCases {
            let manifest = ModelManifest.depthPro2(for: tier)
            #expect(manifest.modelID == tier.modelID)
            #expect(tier.huggingFaceTreeURLString.contains(tier.packageDirectoryName))
            #expect(!tier.packageDirectoryName.contains("fov"))
        }
        let fov = DepthPro2FOVModel.shared
        #expect(fov.huggingFaceTreeURLString.contains("depthpro2-fov_512x896.mlpackage"))
        #expect(DepthPro2CoreMLEstimator.equivalentFocalLengthMM(
            horizontalFOVDegrees: 0,
            verticalFOVDegrees: 40
        ) != nil)
    }

    // MARK: - 4. Darkroom Depth Map View + guided hook defaults

    @Test("Depth map focus band highlights the active focus plane and Inferno colormap is perceptually ordered")
    func depthMapVisualizerMath() {
        #expect(DepthMapVisualizer.isInFocusBand(depthMeters: 2.0, focusDistanceMeters: 2.0))
        #expect(DepthMapVisualizer.isInFocusBand(depthMeters: 2.2, focusDistanceMeters: 2.0))
        #expect(!DepthMapVisualizer.isInFocusBand(depthMeters: 5.0, focusDistanceMeters: 2.0))
        #expect(!DepthMapVisualizer.isInFocusBand(depthMeters: 2.0, focusDistanceMeters: nil))
        #expect(!DepthMapVisualizer.isInFocusBand(depthMeters: 0, focusDistanceMeters: 2.0))
        // Changing the focus plane moves the highlighted band (live tap-to-focus update).
        #expect(!DepthMapVisualizer.isInFocusBand(depthMeters: 0.7, focusDistanceMeters: 2.0))
        #expect(DepthMapVisualizer.isInFocusBand(depthMeters: 0.7, focusDistanceMeters: 0.7))

        let far = DepthMapVisualizer.infernoColor(at: 0.0)
        let mid = DepthMapVisualizer.infernoColor(at: 0.5)
        let near = DepthMapVisualizer.infernoColor(at: 1.0)
        let luminance: (SIMD3<Float>) -> Float = { $0.x * 0.2126 + $0.y * 0.7152 + $0.z * 0.0722 }
        #expect(luminance(far) < luminance(mid))
        #expect(luminance(mid) < luminance(near))
        #expect(luminance(near) > 0.85, "near subjects are bright yellow-white")
        #expect(luminance(far) < 0.05, "far subjects are deep near-black purple")
        #expect(DepthMapVisualizer.infernoColor(at: -1) == far)
        #expect(DepthMapVisualizer.infernoColor(at: 2) == near)

        // Real rasterization of a refined metric depth map + focus band.
        var inverse = [Float](repeating: 0, count: 16 * 12)
        for y in 0..<12 {
            for x in 0..<16 {
                inverse[y * 16 + x] = x < 8 ? 0.5 : 0.125 // 2 m near half, 8 m far half
            }
        }
        let map = MetricDepthMap(width: 16, height: 12, inverseDepth: inverse, focalLengthPx: 500, source: .depthPro2Global)
        let image = DepthMapVisualizer.makeImage(from: map, targetLongEdge: 64, focusDistanceMeters: 2.0)
        #expect(image != nil)
        #expect(image?.cgImage?.width == 16)
        #expect(image?.cgImage?.height == 12)
    }

    @Test("Guided depth upsampling hook defaults ON for cinemaFull and fullCinemaExport, with explicit override")
    func guidedDepthHookDefaults() throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let cinemaFull = RenderRequest(mode: .cinemaFull, stock: stock, lens: lens, qualityTier: .interactivePreview)
        #expect(cinemaFull.resolvedGuidedDepthUpsampleStrength == 1.0)
        let fullExport = RenderRequest(mode: .opticalOnly, stock: stock, lens: lens, qualityTier: .fullCinemaExport)
        #expect(fullExport.resolvedGuidedDepthUpsampleStrength == 1.0)
        let interactiveOpticalOnly = RenderRequest(mode: .opticalOnly, stock: stock, lens: lens, qualityTier: .interactivePreview)
        #expect(interactiveOpticalOnly.resolvedGuidedDepthUpsampleStrength == 0.0)
        let explicitOn = RenderRequest(
            mode: .opticalOnly,
            stock: stock,
            lens: lens,
            qualityTier: .interactivePreview,
            guidedDepthUpsampleEnabled: true,
            guidedDepthUpsampleStrength: 0.45
        )
        #expect(abs(explicitOn.resolvedGuidedDepthUpsampleStrength - 0.45) < 1e-9)
        let explicitOff = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            qualityTier: .fullCinemaExport,
            guidedDepthUpsampleEnabled: false
        )
        #expect(explicitOff.resolvedGuidedDepthUpsampleStrength == 0.0)
        #expect(GuidedDepthUniforms.make(
            fullWidth: 6000, fullHeight: 4000, coarseWidth: 1536, coarseHeight: 1024
        ).image == SIMD4<UInt32>(6000, 4000, 1536, 1024))
        #expect(MemoryLayout<GuidedDepthUniforms>.stride == 64)
    }

    // MARK: - 5. Stage 9B-Fix-2B hang root-cause regression tests

    @Test("Guided depth upsampler is bounded to radius 1...16 and completes a 4500x3000 (Auto-48MP crop) pass")
    func guidedDepthHighResolutionCompletes() async throws {
        // Stage 9B-Fix-3 Fast Guided Filter: working-guide box radius is bounded to 1...16
        // (≤ 33 taps/axis at ≤ 1024 px long edge) so every pass stays a short, bounded dispatch.
        #expect(GuidedDepthUpsampleOptions.maximumRadius == 16)
        #expect(GuidedDepthUpsampleOptions(radius: 3).radius == 3)
        #expect(GuidedDepthUpsampleOptions(radius: 0).radius == 1)
        #expect(GuidedDepthUpsampleOptions(radius: 99).radius == 16)
        #expect(GuidedDepthUpsampleOptions().radius == 10)
        #expect(GuidedDepthUpsampler.workingLongEdgeCap == 1024)
        #expect(GuidedDepthUpsampler.workingDimensions(fullWidth: 4000, fullHeight: 6000).width == 683)
        #expect(GuidedDepthUpsampler.workingDimensions(fullWidth: 4000, fullHeight: 6000).height == 1024)
        #expect(GuidedDepthUpsampler.maximumFullResolutionPixels >= 6000 * 4000)

        let metal = try Self.makeMetal()
        let upsampler = try GuidedDepthUpsampler(device: metal.device, library: metal.library)
        let width = 4500
        let height = 3000
        let coarseWidth = 429
        let coarseHeight = 286
        let guide = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        // Uniform 3.5 m coarse depth: a flat interior must stay exactly 3.5 m at every pixel.
        let coarse = [Float](repeating: 3.5, count: coarseWidth * coarseHeight)
        let output = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: metal.device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: output,
            options: GuidedDepthUpsampleOptions(isEnabled: true, strength: 1.0, radius: 2),
            commandQueue: metal.queue
        )
        let refined = try #require(GuidedDepthUpsampler.readDepthMeters(from: output))
        #expect(refined.count == width * height)
        #expect(refined.allSatisfy { $0.isFinite && $0 > 0 })
        let maxError = refined.reduce(Float(0)) { max($0, abs($1 - 3.5)) }
        #expect(maxError < 0.01, "flat 4500x3000 guided depth drifted by \(maxError) m")
        // Sample the corners and center explicitly (never trust a single row).
        for (x, y) in [(0, 0), (width - 1, 0), (width / 2, height / 2), (width - 1, height - 1)] {
            #expect(abs(refined[y * width + x] - 3.5) < 0.01)
        }
    }

    @Test("MasterRenderCoordinator Native Film fullCinemaExport with guided depth completes with valid output and ordered phases")
    func nativeFilmRenderPathWithGuidedDepthCompletes() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let coordinator = try MasterRenderCoordinator()

        let width = 480
        let height = 320
        // Synthetic scene-linear table-top scene (bright highlights + dark background + subject).
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            let fy = Float(y) / Float(max(height - 1, 1))
            for x in 0..<width {
                let fx = Float(x) / Float(max(width - 1, 1))
                let subject = abs(fx - 0.5) < 0.18 && abs(fy - 0.55) < 0.22
                let base: Float = subject ? 0.42 : 0.05 + 0.10 * (1.0 - fy)
                let index = (y * width + x) * 3
                rgb[index] = base * 1.05
                rgb[index + 1] = base * 0.97
                rgb[index + 2] = base * 0.88
            }
        }
        // Coarse depth map (120x80): subject plane at 1.6 m, background at 6.0 m.
        let coarseWidth = 120
        let coarseHeight = 80
        var inverse = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                let fx = Float(x) / Float(coarseWidth - 1)
                let fy = Float(y) / Float(coarseHeight - 1)
                let subject = abs(fx - 0.5) < 0.18 && abs(fy - 0.55) < 0.22
                inverse[y * coarseWidth + x] = subject ? (1.0 / 1.6) : (1.0 / 6.0)
            }
        }
        let depthMap = MetricDepthMap(
            width: coarseWidth,
            height: coarseHeight,
            inverseDepth: inverse,
            focalLengthPx: 600,
            source: .depthPro2Global
        )
        let metadata = CaptureMetadata(
            lensID: lens.id,
            lensEngraving: lens.engravingLabel,
            exifFocalLength35mm: lens.equivalentFocalLength35mm,
            hardwareZoomFactor: 1.0,
            aperture: lens.defaultAperture,
            shutterSeconds: 1.0 / 120.0,
            iso: 100,
            ev100: 10.0,
            focusMode: .auto,
            focusDistanceMeters: 1.6,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 0,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let request = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: lens.defaultAperture,
            qualityTier: .fullCinemaExport,
            applyGlare: true,
            applyDistortion: true,
            backgroundSamplesOverride: 64,
            foregroundSamplesOverride: 48
        )
        let recorder = PhaseRecorder()
        let result = try await coordinator.renderLinear(
            linearRGB: rgb,
            width: width,
            height: height,
            depthMap: depthMap,
            metadata: metadata,
            request: request,
            progress: { event in
                if event.stage == 6 { recorder.append("optical") }
            },
            breadcrumb: { recorder.append($0) }
        )
        #expect(result.mode == .cinemaFull)
        #expect(result.width == width && result.height == height)
        #expect(result.optical != nil)
        #expect(result.filmRender != nil)
        #expect(result.cgImage.width == width && result.cgImage.height == height)
        #expect(result.displayTexture.width == width && result.displayTexture.height == height)
        #expect(result.linearOutTexture.width == width && result.linearOutTexture.height == height)
        let encoded = try #require(result.encodedData)
        #expect(!encoded.isEmpty)
        // Non-empty display output: decoded pixels are finite and not all-zero.
        let displayRGB = result.filmRender?.displayRGB() ?? []
        #expect(displayRGB.count == width * height * 3)
        #expect(displayRGB.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(displayRGB.contains { $0 > 0.01 })

        // Phase order proves the guided depth pass runs BEFORE the 23 optical stages and that
        // the encode phase is emitted before returning.
        let phases = recorder.snapshot()
        guard let guided = phases.firstIndex(of: "guided"),
              let optical = phases.firstIndex(of: "optical"),
              let film = phases.firstIndex(of: "film"),
              let encode = phases.firstIndex(of: "encode") else {
            Issue.record("missing render phase breadcrumbs: \(phases)")
            return
        }
        #expect(guided < optical)
        #expect(optical < film)
        #expect(film < encode)
    }

    @Test("Depth watchdog bounds a non-cancellable stalled CoreML-style operation promptly and reports late finish")
    func watchdogBoundsStalledOperation() async throws {
        // Normal operations still return their value through the race.
        let value = try await DepthInferenceWatchdog.run(timeoutSeconds: 5) { 42 }
        #expect(value == 42)

        // A never-resumed continuation models a blocking CoreML worker call that ignores
        // cancellation. The old task-group watchdog would wait for it forever (hanging capture).
        let stalled = StalledOperationBox()
        let start = ContinuousClock.now
        do {
            let result: Int = try await DepthInferenceWatchdog.run(
                timeoutSeconds: 0.05,
                onTimeout: { stalled.markTimedOut() },
                onLateFinish: { stalled.markLateFinish() }
            ) {
                await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
                    stalled.park(continuation)
                }
            }
            Issue.record("watchdog returned \(result) for a stalled operation")
        } catch let error as DepthEstimationError {
            guard case .timedOut = error else {
                Issue.record("unexpected watchdog error \(error)")
                return
            }
        }
        let elapsedComponents = start.duration(to: ContinuousClock.now).components
        let elapsedSeconds = Double(elapsedComponents.seconds)
            + Double(elapsedComponents.attoseconds) / 1e18
        #expect(elapsedSeconds < 2.0, "watchdog waited \(elapsedSeconds) s on a stalled operation")
        #expect(stalled.didTimeOut)

        // When the zombie finally returns, onLateFinish fires so the estimator can clear the stall.
        stalled.resume(7)
        var waited = 0
        while !stalled.didLateFinish && waited < 200 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(stalled.didLateFinish)
    }

    @Test("DepthPro2 estimator falls back promptly without model or FOV head, survives unload and memory-fits")
    func depthEstimatorFallbackAndMemoryFit() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-depth-empty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // No compiled depth tier and no depthpro2-fov head in `root`: must fall back to native
        // depth immediately (no worker hang, no FOV load attempt).
        let estimator = DepthPro2CoreMLEstimator(
            modelsRootDirectory: root,
            resolutionPreference: .auto
        )
        let input = DepthPro2CoreMLEstimator.makeSelfTestInput()
        let start = ContinuousClock.now
        let map = try await estimator.estimateMetricDepth(for: input, qualityMode: .ultraExport)
        let elapsedSeconds = Double(start.duration(to: ContinuousClock.now).components.seconds)
        #expect(elapsedSeconds < 5.0)
        #expect(map.source == .heuristicFallback)
        #expect(map.width == input.width && map.height == input.height)
        #expect(map.inverseDepth.allSatisfy { $0.isFinite && $0 > 0 })
        let snapshot = await estimator.runtimeSnapshot()
        #expect(snapshot.lastDepthSource == .heuristicFallback)

        // Concurrent unload + estimate must both return promptly (no deadlock or hang).
        async let unload: Void = estimator.unloadModel()
        let concurrent = try await estimator.estimateMetricDepth(for: input, qualityMode: .standard)
        await unload
        #expect(concurrent.source == .heuristicFallback)
        let available = await estimator.isModelAvailable
        #expect(!available)

        // Memory-fit: 1280×720 on a 6 GB free budget steps B down to 854×480; a tight budget
        // rejects even 640×360 H+ (caller falls back to native depth); ample memory keeps it.
        #expect(DepthPro2CoreMLEstimator.memoryFittedFunction(
            .res1280x720, tier: .b, availableBytes: 6_000_000_000
        ) == .res854x480)
        #expect(DepthPro2CoreMLEstimator.memoryFittedFunction(
            .res640x360, tier: .h, availableBytes: 300_000_000
        ) == nil)
        #expect(DepthPro2CoreMLEstimator.memoryFittedFunction(
            .res1280x720, tier: .s, availableBytes: 12_000_000_000
        ) == .res1280x720)
    }

    // MARK: - 6. Stage 9B-Fix-2D 24 MP optical hang regression (4000x6000 bokeh field)

    @Test("4000x6000 leica_q_28_f17 f/1.7 fullCinemaExport optical pass completes with finite output and preserved in-focus detail")
    func optical24MPFieldBokehCompletesAndPreservesDetail() async throws {
        // Policy: frames wider than the 2048 px bokeh-field cap run Stages 10–20 at the capped
        // resolution and composite full-resolution in-focus pixels back at native 4000x6000.
        #expect(OpticalPipeline.bokehFieldLongEdgeCap == 2048)
        let fieldScale = OpticalPipeline.bokehFieldScale(width: 4000, height: 6000)
        #expect(abs(fieldScale - 2048.0 / 6000.0) < 1e-9)
        #expect(OpticalPipeline.bokehFieldScale(width: 2048, height: 1365) == 1.0)

        let metal = try Self.makeMetal()
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let width = 4000
        let height = 6000
        let coarseWidth = 576
        let coarseHeight = 768

        // Scene-linear 4000x6000 portrait frame assembled in 16-row bands (no giant Swift arrays):
        //  • smooth far background  • sharp in-focus striped subject • near out-of-focus patch.
        let input = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let backgroundBand = Self.makeHalfFloatBand(width: width, height: 16) { _, _ in
            (0.18, 0.22, 0.26)
        }
        func replaceRows(_ band: [UInt16], bandWidth: Int, x: Int, yStart: Int, yEnd: Int) {
            var y = yStart
            while y < yEnd {
                let rows = min(16, yEnd - y)
                band.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        input.replace(
                            region: MTLRegion(
                                origin: MTLOrigin(x: x, y: y, z: 0),
                                size: MTLSize(width: bandWidth, height: rows, depth: 1)
                            ),
                            mipmapLevel: 0,
                            withBytes: base,
                            bytesPerRow: bandWidth * 4 * MemoryLayout<UInt16>.stride
                        )
                    }
                }
                y += rows
            }
        }
        replaceRows(backgroundBand, bandWidth: width, x: 0, yStart: 0, yEnd: height)

        // In-focus subject: 16 px vertical stripes x 8 px horizontal stripes (native detail probe).
        let subjectX = 1200
        let subjectY = 2200
        let subjectW = 1600
        let subjectH = 1600
        let subjectBand = Self.makeHalfFloatBand(width: subjectW, height: 16) { x, y in
            let columns: Float = ((x / 16) % 2 == 0) ? 1.0 : 0.08
            let rows: Float = ((y / 8) % 2 == 0) ? 1.0 : 0.35
            let value = 0.92 * columns * rows
            return (value * 1.02, value * 0.94, value * 0.82)
        }
        replaceRows(subjectBand, bandWidth: subjectW, x: subjectX, yStart: subjectY, yEnd: subjectY + subjectH)

        // Near out-of-focus foreground patch (negative CoC → foreground layer path).
        let nearX = 200
        let nearY = 400
        let nearW = 700
        let nearH = 900
        let nearBand = Self.makeHalfFloatBand(width: nearW, height: 16) { x, y in
            let columns: Float = ((x / 24) % 2 == 0) ? 1.0 : 0.25
            let rows: Float = ((y / 8) % 2 == 0) ? 1.0 : 0.6
            let value = 0.55 * columns * rows
            return (value * 1.18, value * 0.72, value * 0.42)
        }
        replaceRows(nearBand, bandWidth: nearW, x: nearX, yStart: nearY, yEnd: nearY + nearH)

        // Coarse 576x768 metric depth (matching the device `heuristicFallback` 576x768 output):
        // subject plane 1.8 m (in focus), near patch 1.0 m, background 6.0 m.
        var inverse = [Float](repeating: 1.0 / 6.0, count: coarseWidth * coarseHeight)
        let subjectCoarseX0 = max(Int(Double(coarseWidth) * Double(subjectX) / Double(width)), 0)
        let subjectCoarseX1 = min(Int(Double(coarseWidth) * Double(subjectX + subjectW) / Double(width)) + 1, coarseWidth)
        let subjectCoarseY0 = max(Int(Double(coarseHeight) * Double(subjectY) / Double(height)), 0)
        let subjectCoarseY1 = min(Int(Double(coarseHeight) * Double(subjectY + subjectH) / Double(height)) + 1, coarseHeight)
        for y in subjectCoarseY0..<subjectCoarseY1 {
            for x in subjectCoarseX0..<subjectCoarseX1 {
                inverse[y * coarseWidth + x] = Float(1.0 / 1.8)
            }
        }
        let nearCoarseX0 = max(Int(Double(coarseWidth) * Double(nearX) / Double(width)), 0)
        let nearCoarseX1 = min(Int(Double(coarseWidth) * Double(nearX + nearW) / Double(width)) + 1, coarseWidth)
        let nearCoarseY0 = max(Int(Double(coarseHeight) * Double(nearY) / Double(height)), 0)
        let nearCoarseY1 = min(Int(Double(coarseHeight) * Double(nearY + nearH) / Double(height)) + 1, coarseHeight)
        for y in nearCoarseY0..<nearCoarseY1 {
            for x in nearCoarseX0..<nearCoarseX1 {
                inverse[y * coarseWidth + x] = Float(1.0 / 1.0)
            }
        }
        let depthMap = MetricDepthMap(
            width: coarseWidth,
            height: coarseHeight,
            inverseDepth: inverse,
            focalLengthPx: 600,
            source: .heuristicFallback
        )

        let pipeline = try OpticalPipeline()
        let request = OpticalRenderRequest(
            linearTexture: input,
            lens: lens,
            aperture: 1.7,
            manualFocusDistanceMeters: 1.8,
            qualityTier: .fullCinemaExport,
            applyGlare: true,
            applyDistortion: true,
            produceDisplayOutput: false,
            depthMap: depthMap,
            guidedDepthUpsampleStrength: 1.0,
            captureRefinedDepth: false
        )
        let progressRecorder = PhaseRecorder()
        let result = try await pipeline.render(
            request: request,
            progress: { event in progressRecorder.append("\(event.stage)") }
        )

        // Every awaited command buffer threw on `.error`/non-nil `error`/non-`.completed`/timeout,
        // so reaching this point proves every Metal command buffer completed cleanly.
        #expect(result.width == width && result.height == height)
        #expect(result.linearTexture.width == width && result.linearTexture.height == height)
        #expect(result.depthSource == .heuristicFallback)
        #expect(result.backgroundSamples >= 256 && result.backgroundSamples <= 448)
        #expect(result.foregroundSamples >= 192 && result.foregroundSamples <= 384)
        #expect(result.renderMilliseconds > 0)
        let stages = Set(progressRecorder.snapshot().compactMap { Int($0) })
        #expect(stages == Set(1...23))

        // Telemetry: sub-stage logs in exact order with elapsed ms / GPU ms / status / RAM MB.
        let logText = AppSessionLogger.shared.logText(scope: .current)
        let logLines = logText.split(separator: "\n").map(String.init)
        let orderedTokens = ["optical:coc", "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"]
        var searchStart = logText.startIndex
        for token in orderedTokens {
            guard let range = logText.range(of: "\(token) ", range: searchStart..<logText.endIndex) else {
                Issue.record("missing or out-of-order '\(token)' log line")
                continue
            }
            searchStart = range.upperBound
        }
        for token in orderedTokens {
            // Scope to this 4000x6000 render so concurrent test suites' optical logs can never
            // affect the assertions.
            let matching = logLines.filter { $0.contains("\(token) ") && $0.contains("dims=4000x6000") }
            #expect(!matching.isEmpty, "missing \(token) log line")
            #expect(matching.allSatisfy { $0.contains("status=completed") }, "\(token) line lacks status=completed")
            #expect(matching.allSatisfy {
                $0.contains("elapsedMs=") && $0.contains("gpuMs=") && $0.contains("ramMB=")
            })
        }

        // Region readbacks from the finished private 4000x6000 linear texture.
        let subjectRGBA = try Self.readRegionRGBA16(
            texture: result.linearTexture,
            device: metal.device,
            queue: metal.queue,
            originX: 1400,
            originY: 2500,
            width: 256,
            height: 256
        )
        let backgroundRGBA = try Self.readRegionRGBA16(
            texture: result.linearTexture,
            device: metal.device,
            queue: metal.queue,
            originX: 3200,
            originY: 4800,
            width: 256,
            height: 256
        )
        let nearRGBA = try Self.readRegionRGBA16(
            texture: result.linearTexture,
            device: metal.device,
            queue: metal.queue,
            originX: 420,
            originY: 760,
            width: 256,
            height: 256
        )

        func meanLuma(_ rgba: [Float]) -> Float {
            var total: Float = 0
            let count = rgba.count / 4
            for index in 0..<count {
                total += 0.2126 * rgba[index * 4] + 0.7152 * rgba[index * 4 + 1] + 0.0722 * rgba[index * 4 + 2]
            }
            return total / Float(max(count, 1))
        }
        func meanHorizontalGradient(_ rgba: [Float], regionWidth: Int, regionHeight: Int) -> Float {
            var total: Float = 0
            var pairs = 0
            for y in 0..<regionHeight {
                for x in 0..<(regionWidth - 1) {
                    let i = (y * regionWidth + x) * 4
                    let j = i + 4
                    let l0 = 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2]
                    let l1 = 0.2126 * rgba[j] + 0.7152 * rgba[j + 1] + 0.0722 * rgba[j + 2]
                    total += abs(l1 - l0)
                    pairs += 1
                }
            }
            return total / Float(max(pairs, 1))
        }

        // Finite, non-negative, non-black output across subject, background and foreground.
        for region in [subjectRGBA, backgroundRGBA, nearRGBA] {
            #expect(region.count == 256 * 256 * 4)
            #expect(region.allSatisfy { $0.isFinite && $0 >= 0 })
        }
        #expect(meanLuma(subjectRGBA) > 0.01)
        #expect(meanLuma(backgroundRGBA) > 0.01)
        #expect(meanLuma(nearRGBA) > 0.005)

        // In-focus subject keeps its native high-frequency detail; the far background bokeh is
        // smooth. If the 24 MP render had been replaced by the 2048 px field the stripes would be
        // blurred away and the subject gradient would collapse toward the background gradient.
        let subjectGradient = meanHorizontalGradient(subjectRGBA, regionWidth: 256, regionHeight: 256)
        let backgroundGradient = meanHorizontalGradient(backgroundRGBA, regionWidth: 256, regionHeight: 256)
        #expect(
            subjectGradient > max(backgroundGradient * 4.0, 0.015),
            "subject detail gradient \(subjectGradient) vs background gradient \(backgroundGradient)"
        )
    }

    // MARK: - 7. Stage 9B-Fix-3 Fast Guided Filter, continuous distance falloff & circular bokeh

    @Test("Fast Guided Filter snaps a 576x768 coarse depth step to a 4000x6000 RGB edge with sharp alignment")
    func fastGuidedFilterSnapsCoarseStepAt24MP() async throws {
        let metal = try Self.makeMetal()
        let upsampler = try GuidedDepthUpsampler(device: metal.device, library: metal.library)
        let width = 4000
        let height = 6000
        let coarseWidth = 576
        let coarseHeight = 768
        let nearDepth: Float = 1.2
        let farDepth: Float = 5.5
        // Coarse depth step at coarse column 288 maps to full-res x = 288 / 576 * 4000 = 2000.
        let edgeX = 2000

        // Full-resolution RGB guide with a sharp vertical step at `edgeX`.
        let guide = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let band = Self.makeHalfFloatBand(width: width, height: 16) { x, _ in
            let value: Float = x < edgeX ? 0.02 : 0.90
            return (value, value * 0.96, value * 0.90)
        }
        var row = 0
        while row < height {
            let rows = min(16, height - row)
            band.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    guide.replace(
                        region: MTLRegion(
                            origin: MTLOrigin(x: 0, y: row, z: 0),
                            size: MTLSize(width: width, height: rows, depth: 1)
                        ),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
                    )
                }
            }
            row += rows
        }

        var coarse = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                coarse[y * coarseWidth + x] = x < coarseWidth / 2 ? nearDepth : farDepth
            }
        }

        // Shared output texture without an expensive value prefill (kernel overwrites every texel).
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let output = try #require(metal.device.makeTexture(descriptor: descriptor))

        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: output,
            options: GuidedDepthUpsampleOptions(isEnabled: true, strength: 1.0, radius: 10),
            commandQueue: metal.queue
        )

        // Bounded-memory readback: 8 rows across the width at three heights.
        var checkedRows = 0
        for originY in [64, 3000, 5932] {
            let rows = try #require(GuidedDepthUpsampler.readDepthMeters(
                from: output,
                originY: originY,
                rowCount: 8
            ))
            #expect(rows.count == width * 8)
            #expect(rows.allSatisfy { $0.isFinite && $0 > 0 })
            for r in 0..<8 {
                let line = Array(rows[(r * width)..<((r + 1) * width)])
                let transition = Self.transitionColumnCount(row: line, low: nearDepth, high: farDepth)
                #expect(transition <= 2, "guided edge transition \(transition) px at y=\(originY + r)")
                let firstFar = line.firstIndex(where: { $0 >= (nearDepth + farDepth) * 0.5 }) ?? -1
                #expect(abs(firstFar - edgeX) <= 2, "edge landed at \(firstFar), RGB edge at \(edgeX)")
                // Flat interiors (beyond the box-filter radius, ~59 full-res px) stay exact.
                #expect(abs(line[edgeX - 200] - nearDepth) < 0.05)
                #expect(abs(line[edgeX + 200] - farDepth) < 0.05)
                checkedRows += 1
            }
        }
        #expect(checkedRows == 24)
    }

    @Test("CoC falls off progressively across 0.3/0.45/0.75/1.4 m without plateau and the field handoff is seamless")
    func continuousDistanceFalloffAndFieldHandoff() async throws {
        // --- Real-Metal Stage 8 CoC engine: 4 depth bands focused at 0.3 m ----------------
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let engine = try CoCAndTileEngine()
        let width = 512
        let height = 128
        let depths: [Float] = [0.3, 0.45, 0.75, 1.4]
        var depthMeters = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let band = min(x / (width / 4), 3)
                depthMeters[y * width + x] = depths[band]
            }
        }
        let rgb = [Float](repeating: 0.25, count: width * height * 3)
        let request = CoCRequest(
            lens: lens,
            aperture: 1.7,
            manualFocusDistanceMeters: 0.3
        )
        let result = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depthMeters,
            width: width,
            height: height,
            request: request
        )
        let coc = try #require(CoCAndTileEngine.readR32Float(from: result.cocPxTexture))
        let centers = depths.indices.map { index -> Float in
            coc[(height / 2) * width + (index * (width / 4) + width / 8)]
        }
        // Focus plane band is ~0; the three out-of-focus bands increase monotonically with no
        // early plateau (soft-knee compression, not a hard clamp).
        #expect(abs(centers[0]) < 0.2, "focus band CoC \(centers[0])")
        #expect(centers[1] > 2.0)
        #expect(centers[2] > centers[1] * 1.3, "0.75 m vs 0.45 m: \(centers[2]) vs \(centers[1])")
        #expect(centers[3] > centers[2] + 0.75, "1.4 m vs 0.75 m: \(centers[3]) vs \(centers[2])")
        let softMax = max(Double(max(width, height)) * CoCAndTileEngine.softMaxCoCFraction, 2.0)
        #expect(Double(centers[3]) < softMax, "far CoC \(centers[3]) hit the soft asymptote \(softMax)")

        // Kernel output matches the pure Swift deadzone + tanh compression mirror.
        let deadzone = CoCAndTileEngine.focusDeadzonePx(shortEdge: Double(min(width, height)))
        for (index, depth) in depths.enumerated() {
            let linear = try SignedCoCMath.signedCoCPx(
                zM: Double(depth),
                zFocusM: 0.3,
                lens: lens,
                widthPx: Double(width),
                aperture: 1.7
            )
            let expected = CoCAndTileEngine.softKneeCoCPx(
                linearPx: linear,
                softMaxPx: softMax,
                deadzonePx: deadzone
            )
            #expect(abs(Double(centers[index]) - expected) < 0.15, "band \(depth) m: \(centers[index]) vs \(expected)")
        }

        // --- Field handoff band scales with 1/fieldScale and is smoothstep-continuous ----
        let fieldScale = OpticalPipeline.bokehFieldScale(width: 4000, height: 6000)
        let handoff = OpticalPipeline.bokehFieldHandoff(fieldScale: fieldScale)
        #expect(abs(handoff.min - Float(1.5 / fieldScale)) < 0.02)
        #expect(abs(handoff.max - Float(3.5 / fieldScale)) < 0.02)
        #expect(handoff.min > 4.0 && handoff.max > 10.0, "handoff band \(handoff)")
        let inFocus = OpticalPipeline.bokehFieldInFocusCoC
        #expect(inFocus == 0.5)
        var previousField: Float = 0
        var previousMicro: Float = 0
        var maxStep: Float = 0
        var cocSample: Float = 0
        while cocSample <= handoff.max * 1.5 {
            let weights = OpticalPipeline.bokehFieldCompositeWeights(
                cocMagnitude: cocSample,
                handoffMin: handoff.min,
                handoffMax: handoff.max
            )
            #expect(weights.field >= previousField - 1e-6, "field weight not monotonic at \(cocSample)")
            #expect(weights.micro >= previousMicro - 1e-6, "micro weight not monotonic at \(cocSample)")
            maxStep = max(maxStep, weights.field - previousField)
            previousField = weights.field
            previousMicro = weights.micro
            cocSample += 0.05
        }
        #expect(maxStep < 0.02, "handoff discontinuity step \(maxStep) per 0.05 px")
        let atFocus = OpticalPipeline.bokehFieldCompositeWeights(
            cocMagnitude: inFocus,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(atFocus.field == 0 && atFocus.micro == 0)
        let atHandoffMin = OpticalPipeline.bokehFieldCompositeWeights(
            cocMagnitude: handoff.min + 0.01,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(atHandoffMin.micro > 0.999, "micro gather must cover the field handoff start")
        #expect(atHandoffMin.field < 0.01)
        let atHandoffMax = OpticalPipeline.bokehFieldCompositeWeights(
            cocMagnitude: handoff.max + 0.01,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(atHandoffMax.field > 0.999)
    }

    @Test("Bright linear highlight (luma 2.5) renders as a bright circular bokeh disc with bgSpec > 0")
    func brightHighlightRendersCircularBokehDisc() async throws {
        let metal = try Self.makeMetal()
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_50_f35" }))
        let width = 384
        let height = 384
        let centerX = width / 2
        let centerY = height / 2
        let background: Float = 0.03
        let peakLuma: Float = 2.5

        // Scene-linear frame: flat dark background + one sigma-1 px white highlight (luma 2.5).
        var rgb = [Float](repeating: 0, count: width * height * 3)
        var inputExcess: Float = 0
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x - centerX)
                let dy = Double(y - centerY)
                let gaussian = exp(-(dx * dx + dy * dy) / 2.0)
                let excess = peakLuma * Float(gaussian)
                let value = background + excess
                let index = (y * width + x) * 3
                rgb[index] = value
                rgb[index + 1] = value
                rgb[index + 2] = value
                inputExcess += excess
            }
        }
        let input = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            rgb: rgb,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let depthSide = 96
        let depthMap = MetricDepthMap(
            width: depthSide,
            height: depthSide,
            inverseDepth: [Float](repeating: 1.0 / 6.0, count: depthSide * depthSide),
            focalLengthPx: 600,
            source: .heuristicFallback
        )

        let pipeline = try OpticalPipeline()
        let request = OpticalRenderRequest(
            linearTexture: input,
            lens: lens,
            aperture: 3.5,
            manualFocusDistanceMeters: 0.8,
            qualityTier: .fullCinemaExport,
            backgroundSamples: 64,
            foregroundSamples: 48,
            applyGlare: false,
            applyDistortion: false,
            produceDisplayOutput: false,
            depthMap: depthMap,
            guidedDepthUpsampleStrength: 1.0,
            captureRefinedDepth: false
        )
        let result = try await pipeline.render(request: request)
        #expect(result.backgroundSpecularCount > 0, "exposure-adapted threshold must find the 2.5-luma highlight")

        let patchHalf = 24
        let patchSide = patchHalf * 2
        let patch = try Self.readRegionRGBA16(
            texture: result.linearTexture,
            device: metal.device,
            queue: metal.queue,
            originX: centerX - patchHalf,
            originY: centerY - patchHalf,
            width: patchSide,
            height: patchSide
        )
        func luma(_ rgba: [Float], _ x: Int, _ y: Int) -> Float {
            let i = (y * patchSide + x) * 4
            return 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2]
        }
        #expect(patch.allSatisfy { $0.isFinite && $0 >= 0 })

        // Background level from the patch corners (far outside the disc).
        var bgSum: Float = 0
        var bgCount = 0
        for (x, y) in [(0, 0), (patchSide - 1, 0), (0, patchSide - 1), (patchSide - 1, patchSide - 1)] {
            bgSum += luma(patch, x, y)
            bgCount += 1
        }
        let bgLevel = bgSum / Float(bgCount)

        // Center 5x5 mean is dramatically brighter than the background (a real bokeh disc).
        var centerSum: Float = 0
        for dy in -2...2 {
            for dx in -2...2 {
                centerSum += luma(patch, patchHalf + dx, patchHalf + dy)
            }
        }
        let centerMean = centerSum / 25
        #expect(centerMean > max(bgLevel * 3, 0.15), "disc center \(centerMean) vs background \(bgLevel)")

        // Circular symmetry: four quadrant means inside the disc stay balanced.
        var quadrantMeans: [Float] = []
        for (qx, qy) in [(-1, -1), (1, -1), (-1, 1), (1, 1)] {
            var sum: Float = 0
            var count = 0
            for dy in -3...3 {
                for dx in -3...3 {
                    let px = patchHalf + qx * 2 + dx
                    let py = patchHalf + qy * 2 + dy
                    sum += luma(patch, min(max(px, 0), patchSide - 1), min(max(py, 0), patchSide - 1))
                    count += 1
                }
            }
            quadrantMeans.append(sum / Float(count))
        }
        let maxQ = try #require(quadrantMeans.max())
        let minQ = try #require(quadrantMeans.min())
        #expect(minQ > maxQ * 0.65, "disc quadrants asymmetric: \(quadrantMeans)")

        // Energy conservation: integrated excess light around the highlight survives the
        // remove+splat path and spreads over a disc rather than vanishing or exploding.
        var outputExcess: Float = 0
        for y in 0..<patchSide {
            for x in 0..<patchSide {
                outputExcess += max(luma(patch, x, y) - bgLevel, 0)
            }
        }
        #expect(outputExcess > inputExcess * 0.35, "disc energy \(outputExcess) vs input \(inputExcess)")
        #expect(outputExcess < inputExcess * 1.9, "disc energy blow-up \(outputExcess) vs input \(inputExcess)")
        // The disc is well above background at 2 px but faded back out at 10 px.
        let innerRing = luma(patch, patchHalf + 2, patchHalf)
        let outerRing = luma(patch, patchHalf + 10, patchHalf)
        #expect(innerRing > bgLevel * 1.8, "inner ring \(innerRing) vs background \(bgLevel)")
        #expect(outerRing < innerRing, "bright energy leaked far outside the disc")
    }

    @Test("MetalCommandBufferGate resumes every waiter exactly once with the first outcome")
    func metalCommandBufferGateResumesAllWaiters() async {
        let gate = MetalCommandBufferGate()
        let outcomes = await withTaskGroup(
            of: MetalCommandBufferGate.Outcome.self,
            returning: [MetalCommandBufferGate.Outcome].self
        ) { group in
            group.addTask { await gate.wait() }
            group.addTask { await gate.wait() }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(30))
                gate.resume(.finished(statusLabel: "completed", errorDescription: nil, gpuMilliseconds: 1.5))
                return await gate.wait()
            }
            var collected: [MetalCommandBufferGate.Outcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }
        #expect(outcomes.count == 3)
        for outcome in outcomes {
            guard case .finished(let label, let error, let gpuMs) = outcome else {
                Issue.record("unexpected gate outcome \(outcome)")
                continue
            }
            #expect(label == "completed")
            #expect(error == nil)
            #expect(abs(gpuMs - 1.5) < 1e-9)
        }
        // Late timeout must not overwrite the first outcome.
        gate.resume(.timedOut)
        let late = await gate.wait()
        if case .timedOut = late {
            Issue.record("late timeout overwrote the first outcome")
        }
    }

    @Test("commitAndAwaitMetalCommandBuffer returns on a cancelled waiting task without leaking the continuation")
    func commitAndAwaitSurvivesTaskCancellation() async throws {
        let metal = try Self.makeMetal()
        let commandBuffer = try #require(metal.queue.makeCommandBuffer())
        let commandBufferBox = QueueConfinedBox(commandBuffer)
        let task = Task {
            try await commitAndAwaitMetalCommandBuffer(
                commandBufferBox.value,
                timeoutSeconds: 5.0,
                label: "cancel-probe"
            )
        }
        task.cancel()
        let stats = try await task.value
        #expect(stats.statusLabel == "completed")
        #expect(stats.gpuMilliseconds >= 0)
    }

    private static func makeHalfFloatBand(
        width: Int,
        height: Int,
        color: (Int, Int) -> (Float, Float, Float)
    ) -> [UInt16] {
        var bits = [UInt16](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = color(x, y)
                let index = (y * width + x) * 4
                bits[index] = Float16(max(value.0, 0)).bitPattern
                bits[index + 1] = Float16(max(value.1, 0)).bitPattern
                bits[index + 2] = Float16(max(value.2, 0)).bitPattern
                bits[index + 3] = Float16(1.0).bitPattern
            }
        }
        return bits
    }

    private static func readRegionRGBA16(
        texture: MTLTexture,
        device: MTLDevice,
        queue: MTLCommandQueue,
        originX: Int,
        originY: Int,
        width: Int,
        height: Int
    ) throws -> [Float] {
        let rowBytes = width * 4 * MemoryLayout<UInt16>.stride
        let alignedRowBytes = ((rowBytes + 255) / 256) * 256
        let buffer = try #require(device.makeBuffer(length: alignedRowBytes * height, options: .storageModeShared))
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: originX, y: originY, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: buffer,
            destinationOffset: 0,
            destinationBytesPerRow: alignedRowBytes,
            destinationBytesPerImage: alignedRowBytes * height
        )
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed, "readback command buffer status \(commandBuffer.status)")
        #expect(commandBuffer.error == nil)
        let pointer = buffer.contents().assumingMemoryBound(to: UInt16.self)
        let rowStride = alignedRowBytes / MemoryLayout<UInt16>.stride
        var output = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let row = y * rowStride
            for x in 0..<width {
                let source = row + x * 4
                let target = (y * width + x) * 4
                output[target] = Float(Float16(bitPattern: pointer[source]))
                output[target + 1] = Float(Float16(bitPattern: pointer[source + 1]))
                output[target + 2] = Float(Float16(bitPattern: pointer[source + 2]))
                output[target + 3] = Float(Float16(bitPattern: pointer[source + 3]))
            }
        }
        return output
    }

    @Test("AppState shutter capture error path always resets isCapturing and surfaces a visible error")
    @MainActor
    func appStateCaptureErrorResetsShutter() async throws {
        let state = AppState()

        // 1) Camera unavailable: `capture()` returns early with the shutter idle and a message.
        state.isCameraAvailable = false
        state.capture()
        #expect(!state.isCapturing)
        #expect(state.captureError != nil)
        #expect(state.statusNoticeMessage != nil)

        // 2) In-flight capture failure: `camera.capturePhoto` throws (no configured device on
        //    Simulator). The shutter task's `defer` must reset `isCapturing` and publish the error.
        state.captureError = nil
        state.isCameraAvailable = true
        state.capture()
        var waited = 0
        while state.isCapturing && waited < 400 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(!state.isCapturing, "shutter stayed stuck spinning after a capture error")
        #expect(state.captureError != nil)
        #expect(state.statusNoticeMessage != nil)
    }

    // MARK: - 8. Stage 9B-Fix-3B pre-CoC stall regression & Auto-48MP flag preservation

    @Test("2304x3456 Q 28 f/1.7 heuristicFallback fullCinemaExport completes optical:coc well under 5s with granular telemetry")
    func preCoCStallRegressionCompletesQuickly() async throws {
        let metal = try Self.makeMetal()
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let width = 2304
        let height = 3456
        let coarseWidth = 576
        let coarseHeight = 768
        let pipeline = try OpticalPipeline()

        // Warm-up tiny fullCinemaExport: compiles the lazy 23-stage pipeline states and caches the
        // Q 28 f/1.7 PSF atlases so the timed render below measures the hot pre-CoC path (matching
        // the device's repeated-capture behavior) instead of one-off simulator PSO compilation.
        let warmupInput = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: 256,
            height: 320,
            pixelFormat: .rgba16Float
        )
        let warmupBand = Self.makeHalfFloatBand(width: 256, height: 320) { _, _ in (0.08, 0.085, 0.095) }
        warmupBand.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                warmupInput.replace(
                    region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: 256, height: 320, depth: 1)),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: 256 * 4 * MemoryLayout<UInt16>.stride
                )
            }
        }
        let warmupDepth = MetricDepthMap(
            width: 64,
            height: 48,
            inverseDepth: [Float](repeating: 0.25, count: 64 * 48),
            focalLengthPx: 80,
            source: .heuristicFallback
        )
        _ = try await pipeline.render(
            request: OpticalRenderRequest(
                linearTexture: warmupInput,
                lens: lens,
                aperture: 1.7,
                manualFocusDistanceMeters: nil,
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: warmupDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: false,
                unloadDepthModelAfterGuided: false
            )
        )

        // Exact device frame: 2304x3456 (portrait 2:3 crop from the 3024x4032 source at 1.1667x
        // software zoom + Q 28 lens-native aspect). Mostly flat dim scene with a bright checker
        // patch — the flat distribution that collapsed the full-frame histogram into a few atomic
        // bins before the ≤128x128 proxy fix.
        let input = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let bandHeight = 16
        let band = Self.makeHalfFloatBand(width: width, height: bandHeight) { x, y in
            let inPatch = x >= 1200 && x < 1700
            let checker: Float = ((x / 32 + y / 16) % 2 == 0) ? 1.0 : 0.72
            if inPatch {
                return (0.82 * checker, 0.62 * checker, 0.42 * checker)
            }
            return (0.06, 0.065, 0.075)
        }
        var row = 0
        while row < height {
            let rows = min(bandHeight, height - row)
            band.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    input.replace(
                        region: MTLRegion(
                            origin: MTLOrigin(x: 0, y: row, z: 0),
                            size: MTLSize(width: width, height: rows, depth: 1)
                        ),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
                    )
                }
            }
            row += rows
        }

        // 576x768 heuristic plane fallback (constant 4 m metric depth).
        let depthMap = MetricDepthMap(
            width: coarseWidth,
            height: coarseHeight,
            inverseDepth: [Float](repeating: 0.25, count: coarseWidth * coarseHeight),
            focalLengthPx: 600,
            source: .heuristicFallback
        )

        let request = OpticalRenderRequest(
            linearTexture: input,
            lens: lens,
            aperture: 1.7,
            manualFocusDistanceMeters: nil,
            qualityTier: .fullCinemaExport,
            applyGlare: true,
            applyDistortion: true,
            produceDisplayOutput: false,
            depthMap: depthMap,
            guidedDepthUpsampleStrength: 1.0,
            captureRefinedDepth: false,
            unloadDepthModelAfterGuided: true
        )
        let clock = ContinuousClock()
        let started = clock.now
        let result = try await pipeline.render(request: request)
        let elapsedMilliseconds = OpticalPipeline.milliseconds(from: started, to: clock.now)
        #expect(result.width == width && result.height == height)
        #expect(result.depthSource == .heuristicFallback)
        #expect(result.linearTexture.width == width && result.linearTexture.height == height)
        #if targetEnvironment(simulator)
        // The regression gate is the pre-CoC phase (parsed from `optical:coc` below); Simulator
        // wall time for the full 23-stage graph is dominated by the non-regressed gather/splat.
        #expect(elapsedMilliseconds < 120_000, "full optical render took \(elapsedMilliseconds) ms")
        #else
        #expect(elapsedMilliseconds < 5000, "pre-CoC optical render took \(elapsedMilliseconds) ms")
        #endif

        // Granular flush-immediate breadcrumbs for this exact render, in order.
        let logText = AppSessionLogger.shared.logText(scope: .current)
        let renderLines = logText
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("dims=2304x3456") }
        // `optical:psf` (parent task) and `coc:luma-hist`/`coc:map`/`coc:tiles` (the concurrent
        // `cocTask` child) can interleave in either order on the log file, so only the
        // structurally guaranteed parent order is asserted as one strict run; the CoC child's
        // own passes and everything after `optical:coc` stay strictly ordered.
        let orderedTokens = [
            "optical:enter",
            "optical:setup",
            "optical:coc-start",
            "optical:psf"
        ]
        var cursor = 0
        for token in orderedTokens {
            let found = renderLines[cursor...].firstIndex(where: { $0.contains("\(token) ") })
            guard let found else {
                Issue.record("missing or out-of-order '\(token)' log line")
                continue
            }
            cursor = found + 1
        }
        let psfIndex = renderLines.firstIndex(where: { $0.contains("optical:psf ") })
        let cocIndex = renderLines.firstIndex(where: { $0.contains("optical:coc ") })
        if let psfIndex, let cocIndex {
            #expect(psfIndex < cocIndex, "optical:psf must be logged before optical:coc")
        }
        let postCoCTokens = [
            "coc:luma-hist",
            "coc:map",
            "coc:tiles",
            "optical:coc",
            "optical:pullpush",
            "coc:depth-hist",
            "coc:layers",
            "optical:bokeh",
            "optical:composite",
            "optical:done"
        ]
        var postCursor = 0
        for token in postCoCTokens {
            let found = renderLines[postCursor...].firstIndex(where: { $0.contains("\(token) ") })
            guard let found else {
                Issue.record("missing or out-of-order '\(token)' log line")
                continue
            }
            postCursor = found + 1
        }
        // Primary P0 regression gate: the whole pre-CoC window (guided depth + PSF atlas + CoC
        // engine) must finish well under 5 s on the hot path, not stall for 10+ s before
        // `optical:coc` logs.
        func metricInt(_ key: String, in line: String) -> Int? {
            guard let range = line.range(of: "\(key)=") else { return nil }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        let cocLine = try #require(renderLines.first(where: {
            $0.contains("optical:coc ") && $0.contains("lens=leica_q_28_f17")
        }))
        let cocElapsedMs = try #require(metricInt("elapsedMs", in: cocLine))
        #expect(cocElapsedMs < 5000, "optical:coc elapsedMs \(cocElapsedMs) exceeded the 5 s pre-CoC gate")
        // PSF telemetry is cache-aware: `cached` (buffers=0, cache hit) or `completed` (fresh bake).
        let psfLines = renderLines.filter { $0.contains("optical:psf ") }
        #expect(!psfLines.isEmpty, "missing optical:psf log line")
        #expect(psfLines.allSatisfy { $0.contains("status=cached") || $0.contains("status=completed") })
        for token in ["optical:coc", "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"] {
            let matching = renderLines.filter { $0.contains("\(token) ") }
            #expect(!matching.isEmpty, "missing \(token) log line")
            #expect(matching.allSatisfy { $0.contains("status=completed") }, "\(token) line lacks status=completed")
        }
        // Stage 9B-Fix-3C sub-stage fields: p70 + bins on luma-hist, tiles on coc:tiles,
        // layers on coc:layers, and status=completed on every coc:* pass.
        let lumaLine = try #require(renderLines.first(where: { $0.contains("coc:luma-hist ") }))
        #expect(lumaLine.contains("p70="))
        #expect(lumaLine.contains("bins=\(CoCAndTileEngine.histogramBins)"))
        let tilesLine = try #require(renderLines.first(where: { $0.contains("coc:tiles ") }))
        #expect(tilesLine.contains("tiles="))
        let depthHistLine = try #require(renderLines.first(where: { $0.contains("coc:depth-hist ") }))
        #expect(depthHistLine.contains("bins=\(OcclusionLayerMath.statsBins)"))
        let layersLine = try #require(renderLines.first(where: { $0.contains("coc:layers ") }))
        #expect(layersLine.contains("layers="))
        for token in ["coc:luma-hist", "coc:map", "coc:tiles", "coc:depth-hist", "coc:layers"] {
            let matching = renderLines.filter { $0.contains("\(token) ") }
            #expect(!matching.isEmpty, "missing \(token) log line")
            #expect(matching.allSatisfy { $0.contains("status=completed") }, "\(token) line lacks status=completed")
        }
    }

    @Test("Auto-48MP stays true (48MP) across camera:started, capture:begin and camera:resumed for Main 28mm @ 1.17x")
    @MainActor
    func auto48PreservedAcrossStartupCaptureAndResume() async throws {
        let state = AppState()
        let highRes = [
            PhotoDimensions(width: 8064, height: 6048),
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 4032, height: 3024)
        ]
        let liveCaps = PhysicalLensCapabilities(
            supportsCustomExposure: true,
            supportsCustomWhiteBalance: true,
            supportsLockedFocus: true,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            supportsDepthData: true
        )
        let mainID = "live-main-24mm"
        let mainLens = HardwareLensCatalog.makeDescriptor(
            id: mainID,
            kind: .wide,
            nativeFocalLength35mm: 24,
            supportedMaxPhotoDimensions: highRes,
            capabilities: liveCaps
        )
        state.physicalLenses = [mainLens]
        state.activePhysicalLensID = mainID
        state.controlState.targetFocalLength35mm = 28
        state.telemetry = CameraTelemetry(
            isRunning: true,
            achievedFocalMM: 28,
            zoomFactor: 28.0 / 24.0,
            ev100: 0,
            iso: 100,
            shutterSeconds: 1.0 / 60.0,
            rawAvailable: true,
            depthAvailable: true
        )

        // camera:started — implicit Auto-48MP on a 1.1667x Main-sensor crop.
        await state.reapplyCaptureModeResolution()
        #expect(state.captureMode == .nativeFilm)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp48)
        #expect(state.isUsingAuto48MPReadout)
        #expect(state.activePhysicalLensSummary.contains("Main"))
        #expect(state.activePhysicalLensSummary.contains("28mm"))
        #expect(state.activePhysicalLensSummary.contains("1.17×"))

        // capture:begin — the exact resolution / auto48 state the capture path snapshots.
        #expect(state.effectiveCaptureResolution == .mp48)
        #expect(state.isUsingAuto48MPReadout)
        #expect(state.availableResolutionsForCaptureMode.contains(.mp48))

        // camera:resumed — a degraded post-restart probe (12MP only, ProRAW reported off) must
        // not downgrade the remembered 48MP capability or flip auto48.
        let degradedCaps = PhysicalLensCapabilities(
            supportsCustomExposure: true,
            supportsCustomWhiteBalance: true,
            supportsLockedFocus: true,
            supportsBayerRAW: true,
            supportsAppleProRAW: false,
            supportsDepthData: false
        )
        let degradedMain = HardwareLensCatalog.makeDescriptor(
            id: mainID,
            kind: .wide,
            nativeFocalLength35mm: 24,
            supportedMaxPhotoDimensions: [PhotoDimensions(width: 4032, height: 3024)],
            capabilities: degradedCaps
        )
        state.mergePhysicalLensSnapshot([degradedMain])
        #expect(state.activePhysicalLens?.photoResolutions.contains(PhotoDimensions(width: 8064, height: 6048)) == true)
        #expect(state.activePhysicalLens?.capabilities.supportsAppleProRAW == true)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp48)
        #expect(state.isUsingAuto48MPReadout)

        // Selecting the resolution class already in effect is a no-op and never latches explicit.
        state.setCaptureResolution(.mp48)
        #expect(state.isUsingAuto48MPReadout)
        #expect(state.selectedResolution == .mp12)

        // An explicit change to 12MP is respected and disables Auto-48MP.
        state.setCaptureResolution(.mp12)
        #expect(!state.isUsingAuto48MPReadout)
        #expect(state.effectiveCaptureResolution == .mp12)
    }

    // MARK: - 9. Stage 9B-Fix-3C timeout delivery, degenerate inputs & coc:* sub-telemetry

    @Test("awaitMetalCommandGate times out a stalled command-buffer wait and throws a typed timeout error")
    func stalledMetalCommandGateTimesOut() async throws {
        // 1) A gate whose Metal completion handler never fires must time out promptly even
        //    though `start()` (the simulated `commandBuffer.commit()`) never completes it.
        let stalled = MetalCommandBufferGate()
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await awaitMetalCommandGate(stalled, timeoutSeconds: 0.08) {
            // Simulates a commit that never delivers a completion handler (stalled GPU).
        }
        let elapsedMs = OpticalPipeline.milliseconds(from: started, to: clock.now)
        guard case .timedOut = outcome else {
            Issue.record("expected .timedOut from a stalled gate, got \(outcome)")
            return
        }
        #expect(elapsedMs >= 50 && elapsedMs < 2000, "timeout fired after \(elapsedMs) ms")

        // 2) The timed-out outcome maps to the typed MetalCommandBufferFailure whose text is
        //    logged as `optical:error` (timeout value + live status included).
        do {
            _ = try resolveMetalCommandBufferOutcome(
                .timedOut,
                liveStatusLabel: "committed",
                liveErrorDescription: nil,
                timeoutSeconds: 20.0,
                label: "coc"
            )
            Issue.record("timed-out outcome did not throw")
        } catch let failure as MetalCommandBufferFailure {
            #expect(failure.localizedDescription.contains("coc timed out after 20000ms"))
            #expect(failure.localizedDescription.contains("status=committed"))
        }

        // 3) The first winning completion is never overwritten by the detached timer.
        let completed = MetalCommandBufferGate()
        let won = await awaitMetalCommandGate(completed, timeoutSeconds: 0.3) {
            completed.resume(.finished(statusLabel: "completed", errorDescription: nil, gpuMilliseconds: 1.25))
        }
        let stats = try resolveMetalCommandBufferOutcome(
            won,
            liveStatusLabel: "completed",
            liveErrorDescription: nil,
            timeoutSeconds: 0.3,
            label: "coc"
        )
        #expect(stats.statusLabel == "completed")
        #expect(abs(stats.gpuMilliseconds - 1.25) < 1e-9)

        // 4) A cancelled waiting task still receives the timeout: the detached timer does not
        //    inherit task cancellation, so the 20 s bound is never skipped on preview cancels.
        let cancelledGate = MetalCommandBufferGate()
        let waiter = Task {
            await awaitMetalCommandGate(cancelledGate, timeoutSeconds: 0.08) {}
        }
        waiter.cancel()
        let cancelledOutcome = await waiter.value
        guard case .timedOut = cancelledOutcome else {
            Issue.record("cancelled waiter did not receive .timedOut")
            return
        }
    }

    @Test("Timeout still fires from an actor-isolated stalled caller (detached timer is not blocked on the caller actor)")
    func stalledActorTimeoutDelivery() async {
        // Mirrors CoCAndTileEngine.process: the shared helper is `nonisolated(nonsending)`
        // (caller-isolated), so the timeout timer must not depend on the caller actor's executor.
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await StalledCommandBufferActor().waitForStalledBuffer()
        let elapsedMs = OpticalPipeline.milliseconds(from: started, to: clock.now)
        guard case .timedOut = outcome else {
            Issue.record("actor-isolated wait did not time out, got \(outcome)")
            return
        }
        #expect(elapsedMs >= 50 && elapsedMs < 2000, "actor timeout fired after \(elapsedMs) ms")
    }

    @Test("CoCAndTileEngine survives flat, zero-variance and NaN/Inf depth & luma inputs with finite bounded output")
    func coCEngineDegenerateInputsStayFiniteAndBounded() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let engine = try CoCAndTileEngine()
        let width = 96
        let height = 64
        let flatRGB = [Float](repeating: 0.03, count: width * height * 3)

        // 1) Flat zero-variance depth (constant 4 m) + flat dark frame, auto focus.
        let flatDepth = [Float](repeating: 4.0, count: width * height)
        let flat = try await engine.process(
            rgbLinear: flatRGB,
            depthMeters: flatDepth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 1.7, tileSize: 16)
        )
        #expect(flat.guideScale.isFinite && flat.guideScale > 0)
        #expect(flat.focusDistanceMeters.isFinite && abs(flat.focusDistanceMeters - 4.0) < 1e-4)
        #expect(flat.maxCoCPx.isFinite && flat.maxCoCPx > 0)
        let flatCoc = try #require(CoCAndTileEngine.readR32Float(from: flat.cocPxTexture))
        let flatInverse = try #require(CoCAndTileEngine.readR32Float(from: flat.inverseDepthRefinedTexture))
        #expect(flatCoc.count == width * height)
        #expect(flatInverse.count == width * height)
        #expect(flatCoc.allSatisfy { $0.isFinite && abs($0) <= Float(flat.maxCoCPx) + 1e-3 })
        #expect(flatInverse.allSatisfy { $0.isFinite && $0 > 0 })
        #expect(flat.dilatedTileBounds.allSatisfy { record in
            record.bounds.x.isFinite && record.bounds.y.isFinite && record.bounds.z.isFinite && record.bounds.w.isFinite
        })

        // 2) NaN / +Inf / -Inf / 0 / negative / huge / tiny depth poison with a manual focus
        //    plane: every output must still be finite and bounded (no NaN leak into CoC/bounds).
        var poisonedDepth = flatDepth
        let poisons: [Float] = [.nan, .infinity, -.infinity, 0, -2.0, 1e30, 1e-30]
        for (index, poison) in poisons.enumerated() {
            poisonedDepth[index * 7] = poison
            poisonedDepth[width * height - 1 - index * 5] = poison
        }
        let poisoned = try await engine.process(
            rgbLinear: flatRGB,
            depthMeters: poisonedDepth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 1.7, manualFocusDistanceMeters: 1.0, tileSize: 16)
        )
        let poisonedCoc = try #require(CoCAndTileEngine.readR32Float(from: poisoned.cocPxTexture))
        #expect(poisonedCoc.allSatisfy { $0.isFinite && abs($0) <= Float(poisoned.maxCoCPx) + 1e-3 })
        #expect(poisoned.dilatedTileBounds.allSatisfy { record in
            record.bounds.x.isFinite && record.bounds.y.isFinite && record.bounds.z.isFinite && record.bounds.w.isFinite
        })

        // 3) All-invalid depth with auto focus fails fast with the typed error (never hangs).
        let invalidDepth = [Float](repeating: .nan, count: width * height)
        do {
            _ = try await engine.process(
                rgbLinear: flatRGB,
                depthMeters: invalidDepth,
                width: width,
                height: height,
                request: CoCRequest(lens: lens, aperture: 1.7, tileSize: 16)
            )
            Issue.record("all-invalid depth did not throw")
        } catch let error as CoCAndTileError {
            #expect(error == .noValidDepthAtTap)
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        // 4) A non-finite diagnostic CoC override is ignored instead of feeding NaN into uniforms.
        let override = try await engine.process(
            rgbLinear: flatRGB,
            depthMeters: flatDepth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 1.7, maxCoCPx: .nan, tileSize: 16)
        )
        #expect(override.maxCoCPx.isFinite && override.maxCoCPx > 0)
        let overrideCoc = try #require(CoCAndTileEngine.readR32Float(from: override.cocPxTexture))
        #expect(overrideCoc.allSatisfy { $0.isFinite })
    }

    @Test("Degenerate histogram inputs keep guideScaleFromHistogram and stratifiedLayerCenters finite and bounded")
    func degenerateHistogramMathStaysFiniteAndBounded() throws {
        // P70 guide scale: empty / all-zero / non-finite percentile / non-finite maxValue / huge totals.
        #expect(CoCAndTileEngine.guideScaleFromHistogram([], percentile: 0.70, maxValue: 16.0) == 1.0)
        #expect(CoCAndTileEngine.guideScaleFromHistogram([0, 0, 0], percentile: 0.70, maxValue: 16.0) == 1.0)
        #expect(CoCAndTileEngine.guideScaleFromHistogram([5, 1, 1], percentile: 0.70, maxValue: .nan) == 1.0)
        #expect(CoCAndTileEngine.guideScaleFromHistogram([5, 1, 1], percentile: 0.70, maxValue: .infinity) == 1.0)
        let flatScale = CoCAndTileEngine.guideScaleFromHistogram([10_000, 0, 0, 0], percentile: .nan, maxValue: 16.0)
        #expect(flatScale.isFinite && flatScale > 0 && flatScale <= 16.0)
        let saturated = [UInt32](repeating: UInt32.max, count: 2048)
        let saturatedScale = CoCAndTileEngine.guideScaleFromHistogram(saturated, percentile: 0.70, maxValue: 16.0)
        #expect(saturatedScale.isFinite && saturatedScale > 0 && saturatedScale <= 16.0)
        let singleBinScale = CoCAndTileEngine.guideScaleFromHistogram([0, 0, 0, 7], percentile: 0.70, maxValue: 16.0)
        #expect(singleBinScale.isFinite && singleBinScale > 1e-3 && singleBinScale <= 16.0)

        // Stratified layer centers: empty / zero-mass / mismatched edges / single-bin mass /
        // NaN + Inf edges / absurd count must all stay finite, positive, sorted and bounded.
        let bins = 8
        let edges = OcclusionLayerMath.geometricEdges(sMin: 1.0, sMax: 64.0, bins: bins)
        #expect(OpticalPipeline.stratifiedLayerCenters(weightedHistogram: [], edges: edges, count: 3).isEmpty)
        #expect(OpticalPipeline.stratifiedLayerCenters(weightedHistogram: [UInt32](repeating: 0, count: bins), edges: edges, count: 3).isEmpty)
        #expect(OpticalPipeline.stratifiedLayerCenters(weightedHistogram: [1, 2, 3], edges: edges, count: 3).isEmpty)
        #expect(OpticalPipeline.stratifiedLayerCenters(weightedHistogram: [1, 2, 3], edges: edges, count: 1).isEmpty)
        let singleBin = OpticalPipeline.stratifiedLayerCenters(
            weightedHistogram: [0, 0, 0, 100, 0, 0, 0, 0],
            edges: edges,
            count: 3
        )
        #expect(singleBin.count <= 1)
        #expect(singleBin.allSatisfy { $0.isFinite && $0 > 0 })
        let ramp = [UInt32](repeating: 1000, count: bins)
        let rampCenters = OpticalPipeline.stratifiedLayerCenters(weightedHistogram: ramp, edges: edges, count: 3)
        #expect(rampCenters.count >= 2 && rampCenters.count <= 3)
        #expect(rampCenters == rampCenters.sorted())
        #expect(rampCenters.allSatisfy { $0.isFinite && $0 >= 1.0 && $0 <= 64.0 })
        let hugeCount = OpticalPipeline.stratifiedLayerCenters(weightedHistogram: ramp, edges: edges, count: 100_000)
        #expect(hugeCount.count <= bins)
        #expect(hugeCount.allSatisfy { $0.isFinite && $0 > 0 })
        let poisonedEdges: [Double] = [.nan, .infinity, 2.0, 4.0, 8.0, 16.0, 32.0, 64.0, Double.nan]
        let poisoned = OpticalPipeline.stratifiedLayerCenters(weightedHistogram: ramp, edges: poisonedEdges, count: 3)
        #expect(poisoned.count <= 3)
        #expect(poisoned.allSatisfy { $0.isFinite && $0 > 0 })
    }

    @Test("coc:* sub-stage breadcrumbs stay silent for interactivePreview renders")
    func cocSubTelemetryScope() async throws {
        let metal = try Self.makeMetal()
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let pipeline = try OpticalPipeline()
        let width = 112
        let height = 80
        let input = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: metal.device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let bits = Self.makeHalfFloatBand(width: width, height: height) { _, _ in (0.3, 0.28, 0.26) }
        bits.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                input.replace(
                    region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1)),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
                )
            }
        }
        let depth = MetricDepthMap(
            width: 56,
            height: 40,
            inverseDepth: [Float](repeating: 0.25, count: 56 * 40),
            focalLengthPx: 80,
            source: .heuristicFallback
        )
        _ = try await pipeline.render(
            request: OpticalRenderRequest(
                linearTexture: input,
                lens: lens,
                aperture: 1.7,
                manualFocusDistanceMeters: 1.0,
                qualityTier: .interactivePreview,
                applyGlare: false,
                applyDistortion: false,
                produceDisplayOutput: false,
                depthMap: depth,
                guidedDepthUpsampleStrength: 0.0,
                captureRefinedDepth: false,
                unloadDepthModelAfterGuided: false
            )
        )
        let previewLines = AppSessionLogger.shared.logText(scope: .current)
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("dims=112x80") }
        #expect(!previewLines.isEmpty)
        #expect(
            !previewLines.contains(where: { $0.contains("coc:") }),
            "interactivePreview renders must not emit coc:* sub-stage breadcrumbs"
        )
    }

    // MARK: - 10. Stage 9B-Fix-3D post-coc:tiles / pre-optical:coc gap regression

    /// Reproduces the exact device failure mode: both the 2304x3456 `fullCinemaExport`
    /// (`hc_50_f35` f/3.5 — a lens distinct from the existing `leica_q_28_f17` 2304x3456 timing
    /// gate so concurrent tests' lines stay scoped by `lens=`) and the 768x1024
    /// `interactivePreview` (`hc_80_f28`, the exact device preview configuration) must complete
    /// the post-`coc:tiles` / pre-`optical:coc`
    /// gap with ZERO unlogged/un-timed steps:
    ///   `coc:tiles` → `coc:post-tiles` → `optical:coc-join` → `optical:coc-prep` →
    ///   `optical:coc` → … → `optical:done`
    /// every line carrying `elapsedMs` + `gpuMs` + `status=completed` + `buffers` + `ramMB`, and
    /// the recorded command-buffer count must be IDENTICAL on `optical:coc-join`,
    /// `optical:coc-prep` and `optical:coc` (proving buffer #7 is the CoC `tileDilate` pass —
    /// counted with the guided depth pass — and that no hidden GPU pass sits in the gap).
    @Test("Post-coc:tiles / pre-optical:coc gap is timed, logged and buffer-clean on 2304x3456 fullCinemaExport and 768x1024 hc_80_f28 interactivePreview")
    func postCoCTilesGapTelemetryAcrossTiers() async throws {
        let metal = try Self.makeMetal()
        // Render A uses a different lens (`hc_50_f35`) than the existing `leica_q_28_f17`
        // 2304x3456 timing gate so both tests' `optical:coc` lines are uniquely scoped by
        // `lens=` even when Swift Testing runs them concurrently against the shared log file.
        let fullLens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_50_f35" }))
        let previewLens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))

        func fillCheckerScene(
            width: Int,
            height: Int,
            seed: Float
        ) throws -> MTLTexture {
            let texture = try GuidedDepthUpsampler.makeSharedRGBATexture(
                device: metal.device,
                width: width,
                height: height,
                pixelFormat: .rgba16Float
            )
            let bandHeight = 16
            let band = Self.makeHalfFloatBand(width: width, height: bandHeight) { x, y in
                let inPatch = x >= width / 2 - width / 10 && x < width / 2 + width / 10
                let checker: Float = ((x / 16 + y / 8) % 2 == 0) ? 1.0 : 0.7
                let base = 0.06 + 0.05 * seed
                if inPatch {
                    return (0.82 * checker, 0.62 * checker, 0.42 * checker)
                }
                return (base, base * 1.05, base * 1.15)
            }
            var row = 0
            while row < height {
                let rows = min(bandHeight, height - row)
                band.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        texture.replace(
                            region: MTLRegion(
                                origin: MTLOrigin(x: 0, y: row, z: 0),
                                size: MTLSize(width: width, height: rows, depth: 1)
                            ),
                            mipmapLevel: 0,
                            withBytes: base,
                            bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
                        )
                    }
                }
                row += rows
            }
            return texture
        }

        func twoPlaneDepth(
            width: Int,
            height: Int,
            source: DepthSource
        ) -> MetricDepthMap {
            var inverse = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let fx = Float(x) / Float(max(width - 1, 1))
                    let fy = Float(y) / Float(max(height - 1, 1))
                    let subject = abs(fx - 0.5) < 0.2 && abs(fy - 0.5) < 0.24
                    inverse[y * width + x] = subject ? (1.0 / 1.6) : (1.0 / 6.0)
                }
            }
            return MetricDepthMap(
                width: width,
                height: height,
                inverseDepth: inverse,
                focalLengthPx: 600,
                source: source
            )
        }

        // ---- Render A: 2304x3456 hc_50_f35 f/3.5 fullCinemaExport ----
        let fullWidth = 2304
        let fullHeight = 3456
        let fullPipeline = try OpticalPipeline()
        // Hot-path warm-up on the SAME pipeline instance (compiles the lazy 23-stage PSOs and
        // caches the hc_50_f35 f/3.5 PSF atlas) so the 2304x3456 render measures the real gap.
        let warmupInput = try fillCheckerScene(width: 256, height: 320, seed: 1.0)
        let warmupDepth = twoPlaneDepth(width: 64, height: 48, source: .depthPro2Global)
        _ = try await fullPipeline.render(
            request: OpticalRenderRequest(
                linearTexture: warmupInput,
                lens: fullLens,
                aperture: 3.5,
                manualFocusDistanceMeters: nil,
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: warmupDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: false,
                unloadDepthModelAfterGuided: false
            )
        )
        let fullInput = try fillCheckerScene(width: fullWidth, height: fullHeight, seed: 1.0)
        let fullDepth = twoPlaneDepth(width: 576, height: 768, source: .depthPro2Global)
        let fullResult = try await fullPipeline.render(
            request: OpticalRenderRequest(
                linearTexture: fullInput,
                lens: fullLens,
                aperture: 3.5,
                manualFocusDistanceMeters: nil,
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: fullDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: false,
                unloadDepthModelAfterGuided: false
            )
        )
        #expect(fullResult.width == fullWidth && fullResult.height == fullHeight)
        #expect(fullResult.depthSource == .depthPro2Global)

        // ---- Render B: 768x1024 hc_80_f28 interactivePreview (device Render 2 config) ----
        let previewWidth = 768
        let previewHeight = 1024
        let previewInput = try fillCheckerScene(width: previewWidth, height: previewHeight, seed: 2.0)
        let previewDepth = twoPlaneDepth(width: 384, height: 512, source: .avDepthData)
        let previewPipeline = try OpticalPipeline()
        let previewResult = try await previewPipeline.render(
            request: OpticalRenderRequest(
                linearTexture: previewInput,
                lens: previewLens,
                aperture: 2.8,
                manualFocusDistanceMeters: nil,
                qualityTier: .interactivePreview,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: previewDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: true,
                unloadDepthModelAfterGuided: false
            )
        )
        #expect(previewResult.width == previewWidth && previewResult.height == previewHeight)
        #expect(previewResult.refinedDepthMap != nil)

        // ---- Telemetry assertions ----
        let allLines = AppSessionLogger.shared.logText(scope: .current)
            .split(separator: "\n")
            .map(String.init)
        func metricInt(_ key: String, in line: String) -> Int? {
            guard let range = line.range(of: "\(key)=") else { return nil }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        func metricString(_ key: String, in line: String) -> String? {
            guard let range = line.range(of: "\(key)=") else { return nil }
            let value = line[range.upperBound...].prefix { !$0.isWhitespace }
            return value.isEmpty ? nil : String(value)
        }
        func assertOrdered(_ tokens: [String], in lines: [String]) {
            var cursor = 0
            for token in tokens {
                guard let found = lines[cursor...].firstIndex(where: { $0.contains("\(token) ") }) else {
                    Issue.record("missing or out-of-order '\(token)' log line")
                    continue
                }
                cursor = found + 1
            }
        }
        func assertTimedCompleted(_ tokens: [String], in lines: [String]) {
            for token in tokens {
                guard let line = lines.first(where: { $0.contains("\(token) ") }) else {
                    Issue.record("missing '\(token)' log line")
                    continue
                }
                #expect(line.contains("elapsedMs="), "'\(token)' missing elapsedMs")
                #expect(line.contains("gpuMs="), "'\(token)' missing gpuMs")
                #expect(line.contains("buffers="), "'\(token)' missing buffers")
                #expect(line.contains("ramMB="), "'\(token)' missing ramMB")
                #expect(line.contains("status=completed"), "'\(token)' lacks status=completed: \(line)")
            }
        }

        // Render A (fullCinemaExport): full ordered chain including the previously unlogged gap.
        let fullLines = allLines.filter { $0.contains("dims=\(fullWidth)x\(fullHeight)") }
        #expect(!fullLines.isEmpty)
        #expect(
            !fullLines.contains(where: { $0.contains("optical:error ") || $0.contains("optical:cancelled ") }),
            "fullCinemaExport render logged a terminal error/cancel"
        )
        assertOrdered(
            [
                "optical:enter", "optical:setup", "optical:coc-start", "optical:psf",
                "coc:luma-hist", "coc:map", "coc:tiles", "coc:post-tiles",
                "optical:coc-join", "optical:coc-prep", "optical:coc",
                "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"
            ],
            in: fullLines
        )
        assertTimedCompleted(
            [
                "coc:luma-hist", "coc:map", "coc:tiles", "coc:post-tiles",
                "optical:coc-join", "optical:coc-prep", "optical:coc",
                "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"
            ],
            in: fullLines
        )
        let fullPostTiles = try #require(fullLines.first(where: { $0.contains("coc:post-tiles ") }))
        let fullJoin = try #require(fullLines.first(where: { $0.contains("optical:coc-join ") && $0.contains("lens=hc_50_f35") }))
        let fullPrep = try #require(fullLines.first(where: { $0.contains("optical:coc-prep ") && $0.contains("lens=hc_50_f35") }))
        let fullCoC = try #require(fullLines.first(where: { $0.contains("optical:coc ") && $0.contains("lens=hc_50_f35") }))
        #expect(fullJoin.contains("join=resumed"))
        // Buffer #7 = guided depth pass (1) + CoC focus/clear/luma/bilateral/bounds/dilate (6).
        #expect(metricInt("buffers", in: fullPostTiles) == 6)
        let fullJoinBuffers = try #require(metricInt("buffers", in: fullJoin))
        let fullPrepBuffers = try #require(metricInt("buffers", in: fullPrep))
        let fullCoCBuffers = try #require(metricInt("buffers", in: fullCoC))
        #expect(fullJoinBuffers == 7, "expected guided + 6 CoC buffers, got \(fullJoinBuffers)")
        // Zero hidden GPU command buffer in the post-coc:tiles / pre-optical:coc gap.
        #expect(fullJoinBuffers == fullPrepBuffers && fullPrepBuffers == fullCoCBuffers)

        // Render B (interactivePreview 768x1024 hc_80_f28): same gap proof, coc:* stays silent.
        let previewLines = allLines.filter { $0.contains("dims=\(previewWidth)x\(previewHeight)") }
        #expect(!previewLines.isEmpty)
        #expect(
            !previewLines.contains(where: { $0.contains("coc:") }),
            "interactivePreview must stay coc:* quiet"
        )
        #expect(
            !previewLines.contains(where: { $0.contains("optical:error ") || $0.contains("optical:cancelled ") }),
            "interactivePreview render logged a terminal error/cancel"
        )
        assertOrdered(
            [
                "optical:enter", "optical:setup", "optical:coc-start", "optical:psf",
                "optical:coc-join", "optical:coc-prep", "optical:coc",
                "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"
            ],
            in: previewLines
        )
        assertTimedCompleted(
            [
                "optical:coc-join", "optical:coc-prep", "optical:coc",
                "optical:pullpush", "optical:bokeh", "optical:composite", "optical:done"
            ],
            in: previewLines
        )
        let previewJoin = try #require(previewLines.first(where: { $0.contains("optical:coc-join ") && $0.contains("lens=hc_80_f28") }))
        let previewPrep = try #require(previewLines.first(where: { $0.contains("optical:coc-prep ") && $0.contains("lens=hc_80_f28") }))
        let previewCoC = try #require(previewLines.first(where: { $0.contains("optical:coc ") && $0.contains("lens=hc_80_f28") }))
        #expect(previewJoin.contains("join=resumed"))
        let previewJoinBuffers = try #require(metricInt("buffers", in: previewJoin))
        let previewPrepBuffers = try #require(metricInt("buffers", in: previewPrep))
        let previewCoCBuffers = try #require(metricInt("buffers", in: previewCoC))
        #expect(previewJoinBuffers == 7, "expected guided + 6 CoC buffers, got \(previewJoinBuffers)")
        #expect(previewJoinBuffers == previewPrepBuffers && previewPrepBuffers == previewCoCBuffers)
        #expect(metricString("status", in: previewJoin) == "completed")
    }

    /// Stage 9B-Fix-3E regression for the exact `optical:coc-join` → `optical:coc-prep` window
    /// that went silent for 44–48.5 s on the Release (`-O`) device build while `-Onone` Simulator
    /// CI stayed green.
    ///
    /// That window is pure synchronous CPU code (arena alias, progress emit, dimension guard,
    /// CoC ceiling, inverse-depth release, tile-bounds buffer copy, sampling budget, field
    /// policy) with **zero** GPU submissions and **zero** awaits, so it cannot stall on its own.
    /// The render task had been resumed off the `OpticalPipeline` actor executor after the
    /// Stage 6–9 awaits: `render` wrapped the actor-isolated `performRender` in
    /// `TaskLocal.withValue` (`nonisolated(nonsending)` in the Swift 6.4 SDK) with an
    /// actor-isolated operation closure — the Swift 6.4.0 `-O` `OptimizeHopToExecutor` regression
    /// (swift#92915, fixed in swift#93358 / Swift 6.4.4 / Xcode 27.3). The telemetry task-local is
    /// now installed by a nonisolated static helper, and every discrete step of the gap logs a
    /// flush-immediate `optical:coc-gap-*` breadcrumb on full exports.
    ///
    /// This test renders BOTH device configurations — 4000×6000 `fullCinemaExport` with
    /// `heuristicFallback` coarse depth (guided ON) and 768×1024 `interactivePreview` — and
    /// asserts the gap chain is complete and ordered, every step carries elapsedMs / gpuMs /
    /// status / buffers / ramMB, the GPU time and buffer count are identical from `coc-join`
    /// through `coc-prep` to `optical:coc` (no hidden GPU pass), the tile-record byte count
    /// matches the 16×16 tile grid, and no `optical:error` / `optical:cancelled` is logged.
    @Test("Stage 9B-Fix-3E: optical:coc-join -> coc-prep gap steps are timed, ordered and GPU-clean on 4000x6000 fullCinemaExport (heuristicFallback) and 768x1024 interactivePreview")
    func cocJoinToPrepGapStepsAcrossTiers() async throws {
        let metal = try Self.makeMetal()
        // Distinct lens ids from every other optical render test so concurrent Swift Testing
        // renders' log lines never mix with the scopes asserted below.
        let fullLens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_150_f32" }))
        let previewLens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "batis_85_f18" }))

        func makeScene(width: Int, height: Int, seed: Float) throws -> MTLTexture {
            let texture = try GuidedDepthUpsampler.makeSharedRGBATexture(
                device: metal.device,
                width: width,
                height: height,
                pixelFormat: .rgba16Float
            )
            let bandHeight = 16
            let band = Self.makeHalfFloatBand(width: width, height: bandHeight) { x, y in
                let inPatch = x >= width / 2 - width / 10 && x < width / 2 + width / 10
                let checker: Float = ((x / 16 + y / 8) % 2 == 0) ? 1.0 : 0.7
                let base = 0.07 + 0.05 * seed
                if inPatch {
                    return (0.82 * checker, 0.62 * checker, 0.42 * checker)
                }
                return (base, base * 1.05, base * 1.15)
            }
            var row = 0
            while row < height {
                let rows = min(bandHeight, height - row)
                band.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        texture.replace(
                            region: MTLRegion(
                                origin: MTLOrigin(x: 0, y: row, z: 0),
                                size: MTLSize(width: width, height: rows, depth: 1)
                            ),
                            mipmapLevel: 0,
                            withBytes: base,
                            bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
                        )
                    }
                }
                row += rows
            }
            return texture
        }

        func twoPlaneDepth(width: Int, height: Int, source: DepthSource) -> MetricDepthMap {
            var inverse = [Float](repeating: 0, count: width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let fx = Float(x) / Float(max(width - 1, 1))
                    let fy = Float(y) / Float(max(height - 1, 1))
                    let subject = abs(fx - 0.5) < 0.2 && abs(fy - 0.5) < 0.24
                    inverse[y * width + x] = subject ? (1.0 / 1.6) : (1.0 / 6.0)
                }
            }
            return MetricDepthMap(
                width: width,
                height: height,
                inverseDepth: inverse,
                focalLengthPx: 600,
                source: source
            )
        }

        // ---- Render A: 4000x6000 hc_150_f32 f/3.2 fullCinemaExport, 576x768 heuristicFallback ----
        let fullWidth = 4000
        let fullHeight = 6000
        let fullPipeline = try OpticalPipeline()
        let fullInput = try makeScene(width: fullWidth, height: fullHeight, seed: 1.0)
        let fullDepth = twoPlaneDepth(width: 576, height: 768, source: .heuristicFallback)
        let fullResult = try await fullPipeline.render(
            request: OpticalRenderRequest(
                linearTexture: fullInput,
                lens: fullLens,
                aperture: 3.2,
                manualFocusDistanceMeters: nil,
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: fullDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: false,
                unloadDepthModelAfterGuided: false
            )
        )
        #expect(fullResult.width == fullWidth && fullResult.height == fullHeight)
        #expect(fullResult.depthSource == .heuristicFallback)
        #expect(fullResult.linearTexture.width == fullWidth && fullResult.linearTexture.height == fullHeight)

        // ---- Render B: 768x1024 batis_85_f18 f/1.8 interactivePreview (refined depth readback) ----
        let previewWidth = 768
        let previewHeight = 1024
        let previewPipeline = try OpticalPipeline()
        let previewInput = try makeScene(width: previewWidth, height: previewHeight, seed: 2.0)
        let previewDepth = twoPlaneDepth(width: 384, height: 512, source: .heuristicFallback)
        let previewResult = try await previewPipeline.render(
            request: OpticalRenderRequest(
                linearTexture: previewInput,
                lens: previewLens,
                aperture: 1.8,
                manualFocusDistanceMeters: nil,
                qualityTier: .interactivePreview,
                applyGlare: true,
                applyDistortion: true,
                produceDisplayOutput: false,
                depthMap: previewDepth,
                guidedDepthUpsampleStrength: 1.0,
                captureRefinedDepth: true,
                unloadDepthModelAfterGuided: false
            )
        )
        #expect(previewResult.width == previewWidth && previewResult.height == previewHeight)
        #expect(previewResult.refinedDepthMap != nil)

        // ---- Telemetry assertions ----
        let allLines = AppSessionLogger.shared.logText(scope: .current)
            .split(separator: "\n")
            .map(String.init)
        func metricInt(_ key: String, in line: String) -> Int? {
            guard let range = line.range(of: "\(key)=") else { return nil }
            let digits = line[range.upperBound...].prefix { $0.isNumber }
            return Int(digits)
        }
        func metricString(_ key: String, in line: String) -> String? {
            guard let range = line.range(of: "\(key)=") else { return nil }
            let value = line[range.upperBound...].prefix { !$0.isWhitespace }
            return value.isEmpty ? nil : String(value)
        }
        func assertOrdered(_ tokens: [String], in lines: [String]) {
            var cursor = 0
            for token in tokens {
                guard let found = lines[cursor...].firstIndex(where: { $0.contains("\(token) ") }) else {
                    Issue.record("missing or out-of-order '\(token)' log line")
                    continue
                }
                cursor = found + 1
            }
        }
        func assertTimedCompleted(_ tokens: [String], in lines: [String]) {
            for token in tokens {
                guard let line = lines.first(where: { $0.contains("\(token) ") }) else {
                    Issue.record("missing '\(token)' log line")
                    continue
                }
                #expect(line.contains("elapsedMs="), "'\(token)' missing elapsedMs")
                #expect(line.contains("gpuMs="), "'\(token)' missing gpuMs")
                #expect(line.contains("buffers="), "'\(token)' missing buffers")
                #expect(line.contains("ramMB="), "'\(token)' missing ramMB")
                #expect(line.contains("status=completed"), "'\(token)' lacks status=completed: \(line)")
            }
        }

        let gapStepTokens = [
            "optical:coc-gap-arena",
            "optical:coc-gap-emit",
            "optical:coc-gap-maxcoc",
            "optical:coc-gap-release",
            "optical:coc-gap-tilecount",
            "optical:coc-gap-tilealloc",
            "optical:coc-gap-tilecopy",
            "optical:coc-gap-budget",
            "optical:coc-gap-field"
        ]

        // ---- Render A (4000x6000 fullCinemaExport): every gap step named, ordered, GPU-clean ----
        let fullDimensioned = allLines.filter { $0.contains("dims=\(fullWidth)x\(fullHeight)") }
        let fullScoped = fullDimensioned.filter { $0.contains("lens=\(fullLens.id)") }
        #expect(!fullScoped.isEmpty)
        // `optical:error` / `optical:cancelled` lines carry `dims=` but no `lens=`, so the
        // terminal-state check must be scoped by dimensions only (same as the 9B-Fix-3D test).
        #expect(
            !fullDimensioned.contains(where: { $0.contains("optical:error ") || $0.contains("optical:cancelled ") }),
            "4000x6000 fullCinemaExport logged a terminal error/cancel"
        )
        assertOrdered(
            ["optical:enter", "optical:coc-start", "optical:coc-join"]
                + gapStepTokens
                + ["optical:coc-prep", "optical:coc"],
            in: fullScoped
        )
        assertTimedCompleted(
            ["optical:coc-join"] + gapStepTokens + ["optical:coc-prep", "optical:coc"],
            in: fullScoped
        )
        let fullJoin = try #require(fullScoped.first(where: { $0.contains("optical:coc-join ") }))
        let fullPrep = try #require(fullScoped.first(where: { $0.contains("optical:coc-prep ") }))
        let fullCoC = try #require(fullScoped.first(where: { $0.contains("optical:coc ") }))
        #expect(fullJoin.contains("join=resumed"))
        #expect(fullJoin.contains("tiles=250x375"))
        // Zero GPU submissions between coc-join and coc-prep: identical GPU time AND buffer count
        // (guided depth pass + 6 CoC command buffers) on every gap line.
        let joinGPUText = try #require(metricString("gpuMs", in: fullJoin))
        let fullGapLines = gapStepTokens.compactMap { token in
            fullScoped.first(where: { $0.contains("\(token) ") })
        }
        #expect(fullGapLines.count == gapStepTokens.count)
        for line in fullGapLines {
            #expect(metricString("gpuMs", in: line) == joinGPUText, "gap step changed gpuMs: \(line)")
            #expect(metricInt("buffers", in: line) == 7, "gap step changed buffers: \(line)")
            #expect(metricString("status", in: line) == "completed", "gap step not completed: \(line)")
            #expect(line.contains("lens=\(fullLens.id)"))
        }
        #expect(metricInt("buffers", in: fullPrep) == 7)
        #expect(metricInt("buffers", in: fullCoC) == 7)
        let arenaStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-arena ") }))
        #expect(arenaStep.contains("alias=done"))
        let maxCoCStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-maxcoc ") }))
        #expect(maxCoCStep.contains("maxCoC="))
        let releaseStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-release ") }))
        #expect(releaseStep.contains("released=inverseDepth"))
        let tileCountStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-tilecount ") }))
        #expect(metricInt("tileRecords", in: tileCountStep) == 250 * 375)
        #expect(metricInt("tileBytes", in: tileCountStep) == 250 * 375 * MemoryLayout<TileBoundsRecord>.stride)
        let tileAllocStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-tilealloc ") }))
        #expect(metricInt("tileBytes", in: tileAllocStep) == 250 * 375 * MemoryLayout<TileBoundsRecord>.stride)
        let tileCopyStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-tilecopy ") }))
        #expect(metricInt("tileRecords", in: tileCopyStep) == 250 * 375)
        #expect(metricInt("tileBytes", in: tileCopyStep) == 250 * 375 * MemoryLayout<TileBoundsRecord>.stride)
        let budgetStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-budget ") }))
        #expect(metricInt("bgSamples", in: budgetStep) != nil)
        #expect(metricInt("fgSamples", in: budgetStep) != nil)
        #expect(metricInt("rl", in: budgetStep) != nil)
        let fieldStep = try #require(fullScoped.first(where: { $0.contains("optical:coc-gap-field ") }))
        #expect(fieldStep.contains("field=1365x2048"))
        #expect(fieldStep.contains("usesBokehField=true"))
        // Stage 9B-Fix-3E stall regression gate: the `optical:coc-join` → `optical:coc-prep` window
        // itself must stay tiny. `elapsedMs` is measured from `cocStart` (before the PSF bake), so
        // the gap duration is the difference of the two logged elapsed values. On device this
        // window went silent for 44–48.5 s; CI shows a few ms (budget 5 s, i.e. ~10× below the
        // stall and generous enough for a loaded Simulator log file under parallel tests).
        let gapElapsedValues = ([fullJoin] + fullGapLines + [fullPrep]).compactMap {
            metricInt("elapsedMs", in: $0)
        }
        #expect(gapElapsedValues.count == gapStepTokens.count + 2, "missing elapsedMs on a gap line")
        for (earlier, later) in zip(gapElapsedValues, gapElapsedValues.dropFirst()) {
            #expect(later >= earlier, "gap elapsedMs went backwards: \(gapElapsedValues)")
            #expect(later - earlier < 5_000, "gap step took \(later - earlier) ms: \(gapElapsedValues)")
        }
        let gapDurationMs = try #require(gapElapsedValues.last) - (try #require(gapElapsedValues.first))
        #expect(gapDurationMs < 5_000, "optical:coc-join -> optical:coc-prep took \(gapDurationMs) ms")
        // The render also reaches its terminal `optical:done` line (status=completed).
        let fullDoneLines = allLines.filter {
            $0.contains("optical:done ") && $0.contains("dims=\(fullWidth)x\(fullHeight)")
        }
        #expect(fullDoneLines.contains(where: { $0.contains("status=completed") }))

        // ---- Render B (768x1024 interactivePreview): gap steps stay silent, chain intact ----
        let previewDimensioned = allLines.filter { $0.contains("dims=\(previewWidth)x\(previewHeight)") }
        let previewScoped = previewDimensioned.filter { $0.contains("lens=\(previewLens.id)") }
        #expect(!previewScoped.isEmpty)
        #expect(
            !previewDimensioned.contains(where: { $0.contains("coc:") || $0.contains("optical:coc-gap-") }),
            "interactivePreview must stay coc:* / coc-gap quiet"
        )
        #expect(
            !previewDimensioned.contains(where: { $0.contains("optical:error ") || $0.contains("optical:cancelled ") }),
            "interactivePreview render logged a terminal error/cancel"
        )
        assertOrdered(
            ["optical:enter", "optical:coc-start", "optical:coc-join", "optical:coc-prep", "optical:coc"],
            in: previewScoped
        )
        assertTimedCompleted(
            ["optical:coc-join", "optical:coc-prep", "optical:coc"],
            in: previewScoped
        )
        let previewJoin = try #require(previewScoped.first(where: { $0.contains("optical:coc-join ") }))
        let previewPrep = try #require(previewScoped.first(where: { $0.contains("optical:coc-prep ") }))
        let previewCoC = try #require(previewScoped.first(where: { $0.contains("optical:coc ") }))
        #expect(previewJoin.contains("join=resumed"))
        #expect(previewJoin.contains("tiles=48x64"))
        let previewJoinBuffers = try #require(metricInt("buffers", in: previewJoin))
        #expect(previewJoinBuffers == 7, "expected guided + 6 CoC buffers, got \(previewJoinBuffers)")
        #expect(metricInt("buffers", in: previewPrep) == previewJoinBuffers)
        #expect(metricInt("buffers", in: previewCoC) == previewJoinBuffers)
        #expect(metricString("gpuMs", in: previewPrep) == metricString("gpuMs", in: previewJoin))
        #expect(metricInt("tileRecords", in: previewPrep) == 48 * 64)
        #expect(previewPrep.contains("field=768x1024"))
        #expect(previewPrep.contains("fieldScale=1.0000"))
        let previewDoneLines = allLines.filter {
            $0.contains("optical:done ") && $0.contains("dims=\(previewWidth)x\(previewHeight)")
        }
        #expect(previewDoneLines.contains(where: { $0.contains("status=completed") }))
    }

    /// A cancelled optical render must always terminate with a flush-immediate
    /// `optical:cancelled` line naming the stage, buffers and RAM — never disappear silently —
    /// and must never emit `optical:done`.
    @Test("Cancelled optical render logs a terminal optical:cancelled line instead of vanishing silently")
    func cancelledOpticalRenderLogsTerminalLine() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "leica_q_28_f17" }))
        let width = 192
        let height = 128
        let input = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: try Self.makeMetal().device,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        let depth = MetricDepthMap(
            width: 48,
            height: 32,
            inverseDepth: [Float](repeating: 0.25, count: 48 * 32),
            focalLengthPx: 80,
            source: .heuristicFallback
        )
        let pipeline = try OpticalPipeline()
        let request = OpticalRenderRequest(
            linearTexture: input,
            lens: lens,
            aperture: 1.7,
            manualFocusDistanceMeters: 1.0,
            qualityTier: .interactivePreview,
            applyGlare: false,
            applyDistortion: false,
            produceDisplayOutput: false,
            depthMap: depth,
            guidedDepthUpsampleStrength: 1.0,
            captureRefinedDepth: false,
            unloadDepthModelAfterGuided: false
        )
        // Deterministic cancellation: hold the render behind a gate, cancel the task first, then
        // open the gate so `render` always starts with `Task.isCancelled == true`.
        let startGate = CancellationStartGate()
        let task = Task {
            await startGate.wait()
            return try await pipeline.render(request: request)
        }
        task.cancel()
        startGate.open()
        do {
            _ = try await task.value
            Issue.record("cancelled render unexpectedly returned a result")
        } catch is CancellationError {
            // Expected: `render` converts the cancellation into a terminal `optical:cancelled` log.
        } catch {
            Issue.record("cancelled render threw a non-cancellation error: \(error)")
        }
        let lines = AppSessionLogger.shared.logText(scope: .current)
            .split(separator: "\n")
            .map(String.init)
            .filter { $0.contains("dims=\(width)x\(height)") }
        #expect(lines.contains(where: { $0.contains("optical:enter ") }))
        let cancelled = try #require(lines.first(where: { $0.contains("optical:cancelled ") }))
        #expect(cancelled.contains("stage="))
        #expect(cancelled.contains("buffers="))
        #expect(cancelled.contains("ramMB="))
        #expect(cancelled.contains("elapsedMs="))
        #expect(cancelled.contains("reason=task-cancelled"))
        #expect(!lines.contains(where: { $0.contains("optical:done ") }))
    }
}

/// Lock-protected one-shot start gate for deterministic cancellation tests.
private final class CancellationStartGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened {
                lock.unlock()
                continuation.resume()
                return
            }
            waiter = continuation
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        opened = true
        let pending = waiter
        waiter = nil
        lock.unlock()
        pending?.resume()
    }
}

/// Actor-isolated stalled command-buffer waiter (Stage 9B-Fix-3C timeout-delivery regression).
private actor StalledCommandBufferActor {
    func waitForStalledBuffer() async -> MetalCommandBufferGate.Outcome {
        let gate = MetalCommandBufferGate()
        return await awaitMetalCommandGate(gate, timeoutSeconds: 0.08) {}
    }
}

/// Lock-protected ordered phase recorder for the render breadcrumb assertions.
private final class PhaseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var phases: [String] = []

    func append(_ phase: String) {
        lock.lock()
        phases.append(phase)
        lock.unlock()
    }

    func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return phases
    }
}

/// Lock-protected never-resumed continuation modelling a non-cancellable CoreML worker call.
private final class StalledOperationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int, Never>?
    private var timedOut = false
    private var lateFinish = false

    var didTimeOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return timedOut
    }

    var didLateFinish: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lateFinish
    }

    func park(_ continuation: CheckedContinuation<Int, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func resume(_ value: Int) {
        lock.lock()
        let parked = continuation
        continuation = nil
        lock.unlock()
        parked?.resume(returning: value)
    }

    func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
    }

    func markLateFinish() {
        lock.lock()
        lateFinish = true
        lock.unlock()
    }
}
