import Foundation
import Metal

/// Errors raised by the RGB-guided depth upsampler.
enum GuidedDepthUpsamplerError: Error, LocalizedError, Sendable, Equatable {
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
        case .pipelineCreationFailed(let detail): "Guided depth upsampler pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a guided depth texture."
        case .encoderUnavailable: "Metal could not create a guided depth compute encoder."
        case .commandBufferFailed(let detail): "Guided depth command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid guided depth input: \(detail)"
        }
    }
}

/// Clean toggle + strength hook for the RGB-guided depth edge upsampler.
///
/// Stage 9B-Fix-3: the upsampler is a true He et al. Fast Guided Filter. `radius` is now the
/// separable box-filter radius in working-guide pixels (working long edge ≤ 1024 px), so the
/// default `10` spans ~8 coarse `576×768` depth texels and snaps blurry coarse boundaries onto
/// sharp RGB edges. `sigmaRange` scales the guide-variance regularisation `eps = 0.02 σ²`.
struct GuidedDepthUpsampleOptions: Sendable, Equatable {
    /// Master toggle (`false` = plain bilinear resample of the coarse depth map).
    var isEnabled: Bool
    /// Blend strength in `0...1` between bilinear (`0`) and guided (`1`).
    var strength: Double
    /// Largest supported separable box-filter radius in working-guide pixels. Kept bounded
    /// (`<= 16`, 33 taps per axis at ≤ 1024 px long edge) so the GPU dispatch stays a short,
    /// bounded pass instead of stalling the Metal watchdog.
    static let maximumRadius = 16
    /// Default working-guide long edge (px). Fits comfortably in ~45 MB of half/float working
    /// textures at the 6000 px export cap and spans many coarse Depth Pro 2 texels.
    static let defaultWorkingLongEdge = 1024

    /// Separable box-filter radius in working-guide pixels (`1...maximumRadius`).
    var radius: Int
    /// Legacy spatial sigma (retained for API compatibility; the Fast Guided Filter derives its
    /// spatial support from the box radius).
    var sigmaSpatial: Double
    /// Guide range regularisation scale (epsilon = `0.02 * sigmaRange²`).
    var sigmaRange: Double

    init(
        isEnabled: Bool = true,
        strength: Double = 1.0,
        radius: Int = 10,
        sigmaSpatial: Double = 1.0,
        sigmaRange: Double = 0.10
    ) {
        self.isEnabled = isEnabled
        let safeStrength = strength.isFinite ? strength : 1.0
        self.strength = min(max(safeStrength, 0.0), 1.0)
        self.radius = min(max(radius, 1), Self.maximumRadius)
        let safeSpatial = sigmaSpatial.isFinite && sigmaSpatial > 0 ? sigmaSpatial : 1.0
        self.sigmaSpatial = safeSpatial
        let safeRange = sigmaRange.isFinite && sigmaRange > 0 ? sigmaRange : 0.10
        self.sigmaRange = safeRange
    }

    /// `true` when the shader should run the edge-aware path (enabled and non-zero strength).
    var isActive: Bool { isEnabled && strength > 1e-4 }

    /// Guide-variance regularisation `eps = 0.02 σ²` (≈ 2e-4 at the default σ = 0.10).
    var regularisationEpsilon: Float {
        let sigma = Float(sigmaRange)
        return max(0.02 * sigma * sigma, 1e-6)
    }
}

/// RGB-guided depth upsampler (pre-Stage 6).
///
/// Refines a coarse Depth Pro 2 metric depth map against the full-resolution cropped RGB guide
/// before `OpticalPipeline` computes signed Circles of Confusion, removing bokeh edge bleeding
/// around thin stems, stray hair and high-contrast silhouettes. Real Metal compute kernels live
/// in `GuidedDepthUpsampler.metal`: a He et al. Fast Guided Filter at ≤ 1024 px working guide
/// resolution (separable box moments → linear `(a, b)` coefficients), followed by one lightweight
/// full-resolution pass that bilinearly upsamples `(a, b)` and evaluates
/// `depth_hi = clamp(a * luma_hi + b, minDepth, maxDepth)`.
///
/// `@unchecked Sendable`: owns only immutable Metal pipeline objects; textures are passed in and
/// out on the caller's serial command queue.
final class GuidedDepthUpsampler: @unchecked Sendable {
    static let prepareStatsKernelName = "guidedDepthPrepareStatsKernel"
    static let boxHorizontalKernelName = "guidedDepthBoxHKernel"
    static let boxVerticalKernelName = "guidedDepthBoxVKernel"
    static let coefficientsKernelName = "guidedDepthCoefficientsKernel"
    static let upsampleKernelName = "guidedDepthUpsampleKernel"
    /// Hard pixel budget for the full-resolution evaluation pass (covers 6000×6000). Larger
    /// targets are rejected before any GPU dispatch instead of stalling the watchdog.
    static let maximumFullResolutionPixels = 36_000_000
    /// Long edge (px) of the working guide/statistics grid used by the guided filter.
    static let workingLongEdgeCap = GuidedDepthUpsampleOptions.defaultWorkingLongEdge

    let device: MTLDevice
    private let prepareStatsPipeline: MTLComputePipelineState
    private let boxHorizontalPipeline: MTLComputePipelineState
    private let boxVerticalPipeline: MTLComputePipelineState
    private let coefficientsPipeline: MTLComputePipelineState
    private let upsamplePipeline: MTLComputePipelineState

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library: MTLLibrary? = nil) throws {
        guard let device else {
            throw GuidedDepthUpsamplerError.metalUnavailable
        }
        let metalLibrary: MTLLibrary
        if let library {
            metalLibrary = library
        } else if let defaultLibrary = device.makeDefaultLibrary() {
            metalLibrary = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            metalLibrary = bundleLibrary
        } else {
            throw GuidedDepthUpsamplerError.libraryUnavailable
        }
        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = metalLibrary.makeFunction(name: name) else {
                throw GuidedDepthUpsamplerError.functionMissing(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw GuidedDepthUpsamplerError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.prepareStatsPipeline = try makePipeline(Self.prepareStatsKernelName)
        self.boxHorizontalPipeline = try makePipeline(Self.boxHorizontalKernelName)
        self.boxVerticalPipeline = try makePipeline(Self.boxVerticalKernelName)
        self.coefficientsPipeline = try makePipeline(Self.coefficientsKernelName)
        self.upsamplePipeline = try makePipeline(Self.upsampleKernelName)
        self.device = device
    }

    /// Encodes the Fast Guided Filter into `commandBuffer`:
    /// 1. working-res stats `(I, p, I², Ip)` from the full-res RGB guide + coarse metric depth;
    /// 2. horizontal then vertical separable box mean;
    /// 3. linear coefficients `a = cov / (var + eps)`, `b = meanP - a * meanI`;
    /// 4. full-resolution `depth = clamp(a * luma_hi + b)` blended with the bilinear baseline.
    ///
    /// Returns the temporary textures that must stay alive until the command buffer completes.
    @discardableResult
    func encodeUpsample(
        guide: MTLTexture,
        coarseDepthMeters: [Float],
        coarseWidth: Int,
        coarseHeight: Int,
        outputDepthMeters: MTLTexture,
        options: GuidedDepthUpsampleOptions,
        commandBuffer: MTLCommandBuffer
    ) throws -> [MTLTexture] {
        let fullWidth = guide.width
        let fullHeight = guide.height
        guard fullWidth > 0, fullHeight > 0 else {
            throw GuidedDepthUpsamplerError.invalidInput("Guide texture has zero dimensions.")
        }
        let pixelProduct = fullWidth.multipliedReportingOverflow(by: fullHeight)
        guard !pixelProduct.overflow,
              pixelProduct.partialValue <= Self.maximumFullResolutionPixels else {
            throw GuidedDepthUpsamplerError.invalidInput(
                "Guided depth target \(fullWidth)×\(fullHeight) exceeds the \(Self.maximumFullResolutionPixels) px budget."
            )
        }
        guard guide.pixelFormat == .rgba16Float || guide.pixelFormat == .rgba32Float else {
            throw GuidedDepthUpsamplerError.invalidInput("Guide texture must be rgba16Float or rgba32Float.")
        }
        guard guide.usage.contains(.shaderRead) else {
            throw GuidedDepthUpsamplerError.invalidInput("Guide texture is missing the shaderRead usage flag.")
        }
        guard outputDepthMeters.usage.contains(.shaderWrite) else {
            throw GuidedDepthUpsamplerError.invalidInput("Output depth texture is missing the shaderWrite usage flag.")
        }
        guard outputDepthMeters.width == fullWidth, outputDepthMeters.height == fullHeight else {
            throw GuidedDepthUpsamplerError.invalidInput("Output depth dimensions must match the RGB guide.")
        }
        guard coarseWidth > 0, coarseHeight > 0, coarseDepthMeters.count >= coarseWidth * coarseHeight else {
            throw GuidedDepthUpsamplerError.invalidInput("Coarse depth map does not match its dimensions.")
        }

        let working = Self.workingDimensions(fullWidth: fullWidth, fullHeight: fullHeight)
        let radius = min(max(options.radius, 1), GuidedDepthUpsampleOptions.maximumRadius)
        let uniforms = GuidedDepthUniforms(
            image: SIMD4<UInt32>(
                UInt32(fullWidth),
                UInt32(fullHeight),
                UInt32(coarseWidth),
                UInt32(coarseHeight)
            ),
            params: SIMD4<UInt32>(
                UInt32(radius),
                options.isActive ? 1 : 0,
                UInt32(working.width),
                UInt32(working.height)
            ),
            options: SIMD4<Float>(
                options.regularisationEpsilon,
                Float(options.sigmaRange),
                Float(options.strength),
                0
            ),
            extra: .zero
        )
        let coarseDepthTexture = try Self.makeSharedScalarTexture(
            device: device,
            values: coarseDepthMeters,
            width: coarseWidth,
            height: coarseHeight
        )

        if options.isActive {
            // Working-resolution statistics at ≤ 1024 px long edge (~2.8 MP max, ~45 MB total).
            let statsRaw = try makePrivateStatTexture(width: working.width, height: working.height)
            let statsHorizontal = try makePrivateStatTexture(width: working.width, height: working.height)
            let statsMean = try makePrivateStatTexture(width: working.width, height: working.height)
            let coefficients = try makePrivateStatTexture(width: working.width, height: working.height)

            try encode2D(
                commandBuffer,
                pipeline: prepareStatsPipeline,
                width: working.width,
                height: working.height
            ) { encoder in
                encoder.setTexture(guide, index: 0)
                encoder.setTexture(coarseDepthTexture, index: 1)
                encoder.setTexture(statsRaw, index: 2)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            try encode2D(
                commandBuffer,
                pipeline: boxHorizontalPipeline,
                width: working.width,
                height: working.height
            ) { encoder in
                encoder.setTexture(statsRaw, index: 0)
                encoder.setTexture(statsHorizontal, index: 1)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            try encode2D(
                commandBuffer,
                pipeline: boxVerticalPipeline,
                width: working.width,
                height: working.height
            ) { encoder in
                encoder.setTexture(statsHorizontal, index: 0)
                encoder.setTexture(statsMean, index: 1)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            try encode2D(
                commandBuffer,
                pipeline: coefficientsPipeline,
                width: working.width,
                height: working.height
            ) { encoder in
                encoder.setTexture(statsMean, index: 0)
                encoder.setTexture(coefficients, index: 1)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            try encode2D(
                commandBuffer,
                pipeline: upsamplePipeline,
                width: fullWidth,
                height: fullHeight
            ) { encoder in
                encoder.setTexture(guide, index: 0)
                encoder.setTexture(coarseDepthTexture, index: 1)
                encoder.setTexture(coefficients, index: 2)
                encoder.setTexture(outputDepthMeters, index: 3)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            return [coarseDepthTexture, statsRaw, statsHorizontal, statsMean, coefficients]
        }

        // Disabled / zero strength: single full-resolution bilinear baseline pass.
        try encode2D(
            commandBuffer,
            pipeline: upsamplePipeline,
            width: fullWidth,
            height: fullHeight
        ) { encoder in
            encoder.setTexture(guide, index: 0)
            encoder.setTexture(coarseDepthTexture, index: 1)
            encoder.setTexture(coarseDepthTexture, index: 2)
            encoder.setTexture(outputDepthMeters, index: 3)
            bindGuidedUniform(uniforms, to: encoder, index: 0)
        }
        return [coarseDepthTexture]
    }

    /// Asynchronous convenience used by real-Metal unit tests: routes the command buffer through
    /// the shared hard-timeout + full status/error-checked `commitAndAwaitMetalCommandBuffer`
    /// (Stage 9B-Fix-3C: no GPU submission in this file blocks synchronously in
    /// `waitUntilCompleted()`, so a stalled guided pass always surfaces as a typed error).
    func upsample(
        guide: MTLTexture,
        coarseDepthMeters: [Float],
        coarseWidth: Int,
        coarseHeight: Int,
        outputDepthMeters: MTLTexture,
        options: GuidedDepthUpsampleOptions,
        commandQueue: MTLCommandQueue
    ) async throws {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw GuidedDepthUpsamplerError.commandBufferFailed("Unable to allocate a command buffer.")
        }
        let temporaries = try encodeUpsample(
            guide: guide,
            coarseDepthMeters: coarseDepthMeters,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: outputDepthMeters,
            options: options,
            commandBuffer: commandBuffer
        )
        defer { _ = temporaries }
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: OpticalPipeline.commandBufferTimeoutSeconds,
                label: "guidedDepth"
            )
        } catch let failure as MetalCommandBufferFailure {
            throw GuidedDepthUpsamplerError.commandBufferFailed(failure.localizedDescription)
        }
    }

    // MARK: - Working grid

    /// Working-guide resolution for the Fast Guided Filter (long edge ≤ `workingLongEdgeCap`).
    static func workingDimensions(fullWidth: Int, fullHeight: Int) -> (width: Int, height: Int) {
        let longEdge = max(fullWidth, fullHeight)
        guard longEdge > workingLongEdgeCap else {
            return (max(fullWidth, 1), max(fullHeight, 1))
        }
        let scale = Double(workingLongEdgeCap) / Double(longEdge)
        return (
            max(Int((Double(fullWidth) * scale).rounded()), 1),
            max(Int((Double(fullHeight) * scale).rounded()), 1)
        )
    }

    // MARK: - Texture helpers (also used by real-Metal tests)

    /// Private working texture for the 4-channel working-resolution guide statistics.
    private func makePrivateStatTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GuidedDepthUpsamplerError.textureAllocationFailed
        }
        return texture
    }

    static func makeSharedScalarTexture(
        device: MTLDevice,
        values: [Float],
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .r32Float
    ) throws -> MTLTexture {
        guard pixelFormat == .r32Float else {
            throw GuidedDepthUpsamplerError.invalidInput("Scalar texture requires r32Float.")
        }
        guard width > 0, height > 0, values.count == width * height else {
            throw GuidedDepthUpsamplerError.invalidInput("Scalar array does not match width × height.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GuidedDepthUpsamplerError.textureAllocationFailed
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * MemoryLayout<Float>.stride)
            }
        }
        return texture
    }

    static func makeSharedRGBATexture(
        device: MTLDevice,
        rgb: [Float]? = nil,
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .rgba32Float
    ) throws -> MTLTexture {
        guard width > 0, height > 0 else {
            throw GuidedDepthUpsamplerError.invalidInput("RGBA texture dimensions must be positive.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GuidedDepthUpsamplerError.textureAllocationFailed
        }
        guard let rgb else { return texture }
        guard rgb.count == width * height * 3 else {
            throw GuidedDepthUpsamplerError.invalidInput("RGB buffer must be width × height × 3.")
        }
        if pixelFormat == .rgba32Float {
            var rgba = [Float](repeating: 1.0, count: width * height * 4)
            for index in 0..<(width * height) {
                rgba[index * 4] = rgb[index * 3]
                rgba[index * 4 + 1] = rgb[index * 3 + 1]
                rgba[index * 4 + 2] = rgb[index * 3 + 2]
            }
            let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
            rgba.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride)
                }
            }
        } else if pixelFormat == .rgba16Float {
            var bits = [UInt16](repeating: 0, count: width * height * 4)
            for index in 0..<(width * height) {
                bits[index * 4] = Float16(rgb[index * 3]).bitPattern
                bits[index * 4 + 1] = Float16(rgb[index * 3 + 1]).bitPattern
                bits[index * 4 + 2] = Float16(rgb[index * 3 + 2]).bitPattern
                bits[index * 4 + 3] = Float16(1.0).bitPattern
            }
            let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
            bits.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride)
                }
            }
        } else {
            throw GuidedDepthUpsamplerError.invalidInput("Unsupported guide texture pixel format.")
        }
        return texture
    }

    /// Reads a shared `r32Float` depth texture back into row-major floats.
    static func readDepthMeters(from texture: MTLTexture) -> [Float]? {
        guard texture.pixelFormat == .r32Float else { return nil }
        let width = texture.width
        let height = texture.height
        var values = [Float](repeating: 0, count: width * height)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        let ok: Bool = values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: width * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
            return true
        }
        return ok ? values : nil
    }

    /// Reads a horizontal band of rows from a shared `r32Float` depth texture (bounded-memory
    /// test helper for 4000×6000 readbacks).
    static func readDepthMeters(
        from texture: MTLTexture,
        originY: Int,
        rowCount: Int
    ) -> [Float]? {
        guard texture.pixelFormat == .r32Float else { return nil }
        let width = texture.width
        let height = texture.height
        guard originY >= 0, rowCount > 0, originY + rowCount <= height else { return nil }
        var values = [Float](repeating: 0, count: width * rowCount)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: originY, z: 0),
            size: MTLSize(width: width, height: rowCount, depth: 1)
        )
        let ok: Bool = values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: width * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
            return true
        }
        return ok ? values : nil
    }

    private func encode2D(
        _ commandBuffer: MTLCommandBuffer,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw GuidedDepthUpsamplerError.encoderUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: max((width + groupWidth - 1) / groupWidth, 1),
            height: max((height + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(
            groups,
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
        encoder.endEncoding()
    }
}

private func bindGuidedUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}
