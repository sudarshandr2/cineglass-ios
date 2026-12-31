import Foundation
import Metal

/// Errors raised by the Stage 13A volumetric mist pass.
enum VolumetricMistError: Error, LocalizedError, Sendable, Equatable {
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
        case .pipelineCreationFailed(let detail): "Volumetric mist pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a volumetric mist texture."
        case .encoderUnavailable: "Metal could not create a volumetric mist compute encoder."
        case .commandBufferFailed(let detail): "Volumetric mist command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid volumetric mist input: \(detail)"
        }
    }
}

/// Pure Swift mirror of `volumetricMistKernel` (used by the neutral CPU path, tests, and exact
/// parity checks with the Metal shader).
enum VolumetricMistMath {
    static let minimumDensity: Float = 0.001
    static let extinctionCoefficient: Float = 0.32
    static let minimumTransmittance: Float = 0.08
    static let minimumAirlightLevel: Float = 0.06

    /// Scene-linear scatter tint: cool blue-gray at `-1`, neutral at `0`, golden haze at `+1`.
    static func airlightTint(warmth: Float) -> SIMD3<Float> {
        let w = warmth.isFinite ? min(max(warmth, -1), 1) : 0
        let cool = SIMD3<Float>(0.56, 0.69, 0.88)
        let neutral = SIMD3<Float>(0.78, 0.80, 0.83)
        let warm = SIMD3<Float>(1.00, 0.77, 0.49)
        if w >= 0 {
            return neutral + (warm - neutral) * w
        }
        return neutral + (cool - neutral) * (-w)
    }

    static func transmittance(depthMeters: Float, density: Float, startMeters: Float) -> Float {
        guard density > minimumDensity else { return 1.0 }
        let safeDensity = min(max(density.isFinite ? density : 0, 0), 1)
        let start = startMeters.isFinite ? max(startMeters, 0) : 2.0
        let depth = (depthMeters.isFinite && depthMeters > 0) ? depthMeters : start
        let beta = safeDensity * safeDensity * extinctionCoefficient
        let dist = max(depth - start, 0)
        let raw = exp(-beta * dist)
        return min(max(raw, minimumTransmittance), 1.0)
    }

    static func composite(
        inRGB: SIMD3<Float>,
        depthMeters: Float,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) -> SIMD3<Float> {
        guard density > minimumDensity else { return inRGB }
        let t = transmittance(depthMeters: depthMeters, density: density, startMeters: startMeters)
        if t >= 1.0 - 1e-7 {
            return inRGB
        }
        let safeIn = SIMD3Max(inRGB, .zero)
        let luma = max(0.2126 * safeIn.x + 0.7152 * safeIn.y + 0.0722 * safeIn.z, 0)
        let level = min(max(luma * 0.85 + minimumAirlightLevel, minimumAirlightLevel), 2.5)
        let airlight = airlightTint(warmth: warmth) * level
        var out = airlight * (1 - t) + safeIn * t
        out = SIMD3<Float>(max(out.x, 0), max(out.y, 0), max(out.z, 0))
        if !out.x.isFinite || !out.y.isFinite || !out.z.isFinite {
            return inRGB
        }
        return out
    }

    private static func SIMD3Max(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z))
    }

    /// CPU bilinear depth sample from a coarse inverse-depth map (mirrors the Metal sampler).
    static func sampleDepthMeters(
        from map: MetricDepthMap,
        normalizedX: Float,
        normalizedY: Float
    ) -> Float {
        guard map.width > 0, map.height > 0, map.inverseDepth.count >= map.width * map.height else {
            return 4.0
        }
        // Match the Metal kernel's pixel-center half-texel mapping:
        //   sx = (pixelCenterU * depthWidth) - 0.5, clamped to [0, depthWidth - 1].
        let x = min(max(min(max(normalizedX, 0), 1) * Float(map.width) - 0.5, 0), Float(max(map.width - 1, 0)))
        let y = min(max(min(max(normalizedY, 0), 1) * Float(map.height) - 0.5, 0), Float(max(map.height - 1, 0)))
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, map.width - 1)
        let y1 = min(y0 + 1, map.height - 1)
        let fx = x - Float(x0)
        let fy = y - Float(y0)
        func depth(_ ix: Int, _ iy: Int) -> Float {
            let inv = map.inverseDepth[iy * map.width + ix]
            guard inv.isFinite, inv > 1e-6 else { return 4.0 }
            return 1.0 / min(max(inv, 1e-4), 20.0)
        }
        let top = depth(x0, y0) * (1 - fx) + depth(x1, y0) * fx
        let bottom = depth(x0, y1) * (1 - fx) + depth(x1, y1) * fx
        return top * (1 - fy) + bottom * fy
    }

    /// CPU mirror applied to linear RGB pixels at the working resolution (used by the neutral path
    /// and tests). Returns a bit-identical copy when `density <= 0.001`.
    static func apply(
        rgb: [Float],
        width: Int,
        height: Int,
        depthMap: MetricDepthMap,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) -> [Float] {
        guard density > minimumDensity, width > 0, height > 0, rgb.count >= width * height * 3 else {
            return rgb
        }
        var output = rgb
        applyInPlace(
            rgb: &output,
            width: width,
            height: height,
            depthMap: depthMap,
            density: density,
            startMeters: startMeters,
            warmth: warmth
        )
        return output
    }

    /// In-place CPU mirror (avoids duplicating the full working-res RGB buffer at 48 MP).
    static func applyInPlace(
        rgb: inout [Float],
        width: Int,
        height: Int,
        depthMap: MetricDepthMap,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) {
        guard density > minimumDensity, width > 0, height > 0, rgb.count >= width * height * 3 else {
            return
        }
        for y in 0..<height {
            let v = (Float(y) + 0.5) / Float(height)
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)
                let depth = sampleDepthMeters(from: depthMap, normalizedX: u, normalizedY: v)
                let index = (y * width + x) * 3
                let inRGB = SIMD3<Float>(rgb[index], rgb[index + 1], rgb[index + 2])
                let out = composite(
                    inRGB: inRGB,
                    depthMeters: depth,
                    density: density,
                    startMeters: startMeters,
                    warmth: warmth
                )
                rgb[index] = out.x
                rgb[index + 1] = out.y
                rgb[index + 2] = out.z
            }
        }
    }
}

/// Real-Metal volumetric mist pass (`volumetricMistKernel`). Applies Beer-Lambert attenuation in
/// scene-linear space using the compact coarse Depth Pro 2 metric map (bilinearly sampled in the
/// shader) — never allocates a full-resolution depth texture. `density <= 0.001` returns the input
/// texture untouched (zero cost, zero change).
final class VolumetricMistPass: @unchecked Sendable {
    static let kernelName = "volumetricMistKernel"
    /// Lazily created shared pass (only compiled when volumetric mist is actually used).
    static let shared: VolumetricMistPass? = try? VolumetricMistPass()

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLComputePipelineState

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library: MTLLibrary? = nil) throws {
        guard let device else {
            throw VolumetricMistError.metalUnavailable
        }
        let metalLibrary: MTLLibrary
        if let library {
            metalLibrary = library
        } else if let defaultLibrary = device.makeDefaultLibrary() {
            metalLibrary = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            metalLibrary = bundleLibrary
        } else {
            throw VolumetricMistError.libraryUnavailable
        }
        guard let function = metalLibrary.makeFunction(name: Self.kernelName) else {
            throw VolumetricMistError.functionMissing(Self.kernelName)
        }
        do {
            self.pipeline = try device.makeComputePipelineState(function: function)
        } catch {
            throw VolumetricMistError.pipelineCreationFailed("\(Self.kernelName): \(error.localizedDescription)")
        }
        guard let queue = device.makeCommandQueue() else {
            throw VolumetricMistError.commandBufferFailed("Unable to create command queue.")
        }
        self.device = device
        self.commandQueue = queue
    }

    /// Applies mist to `inputTexture` using the compact coarse depth map. Returns `inputTexture`
    /// unchanged when `density <= 0.001`.
    func apply(
        to inputTexture: MTLTexture,
        depthMap: MetricDepthMap,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) async throws -> MTLTexture {
        guard density > VolumetricMistMath.minimumDensity else {
            return inputTexture
        }
        guard inputTexture.width > 0, inputTexture.height > 0 else {
            throw VolumetricMistError.invalidInput("Input texture has zero dimensions.")
        }
        let width = inputTexture.width
        let height = inputTexture.height
        let output = try makeTexture(
            width: width,
            height: height,
            pixelFormat: inputTexture.pixelFormat == .rgba32Float ? .rgba32Float : .rgba16Float,
            shared: false
        )
        let depthW = max(depthMap.width, 1)
        let depthH = max(depthMap.height, 1)
        let depthMeters: [Float]
        if depthMap.inverseDepth.count >= depthW * depthH {
            depthMeters = (0..<(depthW * depthH)).map { index in
                let inv = depthMap.inverseDepth[index]
                guard inv.isFinite, inv > 1e-6 else { return 4.0 }
                return 1.0 / min(max(inv, 1e-4), 20.0)
            }
        } else {
            depthMeters = [Float](repeating: 4.0, count: depthW * depthH)
        }
        let depthTexture = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: device,
            values: depthMeters,
            width: depthW,
            height: depthH
        )
        let uniforms = VolumetricMistUniforms.make(
            workingWidth: width,
            workingHeight: height,
            depthWidth: depthW,
            depthHeight: depthH,
            density: density,
            startMeters: startMeters,
            warmth: warmth
        )
        try await encode(
            inputTexture: inputTexture,
            depthTexture: depthTexture,
            outputTexture: output,
            uniforms: uniforms
        )
        return output
    }

    /// Real-Metal test helper: applies the shader to RGBA linear arrays at working resolution with
    /// a coarse depth array (depthWidth × depthHeight meters).
    func applyForTesting(
        rgb: [Float],
        width: Int,
        height: Int,
        depthMeters: [Float],
        depthWidth: Int,
        depthHeight: Int,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) async throws -> [Float] {
        guard width > 0, height > 0, rgb.count >= width * height * 3,
              depthWidth > 0, depthHeight > 0, depthMeters.count >= depthWidth * depthHeight else {
            throw VolumetricMistError.invalidInput("Mismatched mist test dimensions.")
        }
        let inputTexture = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let depthTexture = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: device,
            values: Array(depthMeters.prefix(depthWidth * depthHeight)),
            width: depthWidth,
            height: depthHeight
        )
        let output = try makeTexture(width: width, height: height, pixelFormat: .rgba32Float, shared: true)
        let uniforms = VolumetricMistUniforms.make(
            workingWidth: width,
            workingHeight: height,
            depthWidth: depthWidth,
            depthHeight: depthHeight,
            density: density,
            startMeters: startMeters,
            warmth: warmth
        )
        try await encode(
            inputTexture: inputTexture,
            depthTexture: depthTexture,
            outputTexture: output,
            uniforms: uniforms
        )
        var rgba = [Float](repeating: 0, count: width * height * 4)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba.withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress {
                output.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
            }
        }
        var outRGB = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            outRGB[index * 3] = rgba[index * 4]
            outRGB[index * 3 + 1] = rgba[index * 4 + 1]
            outRGB[index * 3 + 2] = rgba[index * 4 + 2]
        }
        return outRGB
    }

    // MARK: - Helpers

    private func encode(
        inputTexture: MTLTexture,
        depthTexture: MTLTexture,
        outputTexture: MTLTexture,
        uniforms: VolumetricMistUniforms
    ) async throws {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw VolumetricMistError.commandBufferFailed("Unable to allocate command buffer.")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw VolumetricMistError.encoderUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(inputTexture, index: 0)
        encoder.setTexture(depthTexture, index: 1)
        encoder.setBytes([uniforms], length: MemoryLayout<VolumetricMistUniforms>.stride, index: 0)
        encoder.setTexture(outputTexture, index: 2)
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: max((inputTexture.width + groupWidth - 1) / groupWidth, 1),
            height: max((inputTexture.height + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
        encoder.endEncoding()
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: 10,
                label: "volumetricMist"
            )
        } catch {
            throw VolumetricMistError.commandBufferFailed(error.localizedDescription)
        }
    }

    private func makeTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat,
        shared: Bool
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = shared ? .shared : .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw VolumetricMistError.textureAllocationFailed
        }
        return texture
    }

    private func makeSharedRGBATexture(rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        let texture = try makeTexture(width: width, height: height, pixelFormat: .rgba32Float, shared: true)
        var rgba = [Float](repeating: 1, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
            rgba[index * 4 + 3] = 1
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride)
            }
        }
        return texture
    }
}
