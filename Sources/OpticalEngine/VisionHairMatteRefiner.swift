import CoreGraphics
import CoreVideo
import Foundation
import Metal
#if canImport(Vision)
import Vision
#endif

/// Continuous `[0, 1]` foreground alpha matte produced by Apple Vision for the Stage 13A
/// hair-sharp bokeh matte pass (compact proxy, resampled to the Depth Pro 2 depth resolution).
struct HairMatteMask: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Row-major alpha in `[0, 1]` (`width * height` samples).
    let alpha: [Float]

    var pixelCount: Int { max(width * height, 0) }

    /// Fraction of pixels inside the confident foreground (`alpha >= 0.5`).
    var coverage: Double {
        guard pixelCount > 0 else { return 0 }
        var covered = 0
        for value in alpha where value.isFinite && value >= 0.5 {
            covered += 1
        }
        return Double(covered) / Double(pixelCount)
    }
}

/// Result of one Stage 13A Vision hair matte refinement pass.
struct HairMatteRefineResult: Sendable, Equatable {
    /// Refined metric depth map at the original depth resolution (`nil` when bypassed).
    let depthMap: MetricDepthMap?
    let matte: HairMatteMask?
    let coverage: Double
    let bypassed: Bool
    let elapsedMilliseconds: Double
}

/// Errors raised by the compact depth-resolution hair matte fusion Metal pass.
enum HairMatteFusionError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case functionMissing(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed
    case encoderUnavailable
    case commandBufferFailed(String)
    case invalidInput(String)

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "Hair matte fusion pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a hair matte fusion texture."
        case .encoderUnavailable: "Metal could not create a hair matte fusion compute encoder."
        case .commandBufferFailed(let detail): "Hair matte fusion command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid hair matte fusion input: \(detail)"
        }
    }
}

/// Compact depth-resolution Metal pass (`hairMatteFusionKernel`). Operates on the coarse Depth
/// Pro 2 depth map grid (e.g. 768×512, <1.5 MB) — never allocates full-resolution 48 MP textures.
final class HairMatteDepthFusion: @unchecked Sendable {
    static let kernelName = "hairMatteFusionKernel"
    /// Lazily created shared fusion pass (avoids per-render pipeline/queue creation).
    static let shared: HairMatteDepthFusion? = try? HairMatteDepthFusion()

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library: MTLLibrary? = nil) throws {
        guard let device else {
            throw HairMatteFusionError.metalUnavailable
        }
        let metalLibrary: MTLLibrary
        if let library {
            metalLibrary = library
        } else if let defaultLibrary = device.makeDefaultLibrary() {
            metalLibrary = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            metalLibrary = bundleLibrary
        } else {
            throw HairMatteFusionError.libraryUnavailable
        }
        guard let function = metalLibrary.makeFunction(name: Self.kernelName) else {
            throw HairMatteFusionError.functionMissing(Self.kernelName)
        }
        do {
            self.pipeline = try device.makeComputePipelineState(function: function)
        } catch {
            throw HairMatteFusionError.pipelineCreationFailed("\(Self.kernelName): \(error.localizedDescription)")
        }
        guard let queue = device.makeCommandQueue() else {
            throw HairMatteFusionError.commandBufferFailed("Unable to create command queue.")
        }
        self.device = device
        self.commandQueue = queue
    }

    /// Fuses a resampled foreground alpha matte into metric depth at the depth-map resolution.
    func fuse(
        depthMeters: [Float],
        width: Int,
        height: Int,
        alpha: [Float],
        radius: Int = 3
    ) async throws -> [Float] {
        let count = width * height
        guard width > 0, height > 0, depthMeters.count >= count, alpha.count >= count else {
            throw HairMatteFusionError.invalidInput("Depth/matte dimensions do not match.")
        }
        let depthTexture = try makeSharedScalarTexture(
            values: Array(depthMeters.prefix(count)),
            width: width,
            height: height
        )
        let matteTexture = try makeSharedScalarTexture(
            values: Array(alpha.prefix(count)),
            width: width,
            height: height
        )
        let outputTexture = try makeSharedScalarTexture(
            values: [Float](repeating: 0, count: count),
            width: width,
            height: height
        )
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw HairMatteFusionError.commandBufferFailed("Unable to allocate command buffer.")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw HairMatteFusionError.encoderUnavailable
        }
        let uniforms = HairMatteFusionUniforms.make(width: width, height: height, radius: radius)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(depthTexture, index: 0)
        encoder.setTexture(matteTexture, index: 1)
        encoder.setBytes([uniforms], length: MemoryLayout<HairMatteFusionUniforms>.stride, index: 0)
        encoder.setTexture(outputTexture, index: 2)
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: max((width + groupWidth - 1) / groupWidth, 1),
            height: max((height + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
        encoder.endEncoding()
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: 10,
                label: "hairMatteFusion"
            )
        } catch {
            throw HairMatteFusionError.commandBufferFailed(error.localizedDescription)
        }
        return Self.readScalar(texture: outputTexture, width: width, height: height)
    }

    private func makeSharedScalarTexture(values: [Float], width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw HairMatteFusionError.textureAllocationFailed
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * MemoryLayout<Float>.stride
                )
            }
        }
        return texture
    }

    private static func readScalar(texture: MTLTexture, width: Int, height: Int) -> [Float] {
        var values = [Float](repeating: 0, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        values.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                texture.getBytes(
                    base,
                    bytesPerRow: width * MemoryLayout<Float>.stride,
                    from: region,
                    mipmapLevel: 0
                )
            }
        }
        return values
    }
}

/// Stage 13A native Vision hair-sharp bokeh matting.
///
/// Runs Apple Vision off the main actor on a compact proxy (≤ 1024 px long edge — production
/// callers pass the ≤ 768 px Depth Pro 2 probe so Vision RAM stays < 40 MB):
/// 1. `VNGeneratePersonInstanceMaskRequest` when a person is present;
/// 2. falls back cleanly to `VNGenerateForegroundInstanceMaskRequest` (iOS 17+).
/// The soft alpha matte is resampled directly to the compact Depth Pro 2 depth resolution and fused
/// with the Metal depth-edge pass. Empty / full-frame / invalid masks bypass with zero degradation.
enum VisionHairMatteRefiner {
    /// Minimum foreground coverage required to run fusion (0.2%).
    static let minimumCoverage: Double = 0.002
    /// Maximum coverage allowed — a full-frame mask carries no usable boundary and bypasses.
    static let maximumCoverage: Double = 0.98
    /// Maximum proxy long edge handed to Vision (RAM cap).
    static let maximumProxyLongEdge = 1024

    /// Validates that a matte contains a genuine foreground boundary (not empty / full-frame / NaN).
    static func isMaskValid(_ mask: HairMatteMask) -> Bool {
        guard mask.width > 0, mask.height > 0, mask.alpha.count >= mask.width * mask.height else {
            return false
        }
        var validCount = 0
        var covered = 0
        for value in mask.alpha.prefix(mask.width * mask.height) where value.isFinite {
            validCount += 1
            if value >= 0.5 {
                covered += 1
            }
        }
        guard validCount == mask.width * mask.height else { return false }
        let coverage = Double(covered) / Double(max(mask.pixelCount, 1))
        return coverage >= minimumCoverage && coverage <= maximumCoverage
    }

    /// Bilinear resample of a soft alpha matte to the Depth Pro 2 depth resolution.
    static func resampleAlpha(matte: HairMatteMask, targetWidth: Int, targetHeight: Int) -> [Float] {
        let tw = max(targetWidth, 1)
        let th = max(targetHeight, 1)
        guard matte.width > 0, matte.height > 0, matte.alpha.count >= matte.width * matte.height else {
            return [Float](repeating: 0, count: tw * th)
        }
        if matte.width == tw, matte.height == th {
            return Array(matte.alpha.prefix(tw * th))
        }
        var output = [Float](repeating: 0, count: tw * th)
        let scaleX = Double(matte.width) / Double(tw)
        let scaleY = Double(matte.height) / Double(th)
        for y in 0..<th {
            let sourceY = min(max((Double(y) + 0.5) * scaleY - 0.5, 0.0), Double(matte.height - 1))
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, matte.height - 1)
            let fy = Float(sourceY - Double(y0))
            for x in 0..<tw {
                let sourceX = min(max((Double(x) + 0.5) * scaleX - 0.5, 0.0), Double(matte.width - 1))
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, matte.width - 1)
                let fx = Float(sourceX - Double(x0))
                let top = matte.alpha[y0 * matte.width + x0] * (1 - fx)
                    + matte.alpha[y0 * matte.width + x1] * fx
                let bottom = matte.alpha[y1 * matte.width + x0] * (1 - fx)
                    + matte.alpha[y1 * matte.width + x1] * fx
                output[y * tw + x] = min(max(top * (1 - fy) + bottom * fy, 0), 1)
            }
        }
        return output
    }

    /// Runs Vision instance-mask segmentation on an upright linear RGB proxy (≤ 1024 px).
    /// Executed on the caller's non-MainActor executor (OpticalPipeline actor).
    static func segmentForegroundMask(
        rgbLinear: [Float],
        width: Int,
        height: Int
    ) -> HairMatteMask? {
        guard width > 0, height > 0, rgbLinear.count >= width * height * 3,
              max(width, height) <= maximumProxyLongEdge else {
            return nil
        }
        guard let cgImage = makeUprightSRGBImage(rgbLinear: rgbLinear, width: width, height: height) else {
            return nil
        }
        #if canImport(Vision)
        if #available(iOS 17.0, *) {
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            // 1. Prefer person instance mask when a person is present.
            let personRequest = VNGeneratePersonInstanceMaskRequest()
            if (try? handler.perform([personRequest])) != nil,
               let observation = personRequest.results?.first,
               !observation.allInstances.isEmpty,
               let buffer = try? observation.generateScaledMaskForImage(
                   forInstances: observation.allInstances,
                   from: handler
               ),
               let mask = readMask(buffer),
               isMaskValid(mask) {
                return mask
            }
            // 2. Clean fallback to foreground instance mask (iOS 17+).
            let foregroundRequest = VNGenerateForegroundInstanceMaskRequest()
            if (try? handler.perform([foregroundRequest])) != nil,
               let observation = foregroundRequest.results?.first,
               !observation.allInstances.isEmpty,
               let buffer = try? observation.generateScaledMaskForImage(
                   forInstances: observation.allInstances,
                   from: handler
               ),
               let mask = readMask(buffer),
               isMaskValid(mask) {
                return mask
            }
        }
        #endif
        return nil
    }

    /// End-to-end refine: Vision matte on the compact proxy ? resample to depth resolution ?
    /// compact Metal depth-edge fusion. Returns `depthMap` untouched when Vision finds no valid
    /// foreground / the matte is invalid (zero degradation to Depth Pro 2).
    static func refine(
        depthMap: MetricDepthMap,
        rgbLinear: [Float],
        rgbWidth: Int,
        rgbHeight: Int,
        fusion: HairMatteDepthFusion? = nil
    ) async -> HairMatteRefineResult {
        let started = ContinuousClock.now
        guard depthMap.width > 0, depthMap.height > 0,
              depthMap.inverseDepth.count >= depthMap.width * depthMap.height else {
            return HairMatteRefineResult(
                depthMap: nil,
                matte: nil,
                coverage: 0,
                bypassed: true,
                elapsedMilliseconds: elapsed(since: started)
            )
        }
        guard let mask = segmentForegroundMask(rgbLinear: rgbLinear, width: rgbWidth, height: rgbHeight) else {
            return HairMatteRefineResult(
                depthMap: nil,
                matte: nil,
                coverage: 0,
                bypassed: true,
                elapsedMilliseconds: elapsed(since: started)
            )
        }
        let width = depthMap.width
        let height = depthMap.height
        let count = width * height
        let alpha = resampleAlpha(matte: mask, targetWidth: width, targetHeight: height)
        var depthMeters = [Float](repeating: 4.0, count: count)
        for index in 0..<count {
            let inv = depthMap.inverseDepth[index]
            if inv.isFinite, inv > 1e-6 {
                depthMeters[index] = 1.0 / min(max(inv, 1e-4), 20.0)
            }
        }
        let metal: HairMatteDepthFusion?
        if let fusion {
            metal = fusion
        } else {
            metal = HairMatteDepthFusion.shared
        }
        guard let metal else {
            return HairMatteRefineResult(
                depthMap: nil,
                matte: mask,
                coverage: mask.coverage,
                bypassed: true,
                elapsedMilliseconds: elapsed(since: started)
            )
        }
        do {
            let fused = try await metal.fuse(
                depthMeters: depthMeters,
                width: width,
                height: height,
                alpha: alpha
            )
            guard fused.count == count, fused.allSatisfy({ $0.isFinite && $0 > 0 }) else {
                return HairMatteRefineResult(
                    depthMap: nil,
                    matte: mask,
                    coverage: mask.coverage,
                    bypassed: true,
                    elapsedMilliseconds: elapsed(since: started)
                )
            }
            var inverse = [Float](repeating: 0, count: count)
            for index in 0..<count {
                inverse[index] = Float(min(max(1.0 / Double(fused[index]), 1e-4), 20.0))
            }
            let refined = MetricDepthMap(
                width: width,
                height: height,
                inverseDepth: inverse,
                focalLengthPx: depthMap.focalLengthPx,
                source: depthMap.source,
                personMatte: depthMap.personMatte
            )
            return HairMatteRefineResult(
                depthMap: refined,
                matte: mask,
                coverage: mask.coverage,
                bypassed: false,
                elapsedMilliseconds: elapsed(since: started)
            )
        } catch {
            return HairMatteRefineResult(
                depthMap: nil,
                matte: mask,
                coverage: mask.coverage,
                bypassed: true,
                elapsedMilliseconds: elapsed(since: started)
            )
        }
    }

    /// Real-Metal fusion helper used by tests: validates the matte, resamples to the depth grid,
    /// runs `hairMatteFusionKernel`, and returns metric depth (or the original input on bypass).
    static func fuseDepthMetal(
        depthMeters: [Float],
        width: Int,
        height: Int,
        matte: HairMatteMask,
        device: MTLDevice? = nil
    ) async throws -> [Float] {
        guard width > 0, height > 0, depthMeters.count >= width * height else {
            throw HairMatteFusionError.invalidInput("Invalid depth dimensions.")
        }
        guard isMaskValid(matte) else {
            return Array(depthMeters.prefix(width * height))
        }
        guard let resolvedDevice = device ?? MTLCreateSystemDefaultDevice() else {
            throw HairMatteFusionError.metalUnavailable
        }
        let fusion = try HairMatteDepthFusion(device: resolvedDevice)
        let alpha = resampleAlpha(matte: matte, targetWidth: width, targetHeight: height)
        return try await fusion.fuse(
            depthMeters: Array(depthMeters.prefix(width * height)),
            width: width,
            height: height,
            alpha: alpha
        )
    }

    // MARK: - Vision helpers

    #if canImport(Vision)
    private static func readMask(_ buffer: CVPixelBuffer) -> HairMatteMask? {
        _ = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var values = [Float](repeating: 0, count: width * height)
        if format == kCVPixelFormatType_OneComponent32Float {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    let raw = row[x]
                    values[y * width + x] = raw.isFinite ? min(max(raw, 0), 1) : 0
                }
            }
        } else if format == kCVPixelFormatType_OneComponent16Half {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float16.self)
                for x in 0..<width {
                    let raw = Float(row[x])
                    values[y * width + x] = raw.isFinite ? min(max(raw, 0), 1) : 0
                }
            }
        } else {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    values[y * width + x] = Float(row[x]) / 255.0
                }
            }
        }
        return HairMatteMask(width: width, height: height, alpha: values)
    }
    #endif

    /// Builds an upright display-referred sRGB `CGImage` from linear RGB for Vision.
    private static func makeUprightSRGBImage(
        rgbLinear: [Float],
        width: Int,
        height: Int
    ) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 255, count: bytesPerRow * height)
        let count = width * height
        for index in 0..<count {
            let source = index * 3
            let r = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source])
            let g = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source + 1])
            let b = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source + 2])
            let target = index * 4
            bytes[target] = UInt8(clamping: Int((min(max(r, 0), 1) * 255).rounded()))
            bytes[target + 1] = UInt8(clamping: Int((min(max(g, 0), 1) * 255).rounded()))
            bytes[target + 2] = UInt8(clamping: Int((min(max(b, 0), 1) * 255).rounded()))
            bytes[target + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func elapsed(since start: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: ContinuousClock.now).components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
