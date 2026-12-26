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
    func guidedDepthUpsampleEdgeSharpness() throws {
        let metal = try Self.makeMetal()
        let upsampler = try GuidedDepthUpsampler(device: metal.device, library: metal.library)
        let width = 64
        let height = 48
        let coarseWidth = 16
        let coarseHeight = 12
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

        // Coarse (16×12) depth step: 2 m on the left half, 5 m on the right half.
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
            radius: 2,
            sigmaSpatial: 1.0,
            sigmaRange: 0.10
        )
        try upsampler.upsampleSync(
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

        // Flat interior depths must not shift (error < 0.01 m on both sides).
        var maxLeftError: Float = 0
        var maxRightError: Float = 0
        for y in 0..<height {
            for x in 0..<width {
                let value = refined[y * width + x]
                if x < edgeX - 8 {
                    maxLeftError = max(maxLeftError, abs(value - nearDepth))
                } else if x > edgeX + 8 {
                    maxRightError = max(maxRightError, abs(value - farDepth))
                }
            }
        }
        #expect(maxLeftError < 0.01, "left interior depth error \(maxLeftError)") 
        #expect(maxRightError < 0.01, "right interior depth error \(maxRightError)")

        // The depth step aligns with the RGB boundary (within 1 px).
        let firstFarColumn = middleRow.firstIndex(where: { $0 >= (nearDepth + farDepth) * 0.5 }) ?? -1
        #expect(abs(firstFarColumn - edgeX) <= 1, "edge landed at column \(firstFarColumn), RGB edge at \(edgeX)")

        // The hook is real: strength 0 falls back to plain bilinear resampling (wider transition).
        let baselineOutput = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: metal.device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try upsampler.upsampleSync(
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

    @Test("Guided depth upsampler is bounded to radius 2 and completes a 4500x3000 (Auto-48MP crop) pass")
    func guidedDepthHighResolutionCompletes() throws {
        // Radius is capped at 2 (25 taps/pixel) so the full-resolution pass stays a short,
        // bounded GPU dispatch instead of stalling the Metal watchdog.
        #expect(GuidedDepthUpsampleOptions(radius: 3).radius == 2)
        #expect(GuidedDepthUpsampleOptions(radius: 0).radius == 1)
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
        try upsampler.upsampleSync(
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
