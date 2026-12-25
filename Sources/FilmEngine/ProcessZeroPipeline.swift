import CoreGraphics
import Foundation
import Metal

/// Output bundle of one Process Zero render.
struct ProcessZeroRenderOutput: @unchecked Sendable {
    let width: Int
    let height: Int
    /// Developed scene-linear frame (`rgba16Float`).
    let linearTexture: MTLTexture
    /// Display-encoded sRGB (`rgba16Float`, finite `[0, 1]`).
    let displayTexture: MTLTexture
    let cgImage: CGImage
    /// Encoded 10-bit HEIF (JPEG fallback) with CineGlass EXIF, when metadata was provided.
    let encodedData: Data?
    /// Scene key and illuminant estimated from the linear probe.
    let stats: ProcessZeroSceneStats
    let whiteBalanceGains: SIMD3<Float>
    let exposureGain: Float
    let grainSeed: UInt32
    let renderMilliseconds: Double

    /// Display-encoded sRGB pixels in row-major RGB order (length = width × height × 3).
    func displayRGB() -> [Float] {
        FilmPipeline.readDisplayRGB(from: displayTexture) ?? []
    }

    /// Developed scene-linear pixels in row-major RGB order (sanitized to finite `[0, 1]`).
    func linearRGB() -> [Float] {
        FilmPipeline.readDisplayRGB(from: linearTexture) ?? []
    }
}

/// Non-`MainActor` Metal actor implementing **Process Zero** — the pure linear, CCD-like RAW
/// developer for Stage 9A:
///
/// `neutral RawDemosaic (zero boost / NR / sharpening / local tone map)` → compact GPU probe
/// (scene key + saturation-weighted illuminant only) → `processZeroDevelopKernel` (linear white
/// balance → scene-key normalization to mid-gray 0.18 → gentle toe → soft photographic shoulder) →
/// `processZeroExportKernel` (exact linear-to-sRGB OETF + honest luminance-weighted grain).
///
/// No multi-frame fusion, no Smart HDR, no denoising, no sharpening — purely optical-grade linear
/// light with a gentle photographic curve and authentic grain.
actor ProcessZeroPipeline {
    /// Lazily constructed shared pipeline (`nil` when Metal is unavailable, e.g. unsupported Simulator).
    static let shared: ProcessZeroPipeline? = try? ProcessZeroPipeline()

    static let probeKernelName = "processZeroProbeKernel"
    static let developKernelName = "processZeroDevelopKernel"
    static let exportKernelName = "processZeroExportKernel"
    /// Long-edge limit of the scene-statistics probe texture.
    static let probeMaxLongEdge = 192

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let probePipeline: MTLComputePipelineState
    private let developPipeline: MTLComputePipelineState
    private let exportPipeline: MTLComputePipelineState

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw FilmPipelineError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw FilmPipelineError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw FilmPipelineError.libraryUnavailable
        }
        let probeState = try Self.makePipelineState(library: library, device: device, name: Self.probeKernelName)
        let developState = try Self.makePipelineState(library: library, device: device, name: Self.developKernelName)
        let exportState = try Self.makePipelineState(library: library, device: device, name: Self.exportKernelName)
        self.device = device
        self.commandQueue = queue
        self.probePipeline = probeState
        self.developPipeline = developState
        self.exportPipeline = exportState
    }

    private static func makePipelineState(
        library: MTLLibrary,
        device: MTLDevice,
        name: String
    ) throws -> MTLComputePipelineState {
        guard let function = library.makeFunction(name: name) else {
            throw FilmPipelineError.functionMissing(name)
        }
        do {
            return try device.makeComputePipelineState(function: function)
        } catch {
            throw FilmPipelineError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
        }
    }

    // MARK: - Public entry points

    /// Full capture path: neutral RAW / HEIF demosaic → Process Zero develop → HEIF encode.
    func render(
        payload: CapturedFramePayload,
        grainSeed: UInt32 = ProcessZeroMath.defaultGrainSeed,
        grainEnabled: Bool = true
    ) async throws -> ProcessZeroRenderOutput {
        let clock = ContinuousClock()
        let start = clock.now
        let metalDevice = device
        let linearTexture: MTLTexture = try autoreleasepool {
            try RawDemosaic.makeLinearTexture(from: payload, device: metalDevice)
        }
        return try await render(
            linearTexture: linearTexture,
            metadata: payload.metadata,
            grainSeed: grainSeed,
            grainEnabled: grainEnabled,
            priorMilliseconds: Self.milliseconds(from: start, to: clock.now)
        )
    }

    /// Develops an already demosaiced linear scene-radiance texture.
    func render(
        linearTexture: sending MTLTexture,
        metadata: CaptureMetadata? = nil,
        grainSeed: UInt32 = ProcessZeroMath.defaultGrainSeed,
        grainEnabled: Bool = true,
        priorMilliseconds: Double = 0
    ) async throws -> ProcessZeroRenderOutput {
        let clock = ContinuousClock()
        let start = clock.now
        let width = linearTexture.width
        let height = linearTexture.height
        guard width > 0, height > 0 else {
            throw FilmPipelineError.invalidInput("Process Zero input texture has zero dimensions.")
        }

        // 1. Scene key + illuminant estimate from a compact GPU probe (no film timing involved).
        let stats = try await estimateSceneStats(from: linearTexture)
        let params = ProcessZeroMath.makeParams(
            stats: stats,
            width: width,
            height: height,
            grainSeed: grainSeed,
            grainAmplitude: ProcessZeroMath.defaultGrainAmplitude,
            grainEnabled: grainEnabled
        )

        // 2. Develop (scene-linear) + export (display-encoded sRGB + honest grain).
        let developed = try makeSharedTexture(width: width, height: height)
        let display = try makeSharedTexture(width: width, height: height)
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineError.commandBufferFailed("Unable to allocate a Process Zero command buffer.")
        }
        try encodeKernel(
            commandBuffer,
            pipeline: developPipeline,
            input: linearTexture,
            params: params,
            output: developed
        )
        try encodeKernel(
            commandBuffer,
            pipeline: exportPipeline,
            input: developed,
            params: params,
            output: display
        )
        try await commitAndWait(commandBuffer)

        guard let displayRGB = FilmPipeline.readDisplayRGB(from: display) else {
            throw FilmPipelineError.renderFailed("Unable to read back the Process Zero display texture.")
        }
        let cgImage: CGImage = try autoreleasepool {
            try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        }
        let encodedData: Data? = try autoreleasepool { () -> Data? in
            guard let metadata else { return nil }
            let tag = FilmExifTag(
                lensId: metadata.lensID,
                filmStockId: "process_zero",
                printStock: "Linear",
                printerLightsRGB: [25.0, 25.0, 25.0],
                pipeline: "ProcessZero"
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: width,
                height: height,
                metadata: metadata,
                filmTag: tag
            )
        }

        let elapsed = priorMilliseconds + Self.milliseconds(from: start, to: clock.now)
        return ProcessZeroRenderOutput(
            width: width,
            height: height,
            linearTexture: developed,
            displayTexture: display,
            cgImage: cgImage,
            encodedData: encodedData,
            stats: stats,
            whiteBalanceGains: SIMD3<Float>(
                params.whiteBalanceGains.x,
                params.whiteBalanceGains.y,
                params.whiteBalanceGains.z
            ),
            exposureGain: params.whiteBalanceGains.w,
            grainSeed: grainSeed,
            renderMilliseconds: elapsed
        )
    }

    /// Synthetic linear-RGB entry point for round-trip sanity tests.
    func renderLinear(
        linearRGB: [Float],
        width: Int,
        height: Int,
        metadata: CaptureMetadata? = nil,
        grainSeed: UInt32 = ProcessZeroMath.defaultGrainSeed,
        grainEnabled: Bool = false
    ) async throws -> ProcessZeroRenderOutput {
        guard width > 0, height > 0, linearRGB.count == width * height * 3 else {
            throw FilmPipelineError.invalidInput("Linear RGB buffer must be width * height * 3.")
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
            throw FilmPipelineError.textureAllocationFailed
        }
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = linearRGB[index * 3]
            rgba[index * 4 + 1] = linearRGB[index * 3 + 1]
            rgba[index * 4 + 2] = linearRGB[index * 3 + 2]
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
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
        return try await render(
            linearTexture: texture,
            metadata: metadata,
            grainSeed: grainSeed,
            grainEnabled: grainEnabled
        )
    }

    // MARK: - Scene stats probe

    private func estimateSceneStats(from texture: MTLTexture) async throws -> ProcessZeroSceneStats {
        let sourceWidth = texture.width
        let sourceHeight = texture.height
        let longEdge = max(sourceWidth, sourceHeight)
        let limit = max(Self.probeMaxLongEdge, 8)
        let scale = longEdge > limit ? Double(limit) / Double(max(longEdge, 1)) : 1.0
        let probeWidth = max(Int((Double(sourceWidth) * scale).rounded()), 8)
        let probeHeight = max(Int((Double(sourceHeight) * scale).rounded()), 8)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: probeWidth,
            height: probeHeight,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let probe = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineError.textureAllocationFailed
        }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineError.commandBufferFailed("Unable to allocate a Process Zero probe command buffer.")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(probePipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setTexture(probe, index: 1)
        dispatch2D(encoder, width: probeWidth, height: probeHeight)
        encoder.endEncoding()
        try await commitAndWait(commandBuffer)

        guard let probeRGBA = FilmPipeline.readFloatRGBA(probe) else {
            throw FilmPipelineError.renderFailed("Unable to read back the Process Zero scene probe.")
        }
        return ProcessZeroMath.sceneStats(fromProbeRGBA: probeRGBA)
    }

    // MARK: - Encoding helpers (no escaping closures / cross-actor texture handoff)

    private func encodeKernel(
        _ commandBuffer: MTLCommandBuffer,
        pipeline: MTLComputePipelineState,
        input: MTLTexture,
        params: ProcessZeroParams,
        output: MTLTexture
    ) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(input, index: 0)
        var copy = params
        withUnsafePointer(to: &copy) { pointer in
            encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<ProcessZeroParams>.stride, index: 0)
        }
        encoder.setTexture(output, index: 1)
        dispatch2D(encoder, width: output.width, height: output.height)
        encoder.endEncoding()
    }

    private func dispatch2D(_ encoder: MTLComputeCommandEncoder, width: Int, height: Int) {
        let groupWidth = 16
        let groupHeight = 16
        encoder.dispatchThreadgroups(
            MTLSize(
                width: max((width + groupWidth - 1) / groupWidth, 1),
                height: max((height + groupHeight - 1) / groupHeight, 1),
                depth: 1
            ),
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
    }

    private func makeSharedTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineError.textureAllocationFailed
        }
        return texture
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        if commandBuffer.status != .completed {
            throw FilmPipelineError.commandBufferFailed(
                commandBuffer.error?.localizedDescription ?? "Process Zero command buffer did not complete."
            )
        }
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
