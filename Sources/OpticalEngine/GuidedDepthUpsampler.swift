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
struct GuidedDepthUpsampleOptions: Sendable, Equatable {
    /// Master toggle (`false` = plain bilinear resample of the coarse depth map).
    var isEnabled: Bool
    /// Blend strength in `0...1` between bilinear (`0`) and guided (`1`).
    var strength: Double
    /// Largest supported joint-bilateral search radius in coarse texels. Capped at 2 (25 taps per
    /// full-resolution pixel) so a 4500×3000–6000×4000 capture stays a short, bounded GPU dispatch
    /// instead of stalling the Metal watchdog (Stage 9B-Fix-2B).
    static let maximumRadius = 2

    /// Joint-bilateral search radius in coarse texels (`1...maximumRadius`).
    var radius: Int
    /// Spatial Gaussian sigma in coarse texels.
    var sigmaSpatial: Double
    /// Colour-range Gaussian sigma in tone-encoded RGB (`c / (1 + c)`).
    var sigmaRange: Double

    init(
        isEnabled: Bool = true,
        strength: Double = 1.0,
        radius: Int = 2,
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
}

/// RGB-guided depth upsampler (pre-Stage 6).
///
/// Refines a coarse Depth Pro 2 metric depth map against the full-resolution cropped RGB guide
/// before `OpticalPipeline` computes signed Circles of Confusion, removing bokeh edge bleeding
/// around thin stems, stray hair and high-contrast silhouettes. Real Metal compute kernels live
/// in `GuidedDepthUpsampler.metal` (`guidedDepthPrepareGuideKernel` + `guidedDepthUpsampleKernel`).
///
/// `@unchecked Sendable`: owns only immutable Metal pipeline objects; textures are passed in and
/// out on the caller's serial command queue.
final class GuidedDepthUpsampler: @unchecked Sendable {
    static let prepareGuideKernelName = "guidedDepthPrepareGuideKernel"
    static let upsampleKernelName = "guidedDepthUpsampleKernel"
    /// Hard pixel budget for the full-resolution joint-bilateral pass (covers 6000×6000). Larger
    /// targets are rejected before any GPU dispatch instead of stalling the watchdog.
    static let maximumFullResolutionPixels = 36_000_000

    let device: MTLDevice
    private let preparePipeline: MTLComputePipelineState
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
        guard let prepareFunction = metalLibrary.makeFunction(name: Self.prepareGuideKernelName) else {
            throw GuidedDepthUpsamplerError.functionMissing(Self.prepareGuideKernelName)
        }
        guard let upsampleFunction = metalLibrary.makeFunction(name: Self.upsampleKernelName) else {
            throw GuidedDepthUpsamplerError.functionMissing(Self.upsampleKernelName)
        }
        do {
            self.preparePipeline = try device.makeComputePipelineState(function: prepareFunction)
            self.upsamplePipeline = try device.makeComputePipelineState(function: upsampleFunction)
        } catch {
            throw GuidedDepthUpsamplerError.pipelineCreationFailed(error.localizedDescription)
        }
        self.device = device
    }

    /// Encodes the two-pass guided upsampler into `commandBuffer`:
    /// 1. full-resolution RGB guide → tone-encoded coarse guide (`coarseWidth × coarseHeight`);
    /// 2. joint-bilateral coarse depth → full-resolution metric depth (`outputDepthMeters`).
    ///
    /// Returns the temporary coarse textures that must stay alive until the command buffer
    /// completes (Metal retains resources, but keeping the array is a zero-cost explicit guard).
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
        let coarseDepthTexture = try Self.makeSharedScalarTexture(
            device: device,
            values: coarseDepthMeters,
            width: coarseWidth,
            height: coarseHeight
        )
        let coarseGuideTexture = try Self.makeSharedRGBATexture(
            device: device,
            width: coarseWidth,
            height: coarseHeight
        )
        let uniforms = GuidedDepthUniforms.make(
            fullWidth: fullWidth,
            fullHeight: fullHeight,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            radius: min(max(options.radius, 1), GuidedDepthUpsampleOptions.maximumRadius),
            enabled: options.isActive,
            sigmaSpatial: Float(options.sigmaSpatial),
            sigmaRange: Float(options.sigmaRange),
            strength: Float(options.strength)
        )
        let temporaryTextures = [coarseDepthTexture, coarseGuideTexture]

        // --- Pass 1: full-res RGB guide → encoded coarse guide --------------------
        if options.isActive {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw GuidedDepthUpsamplerError.encoderUnavailable
            }
            encoder.setComputePipelineState(preparePipeline)
            encoder.setTexture(guide, index: 0)
            encoder.setTexture(coarseGuideTexture, index: 1)
            bindGuidedUniform(uniforms, to: encoder, index: 0)
            encode2D(encoder, pipeline: preparePipeline, width: coarseWidth, height: coarseHeight)
            encoder.endEncoding()
        }

        // --- Pass 2: joint-bilateral coarse depth → full-res metric depth ---------
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw GuidedDepthUpsamplerError.encoderUnavailable
        }
        encoder.setComputePipelineState(upsamplePipeline)
        encoder.setTexture(guide, index: 0)
        encoder.setTexture(coarseGuideTexture, index: 1)
        encoder.setTexture(coarseDepthTexture, index: 2)
        encoder.setTexture(outputDepthMeters, index: 3)
        bindGuidedUniform(uniforms, to: encoder, index: 0)
        encode2D(encoder, pipeline: upsamplePipeline, width: fullWidth, height: fullHeight)
        encoder.endEncoding()
        return temporaryTextures
    }

    /// Synchronous convenience used by real-Metal unit tests (waits on the command buffer on the
    /// caller's queue without crossing actor isolation).
    func upsampleSync(
        guide: MTLTexture,
        coarseDepthMeters: [Float],
        coarseWidth: Int,
        coarseHeight: Int,
        outputDepthMeters: MTLTexture,
        options: GuidedDepthUpsampleOptions,
        commandQueue: MTLCommandQueue
    ) throws {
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
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        _ = temporaries
        if commandBuffer.status == .error || commandBuffer.error != nil {
            throw GuidedDepthUpsamplerError.commandBufferFailed(
                commandBuffer.error?.localizedDescription ?? "Guided depth command buffer reported a GPU error."
            )
        }
        if commandBuffer.status != .completed {
            throw GuidedDepthUpsamplerError.commandBufferFailed(
                commandBuffer.error?.localizedDescription ?? "Guided depth command buffer did not complete."
            )
        }
    }

    // MARK: - Texture helpers (also used by real-Metal tests)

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

    private func encode2D(
        _ encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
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
    }
}

private func bindGuidedUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}
