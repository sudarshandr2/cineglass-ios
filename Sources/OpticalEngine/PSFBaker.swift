import Foundation
import Metal

/// Errors raised by the Stage 7 dual-sign chromatic PSF baker.
enum PSFBakerError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case commandQueueUnavailable
    case functionMissing(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed
    case bufferAllocationFailed
    case encoderUnavailable
    case commandBufferFailed(String)
    case invalidAperture
    case readbackFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a command queue."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "PSF compute pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a PSF atlas texture."
        case .bufferAllocationFailed: "Metal could not allocate a PSF baking buffer."
        case .encoderUnavailable: "Metal could not create a compute/blit encoder."
        case .commandBufferFailed(let detail): "PSF command buffer failed: \(detail)"
        case .invalidAperture: "Aperture must be positive."
        case .readbackFailed: "Unable to read back the RGBA16Float PSF atlas."
        }
    }
}

/// Both baked dual-sign PSF atlases for one `(lens, aperture)` pair.
///
/// Each atlas is a `13 × 8` grid of `49 × 49` cells (`637 × 392` texels),
/// `rgba16Float`, with the top of every cell pointing radially outward.
struct PSFAtlasPair: @unchecked Sendable {
    let lensID: String
    let aperture: Double
    let apertureFactor: Float
    let frontAtlas: MTLTexture
    let rearAtlas: MTLTexture
    let width: Int
    let height: Int

    func atlas(for sign: PSFSign) -> MTLTexture {
        sign == .front ? frontAtlas : rearAtlas
    }
}

/// Physical constants shared by the Stage 7 baker (mirrors render_psf_chart.py).
enum PSFAtlasLayout {
    static let cols = 13
    static let rows = 8
    static let cellSize = 49
    static let width = cols * cellSize
    static let height = rows * cellSize
    static let fieldHeights: [Double] = [0.0, 0.30, 0.50, 0.70, 0.85, 0.97]
}

/// Kernel function names in `PSFBaker.metal`.
enum PSFKernelName {
    static let maxRadius = "psfMaxRadiusKernel"
    static let accumulate = "psfAccumulateKernel"
    static let normalize = "psfNormalizeAtlasKernel"
    static let pack = "psfPackAtlasKernel"
    static let energyCorrect = "psfEnergyCorrectKernel"

    static let all: [String] = [maxRadius, accumulate, normalize, pack, energyCorrect]
}

/// Non-`MainActor` Metal actor baking the two separate `13 × 8` `rgba16Float`
/// chromatic PSF atlases (Stage 7) with per-cell GPU energy normalization.
///
/// Bakes are cached by `(lens.id, quantizedAperture)` so scrubbing focus distance
/// or film settings never rebakes the PSF atlases.
actor PSFBaker {
    static let shared: PSFBaker? = try? PSFBaker()

    private struct CacheKey: Hashable {
        let lensID: String
        let apertureMilli: Int
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelines: [String: MTLComputePipelineState]
    private var cache: [CacheKey: PSFAtlasPair] = [:]

    // MARK: Init

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw PSFBakerError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw PSFBakerError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw PSFBakerError.libraryUnavailable
        }
        var compiled: [String: MTLComputePipelineState] = [:]
        for name in PSFKernelName.all {
            guard let function = library.makeFunction(name: name) else {
                throw PSFBakerError.functionMissing(name)
            }
            do {
                compiled[name] = try device.makeComputePipelineState(function: function)
            } catch {
                throw PSFBakerError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.device = device
        self.commandQueue = queue
        self.pipelines = compiled
    }

    // MARK: Cache keys

    /// Rounds aperture to 1/1000 stop for stable cache keys while scrubbing.
    nonisolated static func quantizedAperture(_ aperture: Double) -> Int {
        Int((max(aperture, 0.0) * 1000.0).rounded())
    }

    /// Stable textual cache key `(lens.id, quantizedAperture)`.
    nonisolated static func cacheKey(lens: LensProfile, aperture: Double? = nil) -> String {
        let effective = aperture ?? lens.physicalMinAperture
        return "\(lens.id):\(quantizedAperture(effective))"
    }

    /// Number of cached `(lens, aperture)` atlas pairs.
    func cachedAtlasCount() -> Int {
        cache.count
    }

    /// Drops every cached atlas pair.
    func clearCache() {
        cache.removeAll()
    }

    // MARK: Public API

    /// Returns (baking on first use) the dual-sign `13 × 8` PSF atlas pair for a lens/aperture.
    ///
    /// `aperture` is the active physical f-number (`nil` = lens's open stop).
    func bakeDualSignAtlases(
        for lens: LensProfile,
        aperture: Double? = nil
    ) async throws -> PSFAtlasPair {
        let effectiveAperture = aperture ?? lens.physicalMinAperture
        guard effectiveAperture.isFinite, effectiveAperture > 0 else {
            throw PSFBakerError.invalidAperture
        }
        let key = CacheKey(
            lensID: lens.id,
            apertureMilli: Self.quantizedAperture(effectiveAperture)
        )
        if let cached = cache[key] {
            return cached
        }
        // Stage 9B: route real patent glass to the 3D skew-ray baker (legacy 6 calibrated
        // profiles keep the Stage 5 analytic chromatic pupil baker bit-for-bit).
        if let prescription = lens.prescription, prescription.isValidForRayTracing,
           let patentBaker = PatentRayTracePSFBaker.shared {
            let baked = try await patentBaker.bake(for: lens, aperture: effectiveAperture)
            cache[key] = baked.pair
            return baked.pair
        }
        let apertureFactor = try Float(SignedCoCMath.apertureFactor(lens: lens, aperture: aperture))
        let frontBake = try await bakeAtlasTexture(
            lens: lens,
            sign: .front,
            apertureFactor: apertureFactor,
            cols: PSFAtlasLayout.cols,
            rows: PSFAtlasLayout.rows,
            fieldOverride: nil,
            rawWidth: PSFAtlasLayout.width,
            rawHeight: PSFAtlasLayout.height
        )
        let rearBake = try await bakeAtlasTexture(
            lens: lens,
            sign: .rear,
            apertureFactor: apertureFactor,
            cols: PSFAtlasLayout.cols,
            rows: PSFAtlasLayout.rows,
            fieldOverride: nil,
            rawWidth: PSFAtlasLayout.width,
            rawHeight: PSFAtlasLayout.height
        )
        let front = frontBake.finalTexture
        let rear = rearBake.finalTexture
        let pair = PSFAtlasPair(
            lensID: lens.id,
            aperture: effectiveAperture,
            apertureFactor: apertureFactor,
            frontAtlas: front,
            rearAtlas: rear,
            width: PSFAtlasLayout.width,
            height: PSFAtlasLayout.height
        )
        cache[key] = pair
        return pair
    }

    /// Bakes a single canonical `49 × 49` RGB kernel at an exact field height through
    /// the real GPU pipeline (used for parity tests against `golden_parity_v1.json`).
    ///
    /// Returns row-major RGB floats (`49 * 49 * 3`).
    func bakeCanonicalKernel(
        for lens: LensProfile,
        sign: PSFSign,
        fieldHeight: Double,
        aperture: Double? = nil
    ) async throws -> [Float] {
        let effectiveAperture = aperture ?? lens.physicalMinAperture
        guard effectiveAperture.isFinite, effectiveAperture > 0 else {
            throw PSFBakerError.invalidAperture
        }
        if lens.prescription != nil, let patentBaker = PatentRayTracePSFBaker.shared {
            return try await patentBaker.bakeCanonicalKernel(
                for: lens,
                sign: sign,
                fieldHeight: fieldHeight,
                aperture: effectiveAperture
            )
        }
        let apertureFactor = try Float(SignedCoCMath.apertureFactor(lens: lens, aperture: aperture))
        let baked = try await bakeAtlasTexture(
            lens: lens,
            sign: sign,
            apertureFactor: apertureFactor,
            cols: 1,
            rows: 1,
            fieldOverride: Float(min(max(fieldHeight, 0.0), 1.0)),
            rawWidth: PSFAtlasLayout.cellSize,
            rawHeight: PSFAtlasLayout.cellSize
        )
        guard let rgba = Self.readAtlasRGBA(from: baked.finalTexture) else {
            throw PSFBakerError.readbackFailed
        }
        var rgb = [Float]()
        rgb.reserveCapacity(PSFAtlasLayout.cellSize * PSFAtlasLayout.cellSize * 3)
        for index in 0..<(PSFAtlasLayout.cellSize * PSFAtlasLayout.cellSize) {
            rgb.append(rgba[index * 4])
            rgb.append(rgba[index * 4 + 1])
            rgb.append(rgba[index * 4 + 2])
        }
        return rgb
    }

    // MARK: GPU baking pipeline

    private func bakeAtlasTexture(
        lens: LensProfile,
        sign: PSFSign,
        apertureFactor: Float,
        cols: Int,
        rows: Int,
        fieldOverride: Float?,
        rawWidth: Int,
        rawHeight: Int
    ) async throws -> (rawTexture: MTLTexture, finalTexture: MTLTexture) {
        let cellSize = PSFAtlasLayout.cellSize
        let cellCount = cols * rows
        let pixelsPerCell = cellSize * cellSize
        let valueCount = cellCount * pixelsPerCell * 3
        let clip: Double
        switch sign {
        case .front: clip = lens.opticalPSF.frontBaffleClip
        case .rear: clip = lens.opticalPSF.rearBaffleClip
        }
        let uniforms = PSFBakerUniforms.make(
            lens: lens,
            sign: sign,
            apertureFactor: apertureFactor,
            clipStrength: Float(min(max(clip, 0.0), 1.0)),
            fieldOverride: fieldOverride,
            cellSize: cellSize,
            cols: cols,
            rows: rows
        )

        let maxRadiusBuffer = try makeEmptyBuffer(length: cellCount * MemoryLayout<Float>.stride)
        let accumBuffer = try makeEmptyBuffer(length: valueCount * MemoryLayout<UInt32>.stride)
        let normalizedBuffer = try makeEmptyBuffer(length: valueCount * MemoryLayout<Float>.stride)
        let rawTexture = try makeAtlasTexture(width: rawWidth, height: rawHeight)
        let finalTexture = try makeAtlasTexture(width: rawWidth, height: rawHeight)

        // --- Kernel 1: per-cell max active weight + strong max radius -----------
        try await runAtlasKernel(
            kernel: PSFKernelName.maxRadius,
            cellCount: cellCount,
            configure: { encoder in
                encoder.setBuffer(maxRadiusBuffer, offset: 0, index: 1)
                bindUniform(uniforms, to: encoder, index: 0)
            }
        )

        // --- Clear fixed-point accumulation bins --------------------------------
        let accumClearBuffer = try makeCommandBuffer()
        guard let blit = accumClearBuffer.makeBlitCommandEncoder() else {
            throw PSFBakerError.encoderUnavailable
        }
        blit.fill(buffer: accumBuffer, range: 0..<accumBuffer.length, value: 0)
        blit.endEncoding()
        try await commitAndWait(accumClearBuffer)

        // --- Kernel 2: atomic fixed-point bilinear pupil splat ------------------
        try await runAtlasKernel(
            kernel: PSFKernelName.accumulate,
            cellCount: cellCount,
            configure: { encoder in
                encoder.setBuffer(maxRadiusBuffer, offset: 0, index: 1)
                encoder.setBuffer(accumBuffer, offset: 0, index: 2)
                bindUniform(uniforms, to: encoder, index: 0)
            }
        )

        // --- Kernel 3: glow + per-channel normalization -------------------------
        try await runAtlasKernel(
            kernel: PSFKernelName.normalize,
            cellCount: cellCount,
            configure: { encoder in
                encoder.setBuffer(accumBuffer, offset: 0, index: 1)
                encoder.setBuffer(normalizedBuffer, offset: 0, index: 2)
                bindUniform(uniforms, to: encoder, index: 0)
            }
        )

        // --- Kernel 4: pack RGBA16Float raw atlas + alpha -----------------------
        try await runAtlasKernel(
            kernel: PSFKernelName.pack,
            cellCount: cellCount,
            configure: { encoder in
                encoder.setBuffer(normalizedBuffer, offset: 0, index: 1)
                encoder.setTexture(rawTexture, index: 0)
                bindUniform(uniforms, to: encoder, index: 0)
            }
        )

        // --- Kernel 5: post-quantization per-cell energy correction --------------
        try await runAtlasKernel(
            kernel: PSFKernelName.energyCorrect,
            cellCount: cellCount,
            configure: { encoder in
                encoder.setTexture(rawTexture, index: 0)
                encoder.setTexture(finalTexture, index: 1)
                bindUniform(uniforms, to: encoder, index: 0)
            }
        )

        return (rawTexture, finalTexture)
    }

    private func runAtlasKernel(
        kernel: String,
        cellCount: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) async throws {
        guard let state = pipelines[kernel] else {
            throw PSFBakerError.functionMissing(kernel)
        }
        let commandBuffer = try makeCommandBuffer()
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw PSFBakerError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        encoder.dispatchThreadgroups(
            MTLSize(width: max(cellCount, 1), height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
        )
        encoder.endEncoding()
        try await commitAndWait(commandBuffer)
    }

    // MARK: Resources

    private func makeAtlasTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PSFBakerError.textureAllocationFailed
        }
        return texture
    }

    private func makeEmptyBuffer(length: Int) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(
            length: max(length, 16),
            options: .storageModeShared
        ) else {
            throw PSFBakerError.bufferAllocationFailed
        }
        return buffer
    }

    private func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = commandQueue.makeCommandBuffer() else {
            throw PSFBakerError.commandBufferFailed("Unable to allocate a command buffer.")
        }
        return buffer
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        if commandBuffer.status != .completed {
            throw PSFBakerError.commandBufferFailed(
                commandBuffer.error?.localizedDescription ?? "GPU command buffer did not complete."
            )
        }
    }

    // MARK: Readback helpers (nonisolated for tests)

    /// Reads an `rgba16Float` atlas texture into interleaved RGBA floats (row-major).
    nonisolated static func readAtlasRGBA(from texture: MTLTexture) -> [Float]? {
        guard texture.pixelFormat == .rgba16Float else { return nil }
        let width = texture.width
        let height = texture.height
        var halfBits = [UInt16](repeating: 0, count: width * height * 4)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let ok: Bool = halfBits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(
                base,
                bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride,
                from: region,
                mipmapLevel: 0
            )
            return true
        }
        guard ok else { return nil }
        var output = [Float](repeating: 0, count: halfBits.count)
        for index in halfBits.indices {
            output[index] = Float(Float16(bitPattern: halfBits[index]))
        }
        return output
    }

    /// Reads an `rgba16Float` atlas texture into row-major RGB floats (`width*height*3`).
    nonisolated static func readAtlasRGB(from texture: MTLTexture) -> [Float]? {
        guard let rgba = readAtlasRGBA(from: texture) else { return nil }
        let pixelCount = texture.width * texture.height
        var rgb = [Float]()
        rgb.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            rgb.append(rgba[index * 4])
            rgb.append(rgba[index * 4 + 1])
            rgb.append(rgba[index * 4 + 2])
        }
        return rgb
    }
}

private func bindUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}
