import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
@testable import CineGlass

@Suite("Full 23-stage optical pipeline, master render coordinator & Stage 6 ABI")
struct OpticalPipeline23Tests {
    private final class BundleToken: NSObject {}

    /// Lock-protected Sendable collector for optical stage progress events.
    private final class ProgressRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [OpticalStageProgress] = []

        func record(_ event: OpticalStageProgress) {
            lock.lock()
            events.append(event)
            lock.unlock()
        }

        func snapshot() -> [OpticalStageProgress] {
            lock.lock()
            defer { lock.unlock() }
            return events
        }
    }

    // MARK: - Shared helpers

    private static func makeOpticalPipeline() throws -> OpticalPipeline {
        do {
            return try OpticalPipeline(depthEstimator: NativeDepthFallback())
        } catch OpticalPipelineError.metalUnavailable {
            throw CocoaError(.featureUnsupported)
        } catch OpticalPipelineError.libraryUnavailable {
            throw CocoaError(.featureUnsupported)
        }
    }

    private static func loadLenses() -> [String: LensProfile] {
        let profiles = LensProfileLoader.loadAll(from: .main)
        var map: [String: LensProfile] = [:]
        for profile in profiles {
            map[profile.id] = profile
        }
        return map
    }

    private static func requireLens(_ id: String) throws -> LensProfile {
        guard let lens = loadLenses()[id] else {
            throw CocoaError(.fileNoSuchFile)
        }
        return lens
    }

    private static let lumaWeights: (Double, Double, Double) = (0.2126, 0.7152, 0.0722)

    private static func luma(rgb: [Float], pixel: Int) -> Double {
        let base = pixel * 3
        return Double(rgb[base]) * lumaWeights.0
            + Double(rgb[base + 1]) * lumaWeights.1
            + Double(rgb[base + 2]) * lumaWeights.2
    }

    private static func normalizedLumaPatch(
        rgb: [Float],
        width: Int,
        cx: Int,
        cy: Int,
        half: Int
    ) -> [Double] {
        var values: [Double] = []
        values.reserveCapacity((2 * half + 1) * (2 * half + 1))
        for y in (cy - half)...(cy + half) {
            for x in (cx - half)...(cx + half) {
                values.append(luma(rgb: rgb, pixel: y * width + x))
            }
        }
        let sum = values.reduce(0, +)
        guard sum > 1e-12 else { return values }
        return values.map { $0 / sum }
    }

    private static func l1Distance(_ a: [Double], _ b: [Double]) -> Double {
        var total = 0.0
        for index in 0..<min(a.count, b.count) {
            total += abs(a[index] - b[index])
        }
        return total
    }

    /// Weighted RMS radius spread across R/G/B channels (LoCA chromatic rim signature).
    private static func channelRadiusSpread(
        rgb: [Float],
        width: Int,
        cx: Int,
        cy: Int,
        half: Int
    ) -> Double {
        var rms = [Double](repeating: 0, count: 3)
        for channel in 0..<3 {
            var total = 0.0
            var moment = 0.0
            for y in (cy - half)...(cy + half) {
                for x in (cx - half)...(cx + half) {
                    let value = max(Double(rgb[(y * width + x) * 3 + channel]), 0.0)
                    let dx = Double(x - cx)
                    let dy = Double(y - cy)
                    total += value
                    moment += value * (dx * dx + dy * dy)
                }
            }
            rms[channel] = total > 1e-12 ? (moment / total).squareRoot() : 0.0
        }
        return (rms.max() ?? 0.0) - (rms.min() ?? 0.0)
    }

    private static func exifUserComment(from data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let propertiesRef = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else {
            return nil
        }
        let properties = propertiesRef as NSDictionary
        guard let exif = properties.object(forKey: kCGImagePropertyExifDictionary as String) as? NSDictionary else {
            return nil
        }
        if let text = exif.object(forKey: kCGImagePropertyExifUserComment as String) as? String {
            return text
        }
        if let commentData = exif.object(forKey: kCGImagePropertyExifUserComment as String) as? Data {
            return String(data: commentData, encoding: .utf8)
        }
        return nil
    }

    private static func decodedExifTag(from data: Data) throws -> FilmExifTag? {
        guard let comment = exifUserComment(from: data) else { return nil }
        let jsonText: String
        if let start = comment.firstIndex(of: "{"), let end = comment.lastIndex(of: "}"), start <= end {
            jsonText = String(comment[start...end])
        } else {
            jsonText = comment
        }
        return try JSONDecoder().decode(FilmExifTag.self, from: Data(jsonText.utf8))
    }

    private static func syntheticMetadata(lens: LensProfile) -> CaptureMetadata {
        CaptureMetadata(
            lensID: lens.id,
            lensEngraving: lens.engravingLabel,
            exifFocalLength35mm: lens.equivalentFocalLength35mm,
            hardwareZoomFactor: 2.0,
            aperture: lens.defaultAperture,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.4,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 0,
            timestamp: Date(timeIntervalSince1970: 1_735_000_000)
        )
    }

    /// Synthetic two-depth scene: background at 8 m, foreground disc at 0.8 m.
    private static func syntheticScene(width: Int, height: Int) -> (
        rgb: [Float],
        depth: MetricDepthMap
    ) {
        var rgb = [Float](repeating: 0, count: width * height * 3)
        var inverse = [Float](repeating: 0, count: width * height)
        let centerX = Double(width) * 0.5
        let centerY = Double(height) * 0.5
        let discRadius = Double(min(width, height)) * 0.18
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let dx = Double(x) - centerX
                let dy = Double(y) - centerY
                let r = (dx * dx + dy * dy).squareRoot()
                let fgAlpha = min(max((discRadius - r) / 1.4 + 0.5, 0.0), 1.0)
                let yn = Double(y) / Double(max(height - 1, 1))
                let xn = Double(x) / Double(max(width - 1, 1))
                var bgR = 0.05 + 0.08 * xn
                var bgG = 0.07 + 0.09 * yn
                var bgB = 0.14 + 0.10 * (1.0 - yn)
                // Background specular highlight.
                let sx = Double(x) - Double(width) * 0.80
                let sy = Double(y) - Double(height) * 0.22
                let spot = 6.0 * exp(-(sx * sx + sy * sy) / (2.0 * 1.8 * 1.8))
                bgR += spot * 1.0
                bgG += spot * 0.82
                bgB += spot * 0.55
                // Foreground amber disc with a small bright core.
                let fgR = 0.78 + 2.2 * exp(-(r * r) / (2.0 * 2.2 * 2.2))
                let fgG = 0.36 + 1.1 * exp(-(r * r) / (2.0 * 2.2 * 2.2))
                let fgB = 0.08 + 0.25 * exp(-(r * r) / (2.0 * 2.2 * 2.2))
                let base = index * 3
                rgb[base] = Float(bgR * (1 - fgAlpha) + fgR * fgAlpha)
                rgb[base + 1] = Float(bgG * (1 - fgAlpha) + fgG * fgAlpha)
                rgb[base + 2] = Float(bgB * (1 - fgAlpha) + fgB * fgAlpha)
                let depth = 8.0 * (1 - fgAlpha) + 0.8 * fgAlpha
                inverse[index] = Float(1.0 / depth)
            }
        }
        let depthMap = MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: (85.0 / 36.0) * Double(width),
            source: .avDepthData
        )
        return (rgb, depthMap)
    }

    // MARK: - 1. ABI layout parity

    @Test("Stage 6 uniform mirrors match the 16-byte-aligned Metal ABI")
    func uniformMirrorsMatchMetalABI() {
        // Existing Stage 5 structs remain intact.
        #expect(MemoryLayout<PSFBakerUniforms>.stride == 240)
        #expect(MemoryLayout<CoCUniforms>.stride == 96)
        #expect(MemoryLayout<TileBoundsRecord>.stride == 16)
        #expect(MemoryLayout<FocusResult>.stride == 16)

        // Stage 6 structs.
        #expect(MemoryLayout<SpecularPointRecord>.size == 48)
        #expect(MemoryLayout<SpecularPointRecord>.stride == 48)
        #expect(MemoryLayout<SpecularPointRecord>.alignment == 16)
        #expect(MemoryLayout<SpecularPointRecord>.offset(of: \.pos) == 0)
        #expect(MemoryLayout<SpecularPointRecord>.offset(of: \.coc) == 8)
        #expect(MemoryLayout<SpecularPointRecord>.offset(of: \._pad) == 12)
        #expect(MemoryLayout<SpecularPointRecord>.offset(of: \.rgb) == 16)
        #expect(MemoryLayout<SpecularPointRecord>.offset(of: \.energy) == 32)

        #expect(MemoryLayout<SpecularAtomicCounter>.size == 16)
        #expect(MemoryLayout<SpecularAtomicCounter>.stride == 16)
        #expect(MemoryLayout<SpecularAtomicCounter>.offset(of: \.count) == 0)
        #expect(MemoryLayout<SpecularAtomicCounter>.offset(of: \.maxCount) == 4)

        #expect(MemoryLayout<BlurUniforms>.size == 32)
        #expect(MemoryLayout<BlurUniforms>.alignment == 16)
        #expect(MemoryLayout<BlurUniforms>.offset(of: \.params) == 16)

        #expect(MemoryLayout<InpaintUniforms>.size == 80)
        #expect(MemoryLayout<InpaintUniforms>.stride == 80)
        #expect(MemoryLayout<InpaintUniforms>.alignment == 16)
        #expect(MemoryLayout<InpaintUniforms>.offset(of: \.stage) == 16)
        #expect(MemoryLayout<InpaintUniforms>.offset(of: \.options) == 32)
        #expect(MemoryLayout<InpaintUniforms>.offset(of: \.tensor) == 48)
        #expect(MemoryLayout<InpaintUniforms>.offset(of: \.extra) == 64)

        #expect(MemoryLayout<SpecularExtractUniforms>.size == 80)
        #expect(MemoryLayout<SpecularExtractUniforms>.alignment == 16)
        #expect(MemoryLayout<SpecularExtractUniforms>.offset(of: \.kernelParams) == 16)
        #expect(MemoryLayout<SpecularExtractUniforms>.offset(of: \.thresholds) == 32)
        #expect(MemoryLayout<SpecularExtractUniforms>.offset(of: \.options) == 48)
        #expect(MemoryLayout<SpecularExtractUniforms>.offset(of: \.extra) == 64)

        #expect(MemoryLayout<OcclusionLayerUniforms>.size == 112)
        #expect(MemoryLayout<OcclusionLayerUniforms>.stride == 112)
        #expect(MemoryLayout<OcclusionLayerUniforms>.alignment == 16)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.layerMinCoC) == 0)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.layerMaxCoC) == 16)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.layerCenterCoC) == 32)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.layerCount) == 48)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.remap) == 64)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.options) == 80)
        #expect(MemoryLayout<OcclusionLayerUniforms>.offset(of: \.extra) == 96)

        #expect(MemoryLayout<GatherUniforms>.size == 112)
        #expect(MemoryLayout<GatherUniforms>.stride == 112)
        #expect(MemoryLayout<GatherUniforms>.alignment == 16)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.image) == 0)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.kernelParams) == 16)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.options) == 32)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.coc) == 48)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.jitter) == 64)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.selector) == 80)
        #expect(MemoryLayout<GatherUniforms>.offset(of: \.outside) == 96)

        #expect(MemoryLayout<RLDeconvUniforms>.size == 96)
        #expect(MemoryLayout<RLDeconvUniforms>.stride == 96)
        #expect(MemoryLayout<RLDeconvUniforms>.alignment == 16)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.info) == 0)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.patchParams) == 16)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.kernelParams) == 32)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.frame) == 48)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.atlas) == 64)
        #expect(MemoryLayout<RLDeconvUniforms>.offset(of: \.extra) == 80)

        #expect(MemoryLayout<SplatTileEntry>.size == 8)
        #expect(MemoryLayout<SplatTileEntry>.stride == 8)

        #expect(MemoryLayout<MAPDefringeUniforms>.size == 64)
        #expect(MemoryLayout<MAPDefringeUniforms>.stride == 64)
        #expect(MemoryLayout<MAPDefringeUniforms>.alignment == 16)
        #expect(MemoryLayout<MAPDefringeUniforms>.offset(of: \.layer) == 16)
        #expect(MemoryLayout<MAPDefringeUniforms>.offset(of: \.params) == 32)
        #expect(MemoryLayout<MAPDefringeUniforms>.offset(of: \.extra) == 48)

        #expect(MemoryLayout<LensFinishingUniforms>.size == 112)
        #expect(MemoryLayout<LensFinishingUniforms>.stride == 112)
        #expect(MemoryLayout<LensFinishingUniforms>.alignment == 16)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.image) == 0)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.geometry) == 16)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.vignette) == 32)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.tint) == 48)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.glare) == 64)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.distortion) == 80)
        #expect(MemoryLayout<LensFinishingUniforms>.offset(of: \.extra) == 96)

        // Factory packing sanity.
        let gather = GatherUniforms.make(
            width: 384,
            height: 288,
            tileSize: 16,
            samples: 448,
            qualityTier: 2,
            mipLevelCount: 5,
            maxCoCPx: 64,
            layerMode: 1,
            atlasSign: -1,
            layerCocMagnitude: 30
        )
        #expect(gather.image == SIMD4<UInt32>(384, 288, 24, 18))
        #expect(gather.kernelParams == SIMD4<UInt32>(448, 49, 13, 8))
        #expect(gather.options == SIMD4<UInt32>(2, 1, 5, 1))
        #expect(gather.selector == SIMD4<Float>(16, 1, -1, 30))

        let rl = RLDeconvUniforms.make(
            pointCount: 8,
            width: 96,
            height: 64,
            iterations: 4,
            patchRadius: 5,
            tileSize: 64,
            nativeSigmaPx: 1.4,
            maxRadiusPx: 20,
            tileEntryCapacity: 128
        )
        #expect(rl.info == SIMD4<UInt32>(8, 96, 64, 4))
        #expect(rl.patchParams == SIMD4<UInt32>(5, 11, 64, 2))
        #expect(rl.kernelParams.x == 1.4)
        #expect(rl.extra.x == 128)
    }

    // MARK: - 2. Stages 10-11

    @Test("Stages 10-11 structure-tensor Pull-Push beats isotropic fill on an occluded diagonal line")
    func pullPushStructureBeatsIsotropic() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let width = 96
        let height = 96
        let p0 = (x: 12.0, y: 82.0)
        let p1 = (x: 84.0, y: 14.0)
        let dirX = p1.x - p0.x
        let dirY = p1.y - p0.y
        let length = (dirX * dirX + dirY * dirY).squareRoot()

        var rgb = [Float](repeating: 0, count: width * height * 3)
        var coc = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let base = 0.02 + 0.012 * Double(y) / Double(height) + 0.008 * Double(x) / Double(width)
                var r = base * 0.9
                var g = base
                var b = base * 1.15
                // Distance to the diagonal line segment.
                let px = Double(x) - p0.x
                let py = Double(y) - p0.y
                let along = (px * dirX + py * dirY) / length
                let perp = abs(px * (-dirY) + py * dirX) / length
                if along >= -4.0 && along <= length + 4.0 {
                    let core = exp(-(perp / 1.7) * (perp / 1.7))
                    let halo = exp(-(perp / 5.0) * (perp / 5.0))
                    let line = 0.95 * core + 0.25 * halo
                    r += line * 1.0
                    g += line * 0.82
                    b += line * 0.55
                }
                rgb[index * 3] = Float(r)
                rgb[index * 3 + 1] = Float(g)
                rgb[index * 3 + 2] = Float(b)
                let dx = Double(x) - 48.0
                let dy = Double(y) - 48.0
                coc[index] = (dx * dx + dy * dy) <= 15.0 * 15.0 ? -12.0 : 0.0
            }
        }

        let isotropic = try await pipeline.debugInpaint(
            rgb: rgb,
            cocPx: coc,
            width: width,
            height: height,
            structure: false
        )
        let structured = try await pipeline.debugInpaint(
            rgb: rgb,
            cocPx: coc,
            width: width,
            height: height,
            structure: true
        )

        #expect(isotropic.filled.count == width * height * 3)
        #expect(structured.filled.count == width * height * 3)
        #expect(structured.orientation.count == width * height * 4)
        #expect(structured.filled.allSatisfy { $0.isFinite })
        #expect(isotropic.filled.allSatisfy { $0.isFinite })

        // Coherence stays in [0, 1] and the tangent field is unit length inside the hole.
        var coherenceValid = true
        var tangentUnit = true
        for index in 0..<(width * height) {
            let tx = Double(structured.orientation[index * 4])
            let ty = Double(structured.orientation[index * 4 + 1])
            let coherence = Double(structured.orientation[index * 4 + 2])
            if !coherence.isFinite || coherence < -1e-3 || coherence > 1.0 + 1e-3 {
                coherenceValid = false
            }
            if coc[index] < -0.5 {
                let lengthT = (tx * tx + ty * ty).squareRoot()
                if abs(lengthT - 1.0) > 1e-2 { tangentUnit = false }
            }
        }
        #expect(coherenceValid)
        #expect(tangentUnit)

        var isotropicMSE = 0.0
        var structureMSE = 0.0
        var count = 0
        for index in 0..<(width * height) where coc[index] < -0.5 {
            for channel in 0..<3 {
                let reference = Double(rgb[index * 3 + channel])
                let isoDiff = Double(isotropic.filled[index * 3 + channel]) - reference
                let strDiff = Double(structured.filled[index * 3 + channel]) - reference
                isotropicMSE += isoDiff * isoDiff
                structureMSE += strDiff * strDiff
                count += 1
            }
        }
        isotropicMSE /= Double(max(count, 1))
        structureMSE /= Double(max(count, 1))
        #expect(isotropicMSE > 1e-5)
        #expect(structureMSE < isotropicMSE * 0.6)
    }

    // MARK: - 3. Stage 14

    @Test("Stage 14 keeps continuous ramps as one layer and splits sharp depth jumps into ≤ 4 layers")
    func occlusionLayerPartition() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let width = 96
        let height = 32

        // Continuous smooth CoC ramp (gradient 0.21 px/px << jump threshold).
        var ramp = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                ramp[y * width + x] = -(2.0 + 20.0 * Float(x) / Float(width - 1))
            }
        }
        let rampResult = try await pipeline.debugPartitionLayers(
            cocPx: ramp,
            width: width,
            height: height
        )
        #expect(rampResult.centersSigned.count == 1)
        #expect(rampResult.layerIndex.count == width * height)
        #expect(rampResult.layerIndex.allSatisfy { $0 == 0 })

        // Three sharp depth jumps: |CoC| = 3, 10, 24 px.
        var bands = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let value: Float = x < 32 ? -3 : (x < 64 ? -10 : -24)
                bands[y * width + x] = value
            }
        }
        let bandResult = try await pipeline.debugPartitionLayers(
            cocPx: bands,
            width: width,
            height: height
        )
        #expect(bandResult.centersSigned.count == 3)
        #expect(bandResult.centersSigned.count <= 4)
        #expect(bandResult.centersSigned[0] > bandResult.centersSigned[1])
        #expect(bandResult.centersSigned[1] > bandResult.centersSigned[2])
        #expect(abs(-bandResult.centersSigned[0] - 3.0) < 1.2)
        #expect(abs(-bandResult.centersSigned[1] - 10.0) < 2.5)
        #expect(abs(-bandResult.centersSigned[2] - 24.0) < 4.0)
        // Each band interior maps to a single distinct layer index (far -> near).
        let bandIndexRanges: [(ClosedRange<Int>, Int32)] = [(6...27, 0), (37...59, 1), (69...91, 2)]
        for (range, expected) in bandIndexRanges {
            for x in range {
                var values = Set<Int32>()
                for y in 0..<height {
                    values.insert(bandResult.layerIndex[y * width + x])
                }
                #expect(values == [expected])
            }
        }
    }

    // MARK: - 4. Stages 12, 15, 16 & 19, 20

    @Test("Stages 15-16 radial gather + RL splat produce lens-specific bokeh and RL sharpens impulses")
    func radialGatherRLSplatAndLensBokeh() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let lenses = Self.loadLenses()
        let width = 128
        let height = 128

        // --- RL deconvolution sharpens a blurred impulse peak ---------------------
        var impulse = [Float](repeating: 0, count: 32 * 32 * 3)
        for y in 0..<32 {
            for x in 0..<32 {
                let dx = Double(x) - 15.0
                let dy = Double(y) - 15.0
                let value = 18.0 * exp(-(dx * dx + dy * dy) / (2.0 * 1.6 * 1.6))
                let index = (y * 32 + x) * 3
                impulse[index] = Float(value)
                impulse[index + 1] = Float(value * 0.85)
                impulse[index + 2] = Float(value * 0.65)
            }
        }
        let rl = try await pipeline.debugRLPeak(
            rgb: impulse,
            width: 32,
            height: 32,
            cocValue: 5.0,
            sigma: 1.4,
            iterations: 4
        )
        #expect(rl.count >= 1)
        #expect(rl.inputPeakLuma > 2.2)
        #expect(rl.sharpenedPeakLuma > rl.inputPeakLuma * 1.15)
        #expect(rl.energyBefore.count == rl.energyAfter.count)
        let energyBefore = rl.energyBefore.reduce(0, +)
        let energyAfter = rl.energyAfter.reduce(0, +)
        #expect(abs(energyBefore - energyAfter) <= max(abs(energyBefore) * 1e-3, 1e-4))

        // --- Background bokeh ball: center vs corner & lens-specific signatures ----
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let base = 0.002 + 0.0006 * Double((x + y) % 7)
                let index = (y * width + x) * 3
                rgb[index] = Float(base)
                rgb[index + 1] = Float(base)
                rgb[index + 2] = Float(base * 1.1)
            }
        }
        let centerPoint = (x: 60, y: 64)
        let cornerPoint = (x: 104, y: 28)
        func addPoint(_ cx: Int, _ cy: Int, _ color: (Double, Double, Double)) {
            for y in 0..<height {
                for x in 0..<width {
                    let dx = Double(x - cx)
                    let dy = Double(y - cy)
                    let weight = exp(-(dx * dx + dy * dy) / (2.0 * 1.55 * 1.55))
                    let index = (y * width + x) * 3
                    rgb[index] += Float(color.0 * weight)
                    rgb[index + 1] += Float(color.1 * weight)
                    rgb[index + 2] += Float(color.2 * weight)
                }
            }
        }
        addPoint(centerPoint.x, centerPoint.y, (21.0, 14.0, 7.0))
        addPoint(cornerPoint.x, cornerPoint.y, (7.0, 13.0, 21.0))
        let coc = [Float](repeating: 40.0, count: width * height)

        var centerPatches: [String: [Double]] = [:]
        var cornerPatches: [String: [Double]] = [:]
        var centerSpreads: [String: Double] = [:]

        for lensID in ["hc_50_f35", "batis_85_f18", "leica_q_28_f17"] {
            guard let lens = lenses[lensID] else {
                Issue.record("Missing lens \(lensID)")
                continue
            }
            let result = try await pipeline.debugBackgroundBokeh(
                rgb: rgb,
                cocPx: coc,
                width: width,
                height: height,
                lens: lens,
                aperture: nil,
                samples: 448,
                rlIterations: 4
            )
            #expect(result.specularCount == 2)
            #expect(result.output.count == width * height * 3)
            #expect(result.output.allSatisfy { $0.isFinite && $0 >= -1e-4 })

            let centerPatch = Self.normalizedLumaPatch(
                rgb: result.output,
                width: width,
                cx: centerPoint.x,
                cy: centerPoint.y,
                half: 16
            )
            let cornerPatch = Self.normalizedLumaPatch(
                rgb: result.output,
                width: width,
                cx: cornerPoint.x,
                cy: cornerPoint.y,
                half: 16
            )
            centerPatches[lensID] = centerPatch
            cornerPatches[lensID] = cornerPatch
            centerSpreads[lensID] = Self.channelRadiusSpread(
                rgb: result.output,
                width: width,
                cx: centerPoint.x,
                cy: centerPoint.y,
                half: 10
            )

            let centerSum = centerPatch.reduce(0, +)
            let cornerSum = cornerPatch.reduce(0, +)
            #expect(centerSum > 0.5)
            #expect(cornerSum > 0.5)
            // Corner field height (~0.60) + radial rotation visibly deform the bokeh disk.
            let centerCornerDiff = Self.l1Distance(centerPatch, cornerPatch)
            #expect(centerCornerDiff > 0.05)
            // Crisp specular ball: the splat peak stands clearly above a flat patch average.
            let peak = centerPatch.max() ?? 0.0
            let uniformPeak = 1.0 / Double(centerPatch.count)
            #expect(peak > uniformPeak * 1.15)
            // Total absolute luma deposited inside the ball patch is substantial.
            var patchLuma = 0.0
            for patchY in (centerPoint.y - 16)...(centerPoint.y + 16) {
                for patchX in (centerPoint.x - 16)...(centerPoint.x + 16) {
                    patchLuma += Self.luma(rgb: result.output, pixel: patchY * width + patchX)
                }
            }
            #expect(patchLuma > 1.0)
        }

        // Lens-to-lens corner bokeh signatures differ visibly.
        let ids = ["hc_50_f35", "batis_85_f18", "leica_q_28_f17"]
        for i in 0..<ids.count {
            for j in (i + 1)..<ids.count {
                guard let a = cornerPatches[ids[i]], let b = cornerPatches[ids[j]] else { continue }
                let difference = Self.l1Distance(a, b)
                #expect(difference > 0.10)
            }
        }
        // Longitudinal chromatic aberration produces distinct per-channel rim radii.
        let maxSpread = centerSpreads.values.max() ?? 0.0
        #expect(maxSpread > 0.006)
    }

    @Test("Stages 19-20 foreground see-through gather composites over the background")
    func foregroundSeeThroughComposite() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let lens = try Self.requireLens("batis_85_f18")
        let width = 64
        let height = 64

        var foreground = [Float](repeating: 0, count: width * height * 3)
        var alpha = [Float](repeating: 0, count: width * height)
        var background = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let dx = Double(x) - 31.5
                let dy = Double(y) - 31.5
                let r = (dx * dx + dy * dy).squareRoot()
                let a = min(max((11.0 - r) / 1.5 + 0.5, 0.0), 1.0)
                alpha[index] = Float(a)
                let fgIndex = index * 3
                foreground[fgIndex] = 0.85
                foreground[fgIndex + 1] = 0.42
                foreground[fgIndex + 2] = 0.10
                background[fgIndex] = 0.05
                background[fgIndex + 1] = 0.10
                background[fgIndex + 2] = 0.22
            }
        }
        let result = try await pipeline.debugForegroundComposite(
            foregroundRGB: foreground,
            alpha: alpha,
            backgroundRGB: background,
            width: width,
            height: height,
            lens: lens,
            aperture: nil,
            samples: 384,
            layerCocMagnitude: 30.0
        )
        #expect(result.composited.count == width * height * 3)
        #expect(result.gatheredAlpha.count == width * height)
        #expect(result.composited.allSatisfy { $0.isFinite && $0 >= -1e-4 })
        #expect(result.gatheredAlpha.allSatisfy { $0.isFinite && $0 >= -1e-4 && $0 <= 1.0 + 1e-3 })

        // Center sees substantial foreground coverage; outside the blur support the
        // background shows through completely.
        let centerIndex = 32 * width + 32
        let cornerIndex = 4 * width + 4
        #expect(result.gatheredAlpha[centerIndex] > 0.35)
        #expect(result.gatheredAlpha[cornerIndex] < 0.05)
        #expect(result.composited[centerIndex * 3] > result.composited[centerIndex * 3 + 2])
        // See-through bokeh halo: soft alpha spreads outside the original hard silhouette.
        let haloIndex = 32 * width + (32 + 12)
        #expect(result.gatheredAlpha[haloIndex] > 0.02)
        #expect(result.gatheredAlpha[haloIndex] < result.gatheredAlpha[centerIndex])
        // Background blue tint remains visible far from the foreground disk.
        #expect(result.composited[cornerIndex * 3 + 2] > result.composited[cornerIndex * 3])
    }

    // MARK: - 5. Stage 17

    @Test("Stage 17 MAP defringe recovers foreground color and soft alpha with zero halo overshoot")
    func mapDefringeRecovery() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let width = 64
        let height = 64
        let fgColor = (r: 1.15, g: 0.55, b: 0.08)
        let bgColor = (r: 0.04, g: 0.10, b: 0.30)
        let radius = 16.0
        let aaWidth = 2.0

        var obs = [Float](repeating: 0, count: width * height * 3)
        var background = [Float](repeating: 0, count: width * height * 3)
        var mask = [Float](repeating: 0, count: width * height)
        var trueAlpha = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let dx = Double(x) - 31.5
                let dy = Double(y) - 31.5
                let r = (dx * dx + dy * dy).squareRoot()
                let alpha = min(max((radius - r) / aaWidth + 0.5, 0.0), 1.0)
                trueAlpha[index] = alpha
                mask[index] = alpha > 0.5 ? 1.0 : 0.0
                let base = index * 3
                obs[base] = Float(alpha * fgColor.r + (1 - alpha) * bgColor.r)
                obs[base + 1] = Float(alpha * fgColor.g + (1 - alpha) * bgColor.g)
                obs[base + 2] = Float(alpha * fgColor.b + (1 - alpha) * bgColor.b)
                background[base] = Float(bgColor.r)
                background[base + 1] = Float(bgColor.g)
                background[base + 2] = Float(bgColor.b)
            }
        }

        let result = try await pipeline.debugMapDefringe(
            rgb: obs,
            background: background,
            mask: mask,
            width: width,
            height: height,
            bandRadius: 3,
            lambdaReg: 0.05
        )
        #expect(result.foreground.count == width * height * 3)
        #expect(result.alpha.count == width * height)
        #expect(result.foreground.allSatisfy { $0.isFinite })
        #expect(result.alpha.allSatisfy { $0.isFinite && $0 >= -1e-4 && $0 <= 1.0 + 1e-4 })

        // Compute the silhouette band (dilated mask minus eroded mask).
        func isMask(_ x: Int, _ y: Int) -> Bool {
            mask[y * width + x] > 0.5
        }
        func dilated(_ x: Int, _ y: Int) -> Bool {
            for dy in -3...3 {
                for dx in -3...3 {
                    let sx = min(max(x + dx, 0), width - 1)
                    let sy = min(max(y + dy, 0), height - 1)
                    if isMask(sx, sy) { return true }
                }
            }
            return false
        }
        func eroded(_ x: Int, _ y: Int) -> Bool {
            for dy in -3...3 {
                for dx in -3...3 {
                    let sx = min(max(x + dx, 0), width - 1)
                    let sy = min(max(y + dy, 0), height - 1)
                    if !isMask(sx, sy) { return false }
                }
            }
            return true
        }

        var bandCount = 0
        var alphaError = 0.0
        var foregroundError = 0.0
        var haloError = 0.0
        var maxForegroundDeviation = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let base = index * 3
                let recoveredAlpha = Double(result.alpha[index])
                for channel in 0..<3 {
                    let reference: Double
                    switch channel {
                    case 0: reference = fgColor.r
                    case 1: reference = fgColor.g
                    default: reference = fgColor.b
                    }
                    maxForegroundDeviation = max(
                        maxForegroundDeviation,
                        abs(Double(result.foreground[base + channel]) - reference)
                    )
                }
                if dilated(x, y) && !eroded(x, y) {
                    bandCount += 1
                    alphaError += abs(recoveredAlpha - trueAlpha[index])
                    foregroundError += abs(Double(result.foreground[base]) - fgColor.r)
                    foregroundError += abs(Double(result.foreground[base + 1]) - fgColor.g)
                    foregroundError += abs(Double(result.foreground[base + 2]) - fgColor.b)
                    let compositeR = recoveredAlpha * Double(result.foreground[base]) + (1 - recoveredAlpha) * bgColor.r
                    let compositeG = recoveredAlpha * Double(result.foreground[base + 1]) + (1 - recoveredAlpha) * bgColor.g
                    let compositeB = recoveredAlpha * Double(result.foreground[base + 2]) + (1 - recoveredAlpha) * bgColor.b
                    haloError += abs(compositeR - Double(obs[base]))
                    haloError += abs(compositeG - Double(obs[base + 1]))
                    haloError += abs(compositeB - Double(obs[base + 2]))
                }
            }
        }
        #expect(bandCount > 100)
        let alphaMAE = alphaError / Double(max(bandCount, 1))
        let foregroundMAE = foregroundError / Double(max(bandCount * 3, 1))
        let haloMAE = haloError / Double(max(bandCount * 3, 1))
        #expect(alphaMAE < 0.05)
        #expect(foregroundMAE < 0.05)
        #expect(haloMAE < 0.05)
        // Zero halo overshoot: every recovered foreground sample stays within the prior.
        #expect(maxForegroundDeviation < 0.06)
    }

    // MARK: - 6. Stages 21-23

    @Test("Stages 21-23 vignette, veiling glare and LUT warp are physically well-behaved")
    func lensFinishingStages() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = try Self.makeOpticalPipeline()
        let lens = try Self.requireLens("hc_50_f35")
        let width = 64
        let height = 48

        // --- Stage 21: cos^4 + aperture-coupled mechanical vignette + glass tint --
        let flat = [Float](repeating: 0.2, count: width * height * 3)
        let open = try await pipeline.debugFinishing(
            rgb: flat,
            width: width,
            height: height,
            lens: lens,
            aperture: nil,
            applyGlare: false,
            applyDistortion: false
        )
        let stopped = try await pipeline.debugFinishing(
            rgb: flat,
            width: width,
            height: height,
            lens: lens,
            aperture: 8.0,
            applyGlare: false,
            applyDistortion: false
        )
        #expect(open.allSatisfy { $0.isFinite && $0 > 0 })
        #expect(stopped.allSatisfy { $0.isFinite && $0 > 0 })

        func averageLuma(_ image: [Float], xs: [Int], ys: [Int]) -> Double {
            var sum = 0.0
            for y in ys {
                for x in xs {
                    sum += Self.luma(rgb: image, pixel: y * width + x)
                }
            }
            return sum / Double(xs.count * ys.count)
        }
        let centerPixels = [31, 32]
        let centerY = [23, 24]
        let cornerPixels = [0, 1, width - 2, width - 1]
        let cornerY = [0, 1, height - 2, height - 1]
        let centerOpen = averageLuma(open, xs: centerPixels, ys: centerY)
        let cornerOpen = averageLuma(open, xs: cornerPixels, ys: cornerY)
        let centerStopped = averageLuma(stopped, xs: centerPixels, ys: centerY)
        let cornerStopped = averageLuma(stopped, xs: cornerPixels, ys: cornerY)
        let openRatio = cornerOpen / centerOpen
        let stoppedRatio = cornerStopped / centerStopped
        #expect(openRatio < 0.55)
        #expect(stoppedRatio < 0.85)
        // Stopping down shrinks the mechanical iris clipping and eases vignetting.
        #expect(stoppedRatio > openRatio * 1.3)

        // Monotonic darkening from center toward the corner.
        var previousRatio = 1.0
        var monotonic = true
        for step in 1...6 {
            let t = Double(step) / 7.0
            let x = Int((31.5 + (Double(width - 1) - 31.5) * t).rounded())
            let y = Int((23.5 + (Double(height - 1) - 23.5) * t).rounded())
            let ratio = Self.luma(rgb: open, pixel: y * width + x) / centerOpen
            if ratio > previousRatio + 1e-3 { monotonic = false }
            previousRatio = ratio
        }
        #expect(monotonic)

        // Glass tint ratio at the optical center.
        let centerBase = (23 * width + 31) * 3
        let centerR = Double(open[centerBase])
        let centerG = Double(open[centerBase + 1])
        let centerB = Double(open[centerBase + 2])
        #expect(abs(centerR / centerG - 1.02) < 0.02)
        #expect(abs(centerB / centerG - 0.96) < 0.02)

        // --- Stage 22: angular veiling glare adds positive bloom -----------------
        let glareWidth = 192
        let glareHeight = 144
        var glareInput = [Float](repeating: 0, count: glareWidth * glareHeight * 3)
        for y in 0..<glareHeight {
            for x in 0..<glareWidth {
                let base = (y * glareWidth + x) * 3
                let inPatch = (x >= 94 && x < 98 && y >= 70 && y < 74)
                let value: Float = inPatch ? 6.0 : 0.002
                glareInput[base] = value
                glareInput[base + 1] = value * 0.9
                glareInput[base + 2] = value * 0.75
            }
        }
        let noGlare = try await pipeline.debugFinishing(
            rgb: glareInput,
            width: glareWidth,
            height: glareHeight,
            lens: lens,
            aperture: nil,
            applyGlare: false,
            applyDistortion: false
        )
        let withGlare = try await pipeline.debugFinishing(
            rgb: glareInput,
            width: glareWidth,
            height: glareHeight,
            lens: lens,
            aperture: nil,
            applyGlare: true,
            applyDistortion: false
        )
        #expect(withGlare.allSatisfy { $0.isFinite && $0 >= 0 })
        var darkBloom = 0.0
        var darkSamples = 0
        for y in 64..<72 {
            for x in 84..<92 {
                let index = y * glareWidth + x
                darkBloom += Self.luma(rgb: withGlare, pixel: index) - Self.luma(rgb: noGlare, pixel: index)
                darkSamples += 1
            }
        }
        darkBloom /= Double(max(darkSamples, 1))
        #expect(darkBloom > 1e-4)
        #expect(darkBloom < 1.0)

        // --- Stage 23: distortion LUT warp has zero black-border artifacts ------
        let q28 = try Self.requireLens("leica_q_28_f17")
        let distorted = try await pipeline.debugFinishing(
            rgb: flat,
            width: width,
            height: height,
            lens: q28,
            aperture: nil,
            applyGlare: false,
            applyDistortion: true
        )
        let unwarped = try await pipeline.debugFinishing(
            rgb: flat,
            width: width,
            height: height,
            lens: q28,
            aperture: nil,
            applyGlare: false,
            applyDistortion: false
        )
        #expect(distorted.allSatisfy { $0.isFinite && $0 >= 0 })
        let centerLuma = Self.luma(rgb: unwarped, pixel: 23 * width + 31)
        var minCorner = Double.greatestFiniteMagnitude
        for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)] {
            let value = Self.luma(rgb: distorted, pixel: y * width + x)
            minCorner = min(minCorner, value)
            // No black border: corner keeps a meaningful fraction of center radiance.
            #expect(value > centerLuma * 0.10)
        }
        #expect(minCorner > 0)

        // Pure DistortionLUTMath sanity for every lens + LUT generator caching.
        let lenses = Self.loadLenses()
        for lens in lenses.values {
            let k1 = Float(lens.finishing.distortionK1)
            let k2 = Float(lens.finishing.distortionK2)
            let lut = DistortionLUTMath.lutValues(width: width, height: height, k1: k1, k2: k2)
            #expect(lut.values.count == width * height * 2)
            #expect(lut.values.allSatisfy { $0.isFinite })
            if k1 + k2 < 0 {
                #expect(lut.cropScale < 1.0)
            } else {
                #expect(lut.cropScale == 1.0)
            }
            for index in 0..<(width * height) {
                let sx = lut.values[index * 2]
                let sy = lut.values[index * 2 + 1]
                #expect(sx >= 0 && sx <= Float(width - 1) + 1e-3)
                #expect(sy >= 0 && sy <= Float(height - 1) + 1e-3)
            }
        }

        let generator = DistortionLUTGenerator()
        let lutA = try await generator.lut(width: width, height: height, k1: -0.035, k2: 0.012)
        #expect(lutA.texture.pixelFormat == .rg32Float)
        #expect(lutA.texture.width == width)
        #expect(lutA.texture.height == height)
        #expect(lutA.cropScale < 1.0)
        let lutB = try await generator.lut(width: width, height: height, k1: -0.035, k2: 0.012)
        #expect(ObjectIdentifier(lutA.texture as AnyObject) == ObjectIdentifier(lutB.texture as AnyObject))
        let countAfterHit = await generator.cachedCount()
        #expect(countAfterHit == 1)
        _ = try await generator.lut(width: width, height: height, k1: 0.005, k2: -0.001)
        let countAfterMiss = await generator.cachedCount()
        #expect(countAfterMiss == 2)
        await generator.clearCache()
        let countAfterClear = await generator.cachedCount()
        #expect(countAfterClear == 0)
    }

    // MARK: - 7. End-to-end stages 1-23 & master coordinator

    @Test("End-to-end OpticalPipeline tiers and MasterRenderCoordinator modes are finite with full progress and EXIF")
    func endToEndOpticalPipelineAndMasterCoordinator() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = try Self.makeOpticalPipeline()
        let lens = try Self.requireLens("batis_85_f18")
        let width = 48
        let height = 36
        let scene = Self.syntheticScene(width: width, height: height)

        func verifyProgress(_ events: [OpticalStageProgress], label: String) {
            #expect(!events.isEmpty, "\(label): progress events present")
            #expect(events.first?.stage == 1, "\(label): starts at stage 1")
            #expect(events.last?.stage == 23, "\(label): ends at stage 23")
            let stages = Set(events.map(\.stage))
            #expect(stages == Set(1...23), "\(label): covers every stage 1...23")
            #expect(events.allSatisfy { $0.total == 23 && $0.stage >= 1 && $0.stage <= 23 && !$0.label.isEmpty })
        }

        func verifyDisplay(_ rgba: [Float], label: String) {
            #expect(rgba.count == width * height * 4, "\(label): RGBA readback size")
            var valid = true
            var mean = 0.0
            for index in 0..<(width * height) {
                for channel in 0..<3 {
                    let value = rgba[index * 4 + channel]
                    if !value.isFinite || value < -1e-3 || value > 1.0 + 1e-3 { valid = false }
                }
                if abs(rgba[index * 4 + 3] - 1.0) > 1e-2 { valid = false }
                mean += Double(rgba[index * 4] + rgba[index * 4 + 1] + rgba[index * 4 + 2]) / 3.0
            }
            #expect(valid, "\(label): display values are finite within [0, 1]")
            #expect(mean / Double(width * height) > 1e-4, "\(label): display is not blank")
        }

        // --- Interactive preview tier (64/48 samples, RL skipped) ---------------
        let interactiveRecorder = ProgressRecorder()
        let interactive = try await pipeline.render(
            request: OpticalRenderRequest(
                linearTexture: try Self.makeLinearTexture(rgb: scene.rgb, width: width, height: height),
                lens: lens,
                aperture: nil,
                manualFocusDistanceMeters: 1.5,
                qualityTier: .interactivePreview,
                produceDisplayOutput: true,
                depthMap: scene.depth
            ),
            progress: { interactiveRecorder.record($0) }
        )
        verifyProgress(interactiveRecorder.snapshot(), label: "interactive")
        #expect(interactive.width == width)
        #expect(interactive.height == height)
        #expect(interactive.backgroundSamples == 64)
        #expect(interactive.foregroundSamples == 48)
        #expect(interactive.rlIterations == 0)
        #expect(interactive.layerCount >= 1)
        #expect(interactive.depthSource == .avDepthData)
        let interactiveLinear = try await pipeline.readTextureRGBA(interactive.linearTexture)
        #expect(interactiveLinear.count == width * height * 4)
        #expect(interactiveLinear.allSatisfy { $0.isFinite && $0 >= -1e-3 })
        let interactiveDisplay = try await pipeline.readTextureRGBA(try #require(interactive.displayTexture))
        verifyDisplay(interactiveDisplay, label: "interactive")
        #expect(interactive.renderMilliseconds > 0)

        // --- Full cinema export tier (448/384 samples, 4 RL iterations) --------
        let fullRecorder = ProgressRecorder()
        let full = try await pipeline.render(
            request: OpticalRenderRequest(
                linearTexture: try Self.makeLinearTexture(rgb: scene.rgb, width: width, height: height),
                lens: lens,
                aperture: nil,
                manualFocusDistanceMeters: 1.5,
                qualityTier: .fullCinemaExport,
                produceDisplayOutput: true,
                depthMap: scene.depth
            ),
            progress: { fullRecorder.record($0) }
        )
        verifyProgress(fullRecorder.snapshot(), label: "full")
        #expect([256, 448].contains(full.backgroundSamples))
        #expect([192, 384].contains(full.foregroundSamples))
        #expect(full.rlIterations == 4)
        #expect(full.width == width && full.height == height)
        #expect(full.layerCount >= 1)
        let fullLinear = try await pipeline.readTextureRGBA(full.linearTexture)
        #expect(fullLinear.allSatisfy { $0.isFinite && $0 >= -1e-3 })
        let fullDisplay = try await pipeline.readTextureRGBA(try #require(full.displayTexture))
        verifyDisplay(fullDisplay, label: "full")

        // --- Depth estimator fallback path (no depth map, no native archive) ----
        let smallWidth = 32
        let smallHeight = 24
        let flatScene = [Float](repeating: 0.25, count: smallWidth * smallHeight * 3)
        let fallbackRecorder = ProgressRecorder()
        let fallbackResult = try await pipeline.render(
            request: OpticalRenderRequest(
                linearTexture: try Self.makeLinearTexture(rgb: flatScene, width: smallWidth, height: smallHeight),
                lens: lens,
                aperture: nil,
                manualFocusDistanceMeters: 1.5,
                qualityTier: .interactivePreview,
                produceDisplayOutput: true
            ),
            progress: { fallbackRecorder.record($0) }
        )
        #expect(fallbackResult.depthSource == .heuristicFallback)
        #expect(Set(fallbackRecorder.snapshot().map(\.stage)) == Set(1...23))
        #expect(fallbackResult.linearTexture.width == smallWidth)

        // --- MasterRenderCoordinator: .opticalOnly ------------------------------
        let stocks = FilmStockLoader.loadAll(from: .main)
        guard let stock = stocks.first else {
            throw CocoaError(.fileNoSuchFile)
        }
        let metadata = Self.syntheticMetadata(lens: lens)
        let coordinator = try MasterRenderCoordinator(opticalPipeline: pipeline)

        let opticalRecorder = ProgressRecorder()
        let opticalOnly = try await coordinator.renderLinear(
            linearRGB: scene.rgb,
            width: width,
            height: height,
            depthMap: scene.depth,
            metadata: metadata,
            request: RenderRequest(
                mode: .opticalOnly,
                stock: stock,
                lens: lens,
                aperture: nil,
                manualFocusDistanceMeters: 1.5,
                qualityTier: .interactivePreview
            ),
            progress: { opticalRecorder.record($0) }
        )
        verifyProgress(opticalRecorder.snapshot(), label: "opticalOnly")
        #expect(opticalOnly.mode == .opticalOnly)
        #expect(opticalOnly.pipelineTag == "Optical23")
        #expect(opticalOnly.depthSource == .avDepthData)
        #expect(opticalOnly.filmRender == nil)
        #expect(opticalOnly.encodedData != nil)
        let opticalDisplay = try await pipeline.readTextureRGBA(opticalOnly.displayTexture)
        verifyDisplay(opticalDisplay, label: "opticalOnly")
        if let data = opticalOnly.encodedData {
            let tag = try Self.decodedExifTag(from: data)
            #expect(tag?.pipeline == "Optical23")
            #expect(tag?.lensId == lens.id)
            #expect(tag?.filmStockId == stock.id)
        } else {
            Issue.record("opticalOnly produced no encoded data")
        }

        // --- MasterRenderCoordinator: .cinemaFull (full 23 stages + film) -------
        let cinemaRecorder = ProgressRecorder()
        let cinema = try await coordinator.renderLinear(
            linearRGB: scene.rgb,
            width: width,
            height: height,
            depthMap: scene.depth,
            metadata: metadata,
            request: RenderRequest(
                mode: .cinemaFull,
                stock: stock,
                lens: lens,
                aperture: nil,
                manualFocusDistanceMeters: 1.5,
                overrides: LabTimingOverrides(),
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true
            ),
            progress: { cinemaRecorder.record($0) }
        )
        verifyProgress(cinemaRecorder.snapshot(), label: "cinemaFull")
        #expect(cinema.mode == .cinemaFull)
        #expect(cinema.pipelineTag == "Optical23+FilmV2")
        #expect(cinema.depthSource == .avDepthData)
        #expect(cinema.filmRender != nil)
        #expect(cinema.optical != nil)
        #expect(cinema.width == width && cinema.height == height)
        #expect(cinema.encodedData != nil)
        #expect(cinema.opticalMilliseconds > 0)
        #expect(cinema.filmMilliseconds > 0)
        #expect(cinema.totalMilliseconds > 0)
        if let film = cinema.filmRender {
            #expect(film.displayRGB().count == width * height * 3)
            let display = film.displayRGB()
            #expect(display.allSatisfy { $0.isFinite && $0 >= -1e-3 && $0 <= 1.0 + 1e-3 })
            #expect(film.timing.analysisMilliseconds > 0)
            #expect(film.timing.totalMilliseconds > 0)
        }
        if let data = cinema.encodedData {
            let tag = try Self.decodedExifTag(from: data)
            #expect(tag?.pipeline == "Optical23+FilmV2")
            #expect(tag?.lensId == lens.id)
            #expect(tag?.filmStockId == stock.id)
            let comment = Self.exifUserComment(from: data) ?? ""
            #expect(comment.contains("\"pipeline\":\"Optical23+FilmV2\""))
        } else {
            Issue.record("cinemaFull produced no encoded data")
        }

        // --- MasterRenderCoordinator: .filmOnly (existing Stage 4 path intact) --
        let smallWidth2 = 24
        let smallHeight2 = 18
        let smallRGB = [Float](repeating: 0.22, count: smallWidth2 * smallHeight2 * 3)
        let filmOnly = try await coordinator.renderLinear(
            linearRGB: smallRGB,
            width: smallWidth2,
            height: smallHeight2,
            metadata: metadata,
            request: RenderRequest(
                mode: .filmOnly,
                stock: stock,
                lens: lens,
                qualityTier: .interactivePreview
            )
        )
        #expect(filmOnly.mode == .filmOnly)
        #expect(filmOnly.pipelineTag == "FilmV2")
        #expect(filmOnly.optical == nil)
        #expect(filmOnly.depthSource == nil)
        #expect(filmOnly.filmRender != nil)
        if let data = filmOnly.encodedData {
            let tag = try Self.decodedExifTag(from: data)
            #expect(tag?.pipeline == "FilmV2")
        }
        #expect(filmOnly.width == smallWidth2 && filmOnly.height == smallHeight2)
    }

    // MARK: - 8. Stage 9A.2 backlit doorway far-focus regression

    private struct BacklitDoorwayScene {
        let width: Int
        let height: Int
        let rgb: [Float]
        let depth: MetricDepthMap
        let controlDepth: MetricDepthMap
        let foregroundMask: [Bool]
        let backgroundMask: [Bool]
        let distanceToForeground: [Float]
        let windowCenterX: ClosedRange<Int>
        let windowCenterY: ClosedRange<Int>
        let sourceForegroundMaxRedMinusGreen: Double
    }

    /// Synthetic portrait backlit doorway: bright sunlit window at 7.0 m framed by dark wooden
    /// doorframe columns/bottom strip at 0.9 m, plus a dark walnut furniture island at 1.3 m.
    private static func backlitDoorwayScene(
        width: Int = 384,
        height: Int = 512
    ) -> BacklitDoorwayScene {
        let window = (r: 0.85, g: 0.85, b: 0.80)
        let wood = (r: 0.12, g: 0.08, b: 0.05)
        let furnitureWood = (r: 0.22, g: 0.10, b: 0.05)
        let aaWidth = 1.5
        let w = Double(width)
        let h = Double(height)
        let leftEdge = 0.12 * w
        let rightEdge = 0.88 * w
        let bottomEdge = 0.80 * h
        let furnitureX0 = 0.63 * w
        let furnitureX1 = 0.82 * w
        let furnitureY0 = 0.56 * h
        let furnitureY1 = 0.77 * h

        func coverage(x: Double, y: Double, x0: Double, x1: Double, y0: Double, y1: Double) -> Double {
            let distance = min(min(x - x0, x1 - x), min(y - y0, y1 - y))
            return min(max(distance / aaWidth + 0.5, 0.0), 1.0)
        }

        var rgb = [Float](repeating: 0, count: width * height * 3)
        var inverse = [Float](repeating: 0, count: width * height)
        var foreground = [Bool](repeating: false, count: width * height)
        var background = [Bool](repeating: false, count: width * height)
        var sourceMaxRedMinusGreen = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let px = Double(x) + 0.5
                let py = Double(y) + 0.5
                let leftFrame = coverage(x: px, y: py, x0: -aaWidth * 2, x1: leftEdge, y0: -aaWidth * 2, y1: h + aaWidth * 2)
                let rightFrame = coverage(x: px, y: py, x0: rightEdge, x1: w + aaWidth * 2, y0: -aaWidth * 2, y1: h + aaWidth * 2)
                let bottomFrame = coverage(x: px, y: py, x0: -aaWidth * 2, x1: w + aaWidth * 2, y0: bottomEdge, y1: h + aaWidth * 2)
                let frame = max(leftFrame, max(rightFrame, bottomFrame))
                let furniture = coverage(x: px, y: py, x0: furnitureX0, x1: furnitureX1, y0: furnitureY0, y1: furnitureY1)
                let r = (window.r * (1 - frame) + wood.r * frame) * (1 - furniture) + furnitureWood.r * furniture
                let g = (window.g * (1 - frame) + wood.g * frame) * (1 - furniture) + furnitureWood.g * furniture
                let b = (window.b * (1 - frame) + wood.b * frame) * (1 - furniture) + furnitureWood.b * furniture
                let index = y * width + x
                rgb[index * 3] = Float(r)
                rgb[index * 3 + 1] = Float(g)
                rgb[index * 3 + 2] = Float(b)
                let depthMeters = (7.0 * (1 - frame) + 0.9 * frame) * (1 - furniture) + 1.3 * furniture
                inverse[index] = Float(1.0 / max(depthMeters, 0.1))
                let isForeground = frame > 0.5 || furniture > 0.5
                foreground[index] = isForeground
                background[index] = frame < 0.01 && furniture < 0.01
                if isForeground {
                    sourceMaxRedMinusGreen = max(sourceMaxRedMinusGreen, r - g)
                }
            }
        }

        // Chamfer 3-4 distance transform: every pixel -> nearest foreground pixel (pixels).
        let diagonal: Float = 1.41421356
        var distance = [Float](repeating: 1_000_000, count: width * height)
        for index in 0..<(width * height) where foreground[index] {
            distance[index] = 0
        }
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                var d = distance[index]
                if x > 0 { d = min(d, distance[index - 1] + 1) }
                if y > 0 {
                    d = min(d, distance[index - width] + 1)
                    if x > 0 { d = min(d, distance[index - width - 1] + diagonal) }
                    if x + 1 < width { d = min(d, distance[index - width + 1] + diagonal) }
                }
                distance[index] = d
            }
        }
        for y in stride(from: height - 1, through: 0, by: -1) {
            for x in stride(from: width - 1, through: 0, by: -1) {
                let index = y * width + x
                var d = distance[index]
                if x + 1 < width { d = min(d, distance[index + 1] + 1) }
                if y + 1 < height {
                    d = min(d, distance[index + width] + 1)
                    if x + 1 < width { d = min(d, distance[index + width + 1] + diagonal) }
                    if x > 0 { d = min(d, distance[index + width - 1] + diagonal) }
                }
                distance[index] = d
            }
        }

        let depthMap = MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: (28.0 / 36.0) * w,
            source: .avDepthData
        )
        let controlDepth = MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: [Float](repeating: Float(1.0 / 7.0), count: width * height),
            focalLengthPx: (28.0 / 36.0) * w,
            source: .avDepthData
        )
        return BacklitDoorwayScene(
            width: width,
            height: height,
            rgb: rgb,
            depth: depthMap,
            controlDepth: controlDepth,
            foregroundMask: foreground,
            backgroundMask: background,
            distanceToForeground: distance,
            windowCenterX: Int(0.28 * w)...Int(0.60 * w),
            windowCenterY: Int(0.25 * h)...Int(0.50 * h),
            sourceForegroundMaxRedMinusGreen: sourceMaxRedMinusGreen
        )
    }

    @Test("Stage 9A.2 backlit doorway far-focus: Q 28 and HC 80 stay free of neon red/magenta synthesis and giant oval halos")
    func backlitDoorwayFarFocusRegression() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let pipeline = try Self.makeOpticalPipeline()
        let lenses = [try Self.requireLens("leica_q_28_f17"), try Self.requireLens("hc_80_f28")]
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let coordinator = try MasterRenderCoordinator(opticalPipeline: pipeline)
        let scene = Self.backlitDoorwayScene(width: 384, height: 512)
        let width = scene.width
        let height = scene.height
        let pixelCount = width * height
        let shortEdge = Double(min(width, height))
        let spreadLimit = 0.06 * shortEdge

        func luma(_ rgba: [Float], _ index: Int) -> Double {
            let base = index * 4
            return Double(rgba[base]) * 0.2126 + Double(rgba[base + 1]) * 0.7152 + Double(rgba[base + 2]) * 0.0722
        }

        for lens in lenses {
            for mode in [PipelineMode.opticalOnly, .cinemaFull] {
                let tag = "\(lens.id) \(mode.displayName)"
                let request = RenderRequest(
                    mode: mode,
                    stock: stock,
                    lens: lens,
                    manualFocusDistanceMeters: 6.0,
                    qualityTier: .interactivePreview,
                    applyGlare: true,
                    applyDistortion: true
                )
                let control = try await coordinator.renderLinear(
                    linearRGB: scene.rgb,
                    width: width,
                    height: height,
                    depthMap: scene.controlDepth,
                    metadata: nil,
                    request: request
                )
                // TEMP-DIAG: probe the worst foreground pixel inside the optical pipeline.
                if mode == .opticalOnly {
                    OpticalPipeline.debugProbePixel = lens.id == "leica_q_28_f17" ? (250, 299) : (253, 302)
                    OpticalPipeline.debugProbeLines = []
                }
                let master = try await coordinator.renderLinear(
                    linearRGB: scene.rgb,
                    width: width,
                    height: height,
                    depthMap: scene.depth,
                    metadata: nil,
                    request: request
                )
                let probeSummary = OpticalPipeline.debugProbeLines.joined(separator: " | ")
                OpticalPipeline.debugProbePixel = nil
                OpticalPipeline.debugProbeLines = []
                let optical = try #require(master.optical)
                let controlOptical = try #require(control.optical)
                #expect(optical.width == width && optical.height == height)
                #expect(optical.layerCount >= 1, "\(tag): far focus must exercise foreground layers")
                #expect(controlOptical.layerCount == 0, "\(tag): depth control must have no foreground layers")

                let opticalRGBA = try await pipeline.readTextureRGBA(optical.linearTexture)
                let controlRGBA = try await pipeline.readTextureRGBA(controlOptical.linearTexture)
                let finalRGBA = try await pipeline.readTextureRGBA(master.linearOutTexture)
                let displayRGBA = try await pipeline.readTextureRGBA(master.displayTexture)
                #expect(opticalRGBA.count == pixelCount * 4)
                #expect(controlRGBA.count == pixelCount * 4)
                #expect(finalRGBA.count == pixelCount * 4)
                #expect(displayRGBA.count == pixelCount * 4)

                // 1. Zero NaN / Inf anywhere in the optical, final linear, or display outputs.
                #expect(opticalRGBA.allSatisfy { $0.isFinite }, "\(tag): optical linear contains NaN/Inf")
                #expect(finalRGBA.allSatisfy { $0.isFinite }, "\(tag): final linear contains NaN/Inf")
                #expect(displayRGBA.allSatisfy { $0.isFinite }, "\(tag): display contains NaN/Inf")
                #expect(finalRGBA.allSatisfy { $0 >= -1e-3 }, "\(tag): final linear went negative")
                #expect(displayRGBA.allSatisfy { $0 >= -1e-3 && $0 <= 1.0 + 1e-3 }, "\(tag): display outside [0, 1]")

                // 2. No neon red / magenta synthesis on the optical stage output.
                let isOpticalOnly = mode == .opticalOnly
                let redMinusGreenLimit = isOpticalOnly
                    ? scene.sourceForegroundMaxRedMinusGreen + 0.06
                    : 0.24
                var maxForegroundRedMinusGreen = -Double.greatestFiniteMagnitude
                var worstFgIndex = -1
                var worstFgRGB = (r: 0.0, g: 0.0, b: 0.0)
                var magentaCount = 0
                var redCollapseCount = 0
                var displayMagentaCount = 0
                var globalLumaSum = 0.0
                var maxOpticalLuma = 0.0
                var transitionMaxLuma = 0.0
                var opticalLuma = [Double](repeating: 0, count: pixelCount)
                for index in 0..<pixelCount {
                    let base = index * 4
                    let r = Double(opticalRGBA[base])
                    let g = Double(opticalRGBA[base + 1])
                    let b = Double(opticalRGBA[base + 2])
                    let value = luma(opticalRGBA, index)
                    opticalLuma[index] = value
                    globalLumaSum += value
                    maxOpticalLuma = max(maxOpticalLuma, value)
                    if scene.foregroundMask[index] {
                        if r - g > maxForegroundRedMinusGreen {
                            maxForegroundRedMinusGreen = r - g
                            worstFgIndex = index
                            worstFgRGB = (r, g, b)
                        }
                    } else if !scene.backgroundMask[index] {
                        transitionMaxLuma = max(transitionMaxLuma, value)
                    }
                    if r > 0.45 && b > 0.35 && g < 0.15 { magentaCount += 1 }
                    if r > 0.35 && g < 0.02 && b < 0.02 { redCollapseCount += 1 }
                    let displayR = Double(displayRGBA[base])
                    let displayG = Double(displayRGBA[base + 1])
                    let displayB = Double(displayRGBA[base + 2])
                    if displayR > 0.65 && displayB > 0.55 && displayG < 0.22 { displayMagentaCount += 1 }
                }
                let worstSourceBase = worstFgIndex * 3
                let worstSourceR = worstFgIndex >= 0 ? Double(scene.rgb[worstSourceBase]) : 0
                let worstSourceG = worstFgIndex >= 0 ? Double(scene.rgb[worstSourceBase + 1]) : 0
                let worstSourceB = worstFgIndex >= 0 ? Double(scene.rgb[worstSourceBase + 2]) : 0
                #expect(
                    maxForegroundRedMinusGreen <= redMinusGreenLimit,
                    "\(tag): foreground red-minus-green chroma exploded to \(maxForegroundRedMinusGreen) (limit \(redMinusGreenLimit)); worst at (\(worstFgIndex % width),\(worstFgIndex / width)) out=(\(worstFgRGB.r),\(worstFgRGB.g),\(worstFgRGB.b)) src=(\(worstSourceR),\(worstSourceG),\(worstSourceB)); PROBE[\(probeSummary)]"
                )
                #expect(magentaCount == 0, "\(tag): synthesized neon magenta pixels: \(magentaCount)")
                #expect(redCollapseCount == 0, "\(tag): synthesized pure-red channel-collapse pixels: \(redCollapseCount)")
                #expect(displayMagentaCount == 0, "\(tag): neon magenta pixels in final display: \(displayMagentaCount)")

                // 3. No giant bright oval halo: brightness bounds + <= 6% foreground spread + isotropy.
                var windowLumaSum = 0.0
                var windowLumaCount = 0
                for y in scene.windowCenterY {
                    for x in scene.windowCenterX {
                        windowLumaSum += opticalLuma[y * width + x]
                        windowLumaCount += 1
                    }
                }
                let windowCenterMean = windowLumaSum / Double(max(windowLumaCount, 1))
                let globalMean = globalLumaSum / Double(pixelCount)
                let windowRange: ClosedRange<Double> = isOpticalOnly ? 0.55...1.0 : 0.30...0.80
                let globalRange: ClosedRange<Double> = isOpticalOnly ? 0.30...0.70 : 0.08...0.45
                let lumaCeiling: Double = isOpticalOnly ? 1.0 : 1.05
                #expect(windowRange.contains(windowCenterMean), "\(tag): window centre mean luma \(windowCenterMean) outside \(windowRange)")
                #expect(globalRange.contains(globalMean), "\(tag): global mean luma \(globalMean) outside \(globalRange)")
                #expect(maxOpticalLuma <= lumaCeiling, "\(tag): optical max luma \(maxOpticalLuma) exceeds physical ceiling")
                #expect(transitionMaxLuma <= lumaCeiling, "\(tag): doorframe transition max luma \(transitionMaxLuma) exceeds physical ceiling")

                var maxSpread = 0.0
                var horizontalEdgeSpread = 0.0
                var verticalEdgeSpread = 0.0
                var influencedBackgroundPixels = 0
                var worstX = -1
                var worstY = -1
                var worstDelta = 0.0
                var worstActual = 0.0
                var worstControl = 0.0
                for y in 0..<height {
                    for x in 0..<width {
                        let index = y * width + x
                        guard scene.backgroundMask[index] else { continue }
                        let controlValue = luma(controlRGBA, index)
                        let delta = abs(opticalLuma[index] - controlValue)
                        guard delta > 0.012 else { continue }
                        influencedBackgroundPixels += 1
                        let spread = Double(scene.distanceToForeground[index])
                        if spread > maxSpread {
                            maxSpread = spread
                            worstX = x
                            worstY = y
                            worstDelta = delta
                            worstActual = opticalLuma[index]
                            worstControl = controlValue
                        }
                        // Gradient direction of the distance field = direction toward nearest foreground.
                        let xLeft = max(x - 1, 0)
                        let xRight = min(x + 1, width - 1)
                        let yUp = max(y - 1, 0)
                        let yDown = min(y + 1, height - 1)
                        let gradX = abs(Double(scene.distanceToForeground[y * width + xRight] - scene.distanceToForeground[y * width + xLeft]))
                        let gradY = abs(Double(scene.distanceToForeground[yDown * width + x] - scene.distanceToForeground[yUp * width + x]))
                        if gradX > 1.8 * gradY {
                            horizontalEdgeSpread = max(horizontalEdgeSpread, spread)
                        } else if gradY > 1.8 * gradX {
                            verticalEdgeSpread = max(verticalEdgeSpread, spread)
                        }
                    }
                }
                #expect(influencedBackgroundPixels > 100, "\(tag): foreground blur influence was not detected in the window (count \(influencedBackgroundPixels))")
                #expect(
                    maxSpread <= spreadLimit,
                    "\(tag): foreground spread radius \(maxSpread) px exceeds 6% of short edge (\(spreadLimit)); worst at (\(worstX),\(worstY)) delta=\(worstDelta) actual=\(worstActual) control=\(worstControl) count=\(influencedBackgroundPixels) H=\(horizontalEdgeSpread) V=\(verticalEdgeSpread)"
                )
                #expect(
                    influencedBackgroundPixels < 26_000,
                    "\(tag): too many window pixels differ from the depth control: count=\(influencedBackgroundPixels) worst=(\(worstX),\(worstY)) delta=\(worstDelta) actual=\(worstActual) control=\(worstControl) H=\(horizontalEdgeSpread) V=\(verticalEdgeSpread)"
                )
                // The mid-window region is far from every silhouette: it must match the depth
                // control closely (a global offset here is a corrupted composite / halo).
                var centerMaxDelta = 0.0
                var centerActual = 0.0
                var centerControl = 0.0
                var centerX = 0
                var centerY = 0
                for y in scene.windowCenterY {
                    for x in scene.windowCenterX {
                        let index = y * width + x
                        let controlValue = luma(controlRGBA, index)
                        let delta = abs(opticalLuma[index] - controlValue)
                        if delta > centerMaxDelta {
                            centerMaxDelta = delta
                            centerActual = opticalLuma[index]
                            centerControl = controlValue
                            centerX = x
                            centerY = y
                        }
                    }
                }
                #expect(
                    centerMaxDelta <= 0.012,
                    "\(tag): window-centre differs from depth control by \(centerMaxDelta) at (\(centerX),\(centerY)) actual=\(centerActual) control=\(centerControl)"
                )
                #expect(horizontalEdgeSpread > 0 && verticalEdgeSpread > 0, "\(tag): missing X/Y foreground spread probes")
                #expect(horizontalEdgeSpread <= spreadLimit && verticalEdgeSpread <= spreadLimit,
                        "\(tag): X/Y foreground spread \(horizontalEdgeSpread)/\(verticalEdgeSpread) exceeds 6% limit")
                let largerSpread = max(horizontalEdgeSpread, verticalEdgeSpread)
                #expect(
                    abs(horizontalEdgeSpread - verticalEdgeSpread) <= max(2.5, 0.2 * largerSpread),
                    "\(tag): anisotropic X/Y foreground spread \(horizontalEdgeSpread) vs \(verticalEdgeSpread) (3:4 oval stretch)"
                )
            }
        }
    }

    @Test("Stage 9A.2 MAP defringe keeps backlit band colors inside the source/prior hull and preserves pure foreground interior")
    func mapDefringeBacklitColorBounds() async throws {
        let pipeline = try Self.makeOpticalPipeline()
        let width = 64
        let height = 64
        let centerX = Double(width) / 2.0
        let centerY = Double(height) / 2.0
        let maskRadius = 16.0
        let bg = (r: 0.85, g: 0.85, b: 0.80)
        let wood = (r: 0.12, g: 0.08, b: 0.05)
        // Warm rim-lit wood at the silhouette band (backlit doorway edge): no blue excess.
        let rimLit = (r: 0.55, g: 0.14, b: 0.06)
        var rgb = [Float](repeating: 0, count: width * height * 3)
        var background = [Float](repeating: 0, count: width * height * 3)
        var mask = [Float](repeating: 0, count: width * height)
        var definiteCore = [Bool](repeating: false, count: width * height)
        var bandInterior = [Bool](repeating: false, count: width * height)
        var source = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let dx = Double(x) + 0.5 - centerX
                let dy = Double(y) + 0.5 - centerY
                let radius = (dx * dx + dy * dy).squareRoot()
                background[index * 3] = Float(bg.r)
                background[index * 3 + 1] = Float(bg.g)
                background[index * 3 + 2] = Float(bg.b)
                let inside = radius <= maskRadius
                mask[index] = inside ? 1 : 0
                // Safe wood-grain core (Chebyshev distance to the silhouette >= 4) and a
                // 1.5 px inner rim strip that is guaranteed to sit inside the MAP band.
                definiteCore[index] = radius <= maskRadius - 5.0
                let isRimStrip = inside && radius > maskRadius - 1.5
                bandInterior[index] = isRimStrip
                // Wood-grain texture in the foreground so fHat differs from any single interior pixel.
                let grain = 0.72 + 0.56 * (((x / 3 + y / 3) % 2 == 0) ? 1.0 : 0.0)
                let color: (r: Double, g: Double, b: Double)
                if isRimStrip {
                    color = rimLit
                } else if inside {
                    color = (wood.r * grain, wood.g * grain, wood.b * grain)
                } else {
                    color = bg
                }
                rgb[index * 3] = Float(color.r)
                rgb[index * 3 + 1] = Float(color.g)
                rgb[index * 3 + 2] = Float(color.b)
                source[index * 3] = Float(color.r)
                source[index * 3 + 1] = Float(color.g)
                source[index * 3 + 2] = Float(color.b)
            }
        }
        let result = try await pipeline.debugMapDefringe(
            rgb: rgb,
            background: background,
            mask: mask,
            width: width,
            height: height,
            bandRadius: 3,
            lambdaReg: 0.05
        )
        #expect(result.foreground.count == width * height * 3)
        #expect(result.alpha.count == width * height)
        #expect(result.foreground.allSatisfy { $0.isFinite })
        #expect(result.alpha.allSatisfy { $0.isFinite && $0 >= -1e-4 && $0 <= 1.0 + 1e-4 })

        var coreCount = 0
        var bandCount = 0
        var redCollapseCount = 0
        var maxCoreDeviation = 0.0
        var minBandGreen = Double.greatestFiniteMagnitude
        var minBandBlue = Double.greatestFiniteMagnitude
        var maxBandRed = 0.0
        var maxAlphaError = 0.0
        for index in 0..<(width * height) {
            let base = index * 3
            let r = Double(result.foreground[base])
            let g = Double(result.foreground[base + 1])
            let b = Double(result.foreground[base + 2])
            if definiteCore[index] {
                coreCount += 1
                for channel in 0..<3 {
                    let reference = Double(source[base + channel])
                    maxCoreDeviation = max(maxCoreDeviation, abs(Double(result.foreground[base + channel]) - reference))
                }
            }
            if bandInterior[index], result.alpha[index] > 0.05, result.alpha[index] < 0.95 {
                bandCount += 1
                // Projection of the warm rim color onto (F_hat - B) is deterministic (~0.78).
                maxAlphaError = max(maxAlphaError, abs(Double(result.alpha[index]) - 0.7823))
                minBandGreen = min(minBandGreen, g)
                minBandBlue = min(minBandBlue, b)
                maxBandRed = max(maxBandRed, r)
                if r > 0.3 && g < 0.02 && b < 0.02 { redCollapseCount += 1 }
            }
        }
        #expect(coreCount > 200)
        #expect(bandCount > 60)
        // Pure foreground interior keeps the exact source linear color (no 0.65/0.35 prior blend).
        #expect(maxCoreDeviation < 5e-4, "definite foreground interior drifted from source: \(maxCoreDeviation)")
        #expect(redCollapseCount == 0, "MAP defringe collapsed G/B to zero while R stayed bright: \(redCollapseCount) pixels")
        #expect(maxAlphaError < 0.03, "band alpha projection drifted: \(maxAlphaError)")
        // Color-bounded unmixing: channels never collapse below the 0.85 * min(obs, F_hat) hull.
        #expect(minBandGreen >= 0.055, "band green collapsed below the color hull: \(minBandGreen)")
        #expect(minBandBlue >= 0.032, "band blue collapsed below the color hull: \(minBandBlue)")
        #expect(maxBandRed <= 1.15 * max(rimLit.r, 0.12 * 1.28) + 1e-3, "band red exploded above the color hull: \(maxBandRed)")
    }

    private static func makeLinearTexture(rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CocoaError(.featureUnsupported)
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CocoaError(.featureUnsupported)
        }
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4 * MemoryLayout<Float>.stride
                )
            }
        }
        return texture
    }
}
