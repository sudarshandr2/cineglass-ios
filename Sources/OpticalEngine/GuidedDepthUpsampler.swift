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
/// Stage 9D-Fix: the upsampler is a strictly convex Joint Bilateral Upsampler (JBU) evaluated in
/// **disparity (`1 / z`) space** with a foreground/background colour-affinity snap at steep depth
/// cliffs. `radius` is retained in the public options ABI for tests/callers; the JBU samples the
/// local 2×2 coarse texel neighbourhood and never overshoots its [min, max] disparity bounds.
struct GuidedDepthUpsampleOptions: Sendable, Equatable {
    /// Master toggle (`false` = plain bilinear disparity resample of the coarse depth map).
    var isEnabled: Bool
    /// Blend strength in `0...1` between bilinear disparity (`0`) and JBU (`1`).
    var strength: Double
    /// Legacy bound kept for API compatibility (`1...16`).
    static let maximumRadius = 16
    /// Legacy working-guide long edge (px); retained for geometry/test compatibility.
    static let defaultWorkingLongEdge = 1024

    /// Legacy spatial radius in working-guide pixels (`1...maximumRadius`).
    var radius: Int
    /// Legacy spatial sigma (retained for API compatibility).
    var sigmaSpatial: Double
    /// Guide range regularisation / colour-affinity sigma (tone-encoded RGB difference).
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

    /// `true` when the shader should run the edge-aware JBU path (enabled and non-zero strength).
    var isActive: Bool { isEnabled && strength > 1e-4 }

    /// Legacy regularisation value mirror (kept for API compatibility).
    var regularisationEpsilon: Float {
        let sigma = Float(sigmaRange)
        return max(0.02 * sigma * sigma, 1e-6)
    }
}

/// RGB-guided depth upsampler (pre-Stage 6) — strictly convex JBU in disparity space.
///
/// Real Metal compute kernels live in `GuidedDepthUpsampler.metal`:
/// * `guidedDepthPrepareCoarseKernel` samples tone-encoded RGB guide colours at every coarse
///   depth texel centre;
/// * `guidedDepthUpsampleKernel` performs a 2×2 tent joint-bilateral blend in `1/z` space with
///   colour-affinity weights and a winner-take-all cliff snap, clamped to the local coarse
///   disparity bounds. Because the result is a convex combination of local coarse disparities,
///   overshoot spikes, flying-pixel rings, and luminance texture copying are mathematically
///   impossible.
///
/// `@unchecked Sendable`: owns only immutable Metal pipeline objects; textures are passed in and
/// out on the caller's serial command queue.
final class GuidedDepthUpsampler: @unchecked Sendable {
    static let prepareCoarseKernelName = "guidedDepthPrepareCoarseKernel"
    static let upsampleKernelName = "guidedDepthUpsampleKernel"
    /// Hard pixel budget for the full-resolution evaluation pass (covers 6000×6000 and 48 MP).
    static let maximumFullResolutionPixels = 52_000_000
    /// Legacy working long-edge cap constant retained for tests/API compatibility.
    static let workingLongEdgeCap = GuidedDepthUpsampleOptions.defaultWorkingLongEdge

    let device: MTLDevice
    private let prepareCoarsePipeline: MTLComputePipelineState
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
        self.prepareCoarsePipeline = try makePipeline(Self.prepareCoarseKernelName)
        self.upsamplePipeline = try makePipeline(Self.upsampleKernelName)
        self.device = device
    }

    /// Encodes the disparity-space JBU into `commandBuffer`:
    /// 1. coarse guide tone colours from the full-resolution guide;
    /// 2. full-resolution 2×2 tent JBU in `1/z` space with colour-affinity cliff snap.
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
        personMatte: VisionPersonMatte? = nil,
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
        // Optional Vision person alpha matte (continuous [0, 1], depth-map resolution) biases the
        // cliff snap along the outer hairline perimeter so dark hair stays on the person plane.
        let hasMatte = personMatte.map { $0.width > 0 && $0.height > 0 && $0.alpha.count >= $0.width * $0.height } ?? false
        let matteWidth = hasMatte ? (personMatte?.width ?? 1) : 1
        let matteHeight = hasMatte ? (personMatte?.height ?? 1) : 1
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
            extra: SIMD4<Float>(
                Float(matteWidth),
                Float(matteHeight),
                hasMatte ? 1 : 0,
                0
            )
        )
        let coarseDepthTexture = try Self.makeSharedScalarTexture(
            device: device,
            values: coarseDepthMeters,
            width: coarseWidth,
            height: coarseHeight
        )
        let matteValues: [Float]
        if hasMatte, let matte = personMatte {
            matteValues = Array(matte.alpha.prefix(matteWidth * matteHeight))
        } else {
            matteValues = [0]
        }
        let matteTexture = try Self.makeSharedScalarTexture(
            device: device,
            values: matteValues,
            width: matteWidth,
            height: matteHeight
        )

        if options.isActive {
            let coarseGuide = try makePrivateCoarseGuideTexture(width: coarseWidth, height: coarseHeight)
            try encode2D(
                commandBuffer,
                pipeline: prepareCoarsePipeline,
                width: coarseWidth,
                height: coarseHeight
            ) { encoder in
                encoder.setTexture(guide, index: 0)
                encoder.setTexture(coarseGuide, index: 1)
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
                encoder.setTexture(coarseGuide, index: 2)
                encoder.setTexture(outputDepthMeters, index: 3)
                encoder.setTexture(matteTexture, index: 4)
                bindGuidedUniform(uniforms, to: encoder, index: 0)
            }
            return [coarseDepthTexture, coarseGuide, matteTexture]
        }

        // Disabled / zero strength: single full-resolution bilinear disparity baseline pass.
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
            encoder.setTexture(matteTexture, index: 4)
            bindGuidedUniform(uniforms, to: encoder, index: 0)
        }
        return [coarseDepthTexture, matteTexture]
    }

    /// Asynchronous convenience used by real-Metal unit tests: routes the command buffer through
    /// the shared hard-timeout + full status/error-checked `commitAndAwaitMetalCommandBuffer`.
    func upsample(
        guide: MTLTexture,
        coarseDepthMeters: [Float],
        coarseWidth: Int,
        coarseHeight: Int,
        outputDepthMeters: MTLTexture,
        options: GuidedDepthUpsampleOptions,
        personMatte: VisionPersonMatte? = nil,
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
            personMatte: personMatte,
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

    // MARK: - Working grid (legacy compatibility helper)

    /// Legacy working-guide resolution helper (long edge ≤ `workingLongEdgeCap`).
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

    private func makePrivateCoarseGuideTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: max(width, 1),
            height: max(height, 1),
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
