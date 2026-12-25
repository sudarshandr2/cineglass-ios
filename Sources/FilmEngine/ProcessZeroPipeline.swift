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
    let analysis: LightAnalysisResult
    let whiteBalanceGains: SIMD3<Float>
    let exposureGain: Float
    let grainSeed: UInt32
    let renderMilliseconds: Double

    /// Display-encoded sRGB pixels in row-major RGB order (length = width × height × 3).
    func displayRGB() -> [Float] {
        FilmPipeline.readDisplayRGB(from: displayTexture) ?? []
    }

    /// Developed scene-linear pixels in row-major RGB order.
    func linearRGB() -> [Float] {
        FilmPipeline.readDisplayRGB(from: linearTexture) ?? []
    }
}

/// Non-`MainActor` Metal actor implementing **Process Zero** — the pure linear, CCD-like RAW
/// developer for Stage 9A:
///
/// `neutral RawDemosaic (zero boost / NR / sharpening / local tone map)` → `LightAnalyzer`
/// (scene key + illuminant only) → `processZeroDevelopKernel` (linear white balance → scene-key
/// normalization to mid-gray 0.18 → gentle toe → soft photographic shoulder) →
/// `processZeroExportKernel` (exact linear-to-sRGB OETF + honest luminance-weighted grain).
///
/// No multi-frame fusion, no Smart HDR, no denoising, no sharpening — purely optical-grade linear
/// light with a gentle photographic curve and authentic grain.
actor ProcessZeroPipeline {
    /// Lazily constructed shared pipeline (`nil` when Metal is unavailable, e.g. unsupported Simulator).
    static let shared: ProcessZeroPipeline? = try? ProcessZeroPipeline()

    static let developKernelName = "processZeroDevelopKernel"
    static let exportKernelName = "processZeroExportKernel"

    /// Zone table passed to `FilmPipeline.analyzeLight` (only `logAverageKey` and `illuminantRGB`
    /// are consumed by Process Zero — no film timing or printer lights are involved).
    static let neutralTiming = FilmStockProfile.Timing(
        zoneBoundariesStops: [-4.0, -2.0, -0.7, 0.7, 2.2, 4.0],
        zoneCentersStops: [-5.0, -3.0, -1.35, 0.0, 1.45, 3.1, 5.0],
        keyTargetStops: 0.0,
        keyWeight: 0.5,
        specularBoostStops: 0.5,
        highKeyPullStops: 0.25,
        printerLightTrimGain: 3.5,
        printContrast: 1.0,
        printSaturation: 1.0
    )

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let developPipeline: MTLComputePipelineState
    private let exportPipeline: MTLComputePipelineState
    private let lightPipeline: FilmPipeline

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
        guard let developFunction = library.makeFunction(name: Self.developKernelName) else {
            throw FilmPipelineError.functionMissing(Self.developKernelName)
        }
        guard let exportFunction = library.makeFunction(name: Self.exportKernelName) else {
            throw FilmPipelineError.functionMissing(Self.exportKernelName)
        }
        let developState: MTLComputePipelineState
        let exportState: MTLComputePipelineState
        do {
            developState = try device.makeComputePipelineState(function: developFunction)
            exportState = try device.makeComputePipelineState(function: exportFunction)
        } catch {
            throw FilmPipelineError.pipelineCreationFailed("ProcessZero: \(error.localizedDescription)")
        }
        self.device = device
        self.commandQueue = queue
        self.developPipeline = developState
        self.exportPipeline = exportState
        self.lightPipeline = try FilmPipeline()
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

    /// Develops an already demosaiced linear scene-radiance texture (used by the synthetic test
    /// path and the Darkroom).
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

        // Scene key + illuminant estimate only (no film timing, printer lights, or tone mapping).
        let analysis = try await lightPipeline.analyzeLight(texture: linearTexture, timing: Self.neutralTiming)
        let params = ProcessZeroMath.makeParams(
            analysis: analysis,
            width: width,
            height: height,
            grainSeed: grainSeed,
            grainAmplitude: ProcessZeroMath.defaultGrainAmplitude,
            grainEnabled: grainEnabled
        )

        let developed = try makeSharedTexture(width: width, height: height)
        let display = try makeSharedTexture(width: width, height: height)

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineError.commandBufferFailed("Unable to allocate a Process Zero command buffer.")
        }
        try encode2D(commandBuffer, pipeline: developPipeline, width: width, height: height) { encoder in
            encoder.setTexture(linearTexture, index: 0)
            bind(params, to: encoder, index: 0)
            encoder.setTexture(developed, index: 1)
        }
        try encode2D(commandBuffer, pipeline: exportPipeline, width: width, height: height) { encoder in
            encoder.setTexture(developed, index: 0)
            bind(params, to: encoder, index: 0)
            encoder.setTexture(display, index: 1)
        }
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
            analysis: analysis,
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

    // MARK: - Helpers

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

    private func bind<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
        var copy = value
        withUnsafePointer(to: &copy) { pointer in
            encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
        }
    }

    private func encode2D(
        _ commandBuffer: MTLCommandBuffer,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let groupWidth = 16
        let groupHeight = 16
        encoder.dispatchThreadgroups(
            MTLSize(
                width: (width + groupWidth - 1) / groupWidth,
                height: (height + groupHeight - 1) / groupHeight,
                depth: 1
            ),
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
        encoder.endEncoding()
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
