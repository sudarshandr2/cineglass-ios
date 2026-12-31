import CoreGraphics
import Foundation
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 10D-Fix verification suite (iPhone 17 Pro Max device log 2026-12-30):
/// 1. `FilmTexturePool` trim/purge releases cached full-resolution export textures.
/// 2. Spectral V4 half-resolution pyramid (> 16 MP): scale contract, downsample/excess kernels,
///    and full-graph render parity between the scale-1 and scale-2 paths.
/// 3. PhotoKit paired RAW+HEIF save stages DNG `.alternatePhoto` resources as `.dng` file URLs
///    (Photos rejects in-memory DNG data with PHPhotosErrorDomain 3300).
/// 4. LiveDepthCoordinator pauses neural inference for a capture render and resumes cleanly;
///    hardware-depth format gating is shared with `CameraActor` (`HardwareDepthCompatibility`).
@Suite("Stage 10D-Fix device hotfix")
struct Stage10DFixTests {
    // MARK: - Helpers

    private struct MetalAssets {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let library: MTLLibrary
    }

    private static func loadMetal() throws -> MetalAssets {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        return MetalAssets(device: device, queue: queue, library: library)
    }

    private static func makeTexture(
        _ assets: MetalAssets,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        rgba: [Float]? = nil
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(assets.device.makeTexture(descriptor: descriptor))
        if let rgba {
            let region = MTLRegionMake2D(0, 0, width, height)
            rgba.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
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

    private static func readRGBA32(_ texture: MTLTexture) -> [Float] {
        let width = texture.width
        let height = texture.height
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let region = MTLRegionMake2D(0, 0, width, height)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
        }
        return pixels
    }

    /// Single-channel readback for `r32Float` textures (row-major `y * width + x`).
    private static func readR32(_ texture: MTLTexture) -> [Float] {
        let width = texture.width
        let height = texture.height
        var pixels = [Float](repeating: 0, count: width * height)
        let region = MTLRegionMake2D(0, 0, width, height)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: width * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
        }
        return pixels
    }

    private static func setUniform<T>(_ value: T, on encoder: MTLComputeCommandEncoder, index: Int) {
        var copy = value
        withUnsafePointer(to: &copy) { pointer in
            encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
        }
    }

    private static func dispatch(
        _ assets: MetalAssets,
        kernel: String,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let function = try #require(assets.library.makeFunction(name: kernel), "missing Metal function \(kernel)")
        let pipeline = try assets.device.makeComputePipelineState(function: function)
        let commandBuffer = try #require(assets.queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let groups = MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)
    }

    // MARK: - 1. FilmTexturePool trim / purge

    @Test("FilmTexturePool trim and purge release cached large export textures")
    func filmTexturePoolTrimAndPurgeReleasesCachedLargeTextures() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let pool = FilmTexturePool(device: device)

        let small = try pool.acquire(width: 64, height: 64, pixelFormat: .r32Float)
        let large = try pool.acquire(width: 4096, height: 16, pixelFormat: .r32Float)
        #expect(pool.allocationCount == 2)
        pool.recycle(small)
        pool.recycle(large)
        #expect(pool.cachedTextureCount == 2)
        #expect(pool.cachedPixelCount == 64 * 64 + 4096 * 16)

        // A render-phase reuse still hits the pool before any trim.
        let reused = try pool.acquire(width: 64, height: 64, pixelFormat: .r32Float)
        #expect(pool.reuseCount == 1)
        #expect(reused.width == 64)
        pool.recycle(reused)

        // `purgeLargeTextures(aboveLongEdge: 2048)` evicts the 4096 px export texture only.
        let purged = pool.purgeLargeTextures(aboveLongEdge: 2048)
        #expect(purged == 1)
        #expect(pool.cachedTextureCount == 1)
        #expect(pool.cachedPixelCount == 64 * 64)
        #expect(pool.releasedTextureCount == 1)
        #expect(pool.releasedPixelCount == 4096 * 16)

        // Re-acquiring the large descriptor after the purge allocates fresh (was evicted).
        let freshLarge = try pool.acquire(width: 4096, height: 16, pixelFormat: .r32Float)
        #expect(pool.allocationCount == 3)
        #expect(freshLarge.width == 4096)
        pool.recycle(freshLarge)

        // `drain()` releases the remaining cached textures (small + fresh large) and reports the count.
        let drained = pool.drain()
        #expect(drained == 2)
        #expect(pool.cachedTextureCount == 0)
        #expect(pool.cachedPixelCount == 0)
        #expect(pool.releasedTextureCount == 3)
        #expect(pool.releasedPixelCount == 2 * 4096 * 16 + 64 * 64)
    }

    // MARK: - 2. Spectral V4 half-resolution pyramid

    @Test("Spectral V4 pyramid scale contract and real-Metal downsample/excess kernels")
    func spectralV4PyramidScaleAndDownsampleKernels() throws {
        // 12 MP stays full resolution; 24 MP / 4608x6912 / 48 MP take the half-res pyramid.
        #expect(SpectralV4Math.pyramidThresholdPixels == 16_000_000)
        #expect(SpectralV4Math.pyramidScale(width: 4032, height: 3024) == 1)
        #expect(SpectralV4Math.pyramidScale(width: 1024, height: 768) == 1)
        #expect(SpectralV4Math.pyramidScale(width: 4032, height: 4032) == 2)
        #expect(SpectralV4Math.pyramidScale(width: 4608, height: 6912) == 2)
        #expect(SpectralV4Math.pyramidScale(width: 5712, height: 4284) == 2)
        let half48 = SpectralV4Math.downsampledSize(width: 4608, height: 6912, scale: 2)
        #expect(half48.width == 2304 && half48.height == 3456)
        let halfOdd = SpectralV4Math.downsampledSize(width: 5, height: 3, scale: 2)
        #expect(halfOdd.width == 3 && halfOdd.height == 2)
        let full = SpectralV4Math.downsampledSize(width: 5, height: 3, scale: 1)
        #expect(full.width == 5 && full.height == 3)

        let assets = try Self.loadMetal()

        // Box 2x2 RGB downsample: 4x4 -> 2x2 exact block averages.
        var input = [Float](repeating: 0, count: 4 * 4 * 4)
        for y in 0..<4 {
            for x in 0..<4 {
                let index = (y * 4 + x) * 4
                input[index] = Float(y * 4 + x)
                input[index + 1] = Float(y * 4 + x) * 2
                input[index + 2] = Float(y * 4 + x) * 3
                input[index + 3] = 1
            }
        }
        let inputTexture = try Self.makeTexture(assets, width: 4, height: 4, format: .rgba32Float, rgba: input)
        let downTexture = try Self.makeTexture(assets, width: 2, height: 2, format: .rgba32Float)
        try Self.dispatch(assets, kernel: "spectralV4DownsampleRGBKernel", width: 2, height: 2) { encoder in
            encoder.setTexture(inputTexture, index: 0)
            encoder.setTexture(downTexture, index: 1)
            Self.setUniform(UInt32(0), on: encoder, index: 0)
        }
        let down = Self.readRGBA32(downTexture)
        let expectedBlocks: [(x: Int, y: Int, mean: Float)] = [(0, 0, 2.5), (1, 0, 4.5), (0, 1, 10.5), (1, 1, 12.5)]
        for block in expectedBlocks {
            let index = (block.y * 2 + block.x) * 4
            #expect(abs(down[index] - block.mean) < 1e-4)
            #expect(abs(down[index + 1] - block.mean * 2) < 1e-4)
            #expect(abs(down[index + 2] - block.mean * 3) < 1e-4)
        }

        // Halation excess at pyramid scale 2: 4x4 scene -> 2x2 average of boosted excess.
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_250d_2383" }))
        let params = SpectralFilmV3Stocks.params(for: stock)
        let brightScene = try Self.makeTexture(
            assets,
            width: 4,
            height: 4,
            format: .rgba32Float,
            rgba: [Float](repeating: 4.0, count: 4 * 4 * 4)
        )
        let excessTexture = try Self.makeTexture(assets, width: 2, height: 2, format: .r32Float)
        let uniforms = SpectralV3Uniforms.make(params: params, width: 4, height: 4, seed: 1)
        try Self.dispatch(assets, kernel: "spectralV4HalationExcessKernel", width: 2, height: 2) { encoder in
            encoder.setTexture(brightScene, index: 0)
            encoder.setTexture(excessTexture, index: 1)
            Self.setUniform(uniforms, on: encoder, index: 0)
        }
        let excess = Self.readR32(excessTexture)
        let threshold = max(params.halationThreshold, 1e-4)
        let protect = threshold * (pow(2.0 as Float, SpectralV4Math.protectEV) - 1)
        let knee = max(protect / (SpectralV4Math.boostGain - 1), 1e-6)
        let raw = max(4.0 - threshold, 0)
        let expectedExcess = raw + protect * (1 - exp(-raw / knee))
        #expect(excess.count == 4)
        for value in excess {
            #expect(abs(value - expectedExcess) < 1e-3)
        }

        // Below-threshold scene yields zero excess at scale 2 as well.
        let dimScene = try Self.makeTexture(
            assets,
            width: 4,
            height: 4,
            format: .rgba32Float,
            rgba: [Float](repeating: 0.8, count: 4 * 4 * 4)
        )
        try Self.dispatch(assets, kernel: "spectralV4HalationExcessKernel", width: 2, height: 2) { encoder in
            encoder.setTexture(dimScene, index: 0)
            encoder.setTexture(excessTexture, index: 1)
            Self.setUniform(uniforms, on: encoder, index: 0)
        }
        let dimExcess = Self.readR32(excessTexture)
        for value in dimExcess {
            #expect(abs(value) < 1e-6)
        }

        // Odd canvas (5x3 -> 3x2, like 24 MP 16:9 / 48 MP 1.85:1): the ceil-divided block scale
        // must keep sampling 2x2 blocks (never degenerate to 1 and drop the last row/column).
        var oddRGB = [Float](repeating: 0, count: 5 * 3 * 4)
        for y in 0..<3 {
            for x in 0..<5 {
                let index = (y * 5 + x) * 4
                let value = Float(y * 10 + x)
                oddRGB[index] = value
                oddRGB[index + 1] = value * 2
                oddRGB[index + 2] = value * 3
                oddRGB[index + 3] = 1
            }
        }
        let oddInput = try Self.makeTexture(assets, width: 5, height: 3, format: .rgba32Float, rgba: oddRGB)
        let oddDown = try Self.makeTexture(assets, width: 3, height: 2, format: .rgba32Float)
        try Self.dispatch(assets, kernel: "spectralV4DownsampleRGBKernel", width: 3, height: 2) { encoder in
            encoder.setTexture(oddInput, index: 0)
            encoder.setTexture(oddDown, index: 1)
            Self.setUniform(UInt32(1), on: encoder, index: 0)
        }
        let oddDownPixels = Self.readRGBA32(oddDown)
        let expectedOdd: [Float] = [5.5, 7.5, 9.0, 20.5, 22.5, 24.0]
        for (index, expected) in expectedOdd.enumerated() {
            #expect(abs(oddDownPixels[index * 4] - expected) < 1e-4, "odd downsample R[\(index)]")
            #expect(abs(oddDownPixels[index * 4 + 1] - expected * 2) < 1e-4)
            #expect(abs(oddDownPixels[index * 4 + 2] - expected * 3) < 1e-4)
        }

        // Signed spatial-DIR noise downsample (flags = 0): the shared kernel must NOT clamp
        // negatives (a clamp would half-wave rectify the zero-mean noise field and corrupt K_L*delta
        // on every > 16 MP V4 export). Checkerboard +/-1 blocks average to 0 unclamped, 0.5 clamped.
        var signedRGB = [Float](repeating: 0, count: 4 * 4 * 4)
        for y in 0..<4 {
            for x in 0..<4 {
                signedRGB[(y * 4 + x) * 4] = (x + y) % 2 == 0 ? 1.0 : -1.0
                signedRGB[(y * 4 + x) * 4 + 3] = 1
            }
        }
        let signedInput = try Self.makeTexture(assets, width: 4, height: 4, format: .rgba32Float, rgba: signedRGB)
        let signedOut = try Self.makeTexture(assets, width: 2, height: 2, format: .rgba32Float)
        try Self.dispatch(assets, kernel: "spectralV4DownsampleRGBKernel", width: 2, height: 2) { encoder in
            encoder.setTexture(signedInput, index: 0)
            encoder.setTexture(signedOut, index: 1)
            Self.setUniform(UInt32(0), on: encoder, index: 0)
        }
        let signedPixels = Self.readRGBA32(signedOut)
        for index in 0..<4 {
            #expect(abs(signedPixels[index * 4]) < 1e-6, "signed downsample rectified texel \(index): \(signedPixels[index * 4])")
        }
        try Self.dispatch(assets, kernel: "spectralV4DownsampleRGBKernel", width: 2, height: 2) { encoder in
            encoder.setTexture(signedInput, index: 0)
            encoder.setTexture(signedOut, index: 1)
            Self.setUniform(UInt32(1), on: encoder, index: 0)
        }
        let clampedPixels = Self.readRGBA32(signedOut)
        for index in 0..<4 {
            #expect(abs(clampedPixels[index * 4] - 0.5) < 1e-6, "scene-clamped downsample texel \(index): \(clampedPixels[index * 4])")
        }

        // Odd excess: rows 0-1 bright (4.0), row 2 dim (0.8) -> 3x2 output row 0 = boosted, row 1 = 0.
        var oddScene = [Float](repeating: 0, count: 5 * 3 * 4)
        for y in 0..<3 {
            let value: Float = y < 2 ? 4.0 : 0.8
            for x in 0..<5 {
                let index = (y * 5 + x) * 4
                oddScene[index] = value
                oddScene[index + 1] = value
                oddScene[index + 2] = value
                oddScene[index + 3] = 1
            }
        }
        let oddSceneTexture = try Self.makeTexture(assets, width: 5, height: 3, format: .rgba32Float, rgba: oddScene)
        let oddExcess = try Self.makeTexture(assets, width: 3, height: 2, format: .r32Float)
        let oddUniforms = SpectralV3Uniforms.make(params: params, width: 5, height: 3, seed: 1)
        try Self.dispatch(assets, kernel: "spectralV4HalationExcessKernel", width: 3, height: 2) { encoder in
            encoder.setTexture(oddSceneTexture, index: 0)
            encoder.setTexture(oddExcess, index: 1)
            Self.setUniform(oddUniforms, on: encoder, index: 0)
        }
        let oddExcessPixels = Self.readR32(oddExcess)
        #expect(oddExcessPixels.count == 6)
        for x in 0..<3 {
            #expect(abs(oddExcessPixels[x] - expectedExcess) < 1e-3, "odd excess row0[\(x)]")
            #expect(abs(oddExcessPixels[3 + x]) < 1e-6, "odd excess row1[\(x)]")
        }
    }

    @Test("Spectral V4 real-Metal render is consistent between full-res and half-res pyramid paths")
    func spectralV4PyramidRenderParity() async throws {
        let assets = try Self.loadMetal()
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_500t_2383" }))
        let pipeline = try SpectralFilmV3Pipeline()
        let width = 64
        let height = 64

        func render(scale: Int) async throws -> [Float] {
            // Fresh texture per call: `render(linearTexture:)` consumes a `sending` texture, so a
            // captured non-Sendable MTLTexture cannot cross the isolation boundary.
            let linear = try Self.makeTexture(
                assets,
                width: width,
                height: height,
                format: .rgba32Float,
                rgba: [Float](repeating: 0.18, count: width * height * 4)
            )
            let output = try await pipeline.render(
                linearTexture: linear,
                stock: stock,
                version: .v4,
                preview: true,
                pyramidScaleOverride: scale
            )
            return output.displayRGB()
        }

        let fullRes = try await render(scale: 1)
        let halfRes = try await render(scale: 2)
        #expect(fullRes.count == width * height * 3)
        #expect(halfRes.count == width * height * 3)
        #expect(fullRes.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(halfRes.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        let fullMean = fullRes.reduce(0, +) / Float(fullRes.count)
        let halfMean = halfRes.reduce(0, +) / Float(halfRes.count)
        #expect(abs(fullMean - halfMean) < 0.01, "pyramid mean drift: full=\(fullMean) half=\(halfMean)")
        let fullVar = fullRes.reduce(0) { $0 + ($1 - fullMean) * ($1 - fullMean) } / Float(fullRes.count)
        let halfVar = halfRes.reduce(0) { $0 + ($1 - halfMean) * ($1 - halfMean) } / Float(halfRes.count)
        #expect(sqrt(fullVar) > 0.004, "V4 grain missing on full-res path: std \(sqrt(fullVar))")
        #expect(sqrt(halfVar) > 0.003, "V4 grain missing on half-res path: std \(sqrt(halfVar))")
        let maxDiff = zip(fullRes, halfRes).map { pair in abs(pair.0 - pair.1) }.max() ?? 0
        #expect(maxDiff > 0.001, "half-res pyramid output unexpectedly identical to full-res")
    }

    // MARK: - 3. PhotoKit paired RAW staging

    @Test("PhotoKit paired RAW resources stage DNG bytes as a .dng file URL, HEIC stays in memory")
    func photoKitPairedRawResourceUsesStagedDNGFileURL() throws {
        let heicMagic = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63, 0x00, 0x00, 0x00, 0x00, 0x6D, 0x69, 0x66, 0x31])
        let dngHeader = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        let photo = PhotoKitResourceSpec(
            kind: .photo,
            data: heicMagic,
            uniformTypeIdentifier: UTType.heic.identifier,
            originalFilename: "CineGlass-test.heic"
        )
        let alternate = PhotoKitResourceSpec(
            kind: .alternatePhoto,
            data: dngHeader,
            uniformTypeIdentifier: UTType.dng.identifier,
            originalFilename: "CineGlass-test-RAW.dng"
        )
        let dngPrimary = PhotoKitResourceSpec(
            kind: .photo,
            data: dngHeader,
            uniformTypeIdentifier: UTType.dng.identifier,
            originalFilename: "CineGlass-test"
        )

        // HEIC/JPEG stay in-memory; every DNG resource is staged as a file URL (Photos rejects
        // in-memory DNG data with PHPhotosErrorDomain 3300).
        #expect(photo.transport == .inMemoryData)
        #expect(alternate.transport == .stagedFileURL(shouldMoveFile: true))
        #expect(dngPrimary.transport == .stagedFileURL(shouldMoveFile: true))
        #expect(PhotoKitSaver.stagedFilename(for: alternate) == "CineGlass-test-RAW.dng")
        #expect(PhotoKitSaver.stagedFilename(for: dngPrimary) == "CineGlass-test.dng")

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassPhotoKitTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = try PhotoKitSaver.stageResources([photo, alternate], directory: directory)
        #expect(staged.count == 2)
        #expect(staged[0].transport == .inMemoryData)
        #expect(staged[0].fileURL == nil)
        #expect(staged[1].transport == .stagedFileURL(shouldMoveFile: true))
        let stagedURL = try #require(staged[1].fileURL)
        #expect(stagedURL.pathExtension == "dng")
        #expect(stagedURL.lastPathComponent == "CineGlass-test-RAW.dng")
        #expect(FileManager.default.fileExists(atPath: stagedURL.path))
        let stagedData = try Data(contentsOf: stagedURL)
        #expect(stagedData == dngHeader)
        // The staged spec keeps the original in-memory bytes + metadata for the request.
        #expect(staged[1].spec == alternate)
    }

    // MARK: - 4. LiveDepthCoordinator capture-render pause + hardware format gate

    @Test("LiveDepthCoordinator pauses neural inference for capture renders and resumes cleanly")
    @MainActor
    func liveDepthCoordinatorCaptureRenderPause() {
        let suiteName = "cineglass.tests.liveDepth.pause.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Off mode: pause/resume are no-ops.
        let offCoordinator = LiveDepthCoordinator(defaults: defaults)
        #expect(!offCoordinator.pauseForCaptureRender())
        #expect(!offCoordinator.isPausedForCaptureRender)
        #expect(!offCoordinator.resumeAfterCaptureRender())

        // Neural mode (model missing on test hosts -> mode is still .depthPro2S, status blocked).
        let coordinator = LiveDepthCoordinator(defaults: defaults)
        let decision = coordinator.requestMode(
            .depthPro2S,
            isSInstalled: true,
            isCompactInstalled: false,
            hardwareDeviceAvailable: true,
            hardwareFormatCompatible: true
        )
        #expect(decision == .activate(.depthPro2S))
        #expect(coordinator.mode == .depthPro2S)
        #expect(coordinator.mode.isNeural)

        #expect(coordinator.pauseForCaptureRender())
        #expect(coordinator.isPausedForCaptureRender)
        #expect(coordinator.telemetry.isPaused)
        // Second pause in the same busy span is a no-op (logged once).
        #expect(!coordinator.pauseForCaptureRender())

        #expect(coordinator.resumeAfterCaptureRender())
        #expect(!coordinator.isPausedForCaptureRender)
        #expect(!coordinator.telemetry.isPaused)
        #expect(!coordinator.resumeAfterCaptureRender())
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("Hardware-depth format gate is shared between CameraActor and LiveDepthCoordinator")
    @MainActor
    func hardwareDepthFormatGateAlignment() async {
        // Single source of truth: processed HEIF 12MP only.
        #expect(CameraActor.hardwareDepthFormatCompatible(mode: .appleMaxProcessed, resolution: .mp12))
        #expect(!CameraActor.hardwareDepthFormatCompatible(mode: .nativeFilm, resolution: .mp12))
        #expect(!CameraActor.hardwareDepthFormatCompatible(mode: .processZero, resolution: .mp12))
        #expect(!CameraActor.hardwareDepthFormatCompatible(mode: .appleProRAW, resolution: .mp12))
        #expect(!CameraActor.hardwareDepthFormatCompatible(mode: .appleMaxProcessed, resolution: .mp24))
        #expect(!CameraActor.hardwareDepthFormatCompatible(mode: .appleMaxProcessed, resolution: .mp48))

        let suiteName = "cineglass.tests.liveDepth.hardware.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return }
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let coordinator = LiveDepthCoordinator(defaults: defaults)

        // Format-incompatible request selects hardware depth with the HUD banner and no fallback.
        let blocked = coordinator.requestMode(
            .hardwareDepth,
            isSInstalled: false,
            isCompactInstalled: false,
            hardwareDeviceAvailable: true,
            hardwareFormatCompatible: false
        )
        #expect(blocked == .blocked(.hardwareDepth, .hardwareFormatIncompatible))
        #expect(coordinator.mode == .hardwareDepth)
        #expect(!coordinator.hardwareFormatCompatible)
        // Let the blocked activation task settle (no camera bound -> device-unavailable).
        for _ in 0..<4 {
            await Task.yield()
        }

        // Switching to a compatible format clears the format flag and attempts a single enable
        // (no camera bound in tests -> typed device-unavailable notice, never a retry loop).
        coordinator.updateHardwareContext(deviceAvailable: true, formatCompatible: true)
        #expect(coordinator.hardwareFormatCompatible)
        #expect(coordinator.statusMessage != nil)
        for _ in 0..<4 {
            await Task.yield()
        }
        // A second compatible poll never re-enters the enable path (single attempt per span).
        coordinator.updateHardwareContext(deviceAvailable: true, formatCompatible: true)
        #expect(coordinator.hardwareFormatCompatible)
        defaults.removePersistentDomain(forName: suiteName)
    }
}
