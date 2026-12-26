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
}
