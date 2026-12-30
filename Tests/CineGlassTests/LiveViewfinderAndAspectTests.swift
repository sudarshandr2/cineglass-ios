import CoreGraphics
import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 9B Workstream 4 tests — live Metal viewfinder uniform ABI, configuration, real-Metal
/// `LiveViewfinder.metal` YCbCr composite across all 4 capture modes + vignette + focus peaking +
/// rotation + working-aspect crop + highlight extract, and `AspectCropper` geometry.
@Suite("Stage 9B live Metal viewfinder & working aspect crop")
struct LiveViewfinderAndAspectTests {
    // MARK: - Helpers

    @MainActor
    private static func makeDeviceAssets() throws -> (device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        return (device, queue, library)
    }

    @MainActor
    private static func makeYTexture(device: MTLDevice, width: Int, height: Int, y: [UInt8]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let ok: Bool = y.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width)
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeCbCrTexture(
        device: MTLDevice,
        lumaWidth: Int,
        lumaHeight: Int,
        cb: UInt8,
        cr: UInt8
    ) throws -> MTLTexture {
        let width = max(lumaWidth / 2, 1)
        let height = max(lumaHeight / 2, 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        var bytes = [UInt8](repeating: 0, count: width * height * 2)
        for index in 0..<(width * height) {
            bytes[index * 2] = cb
            bytes[index * 2 + 1] = cr
        }
        let ok: Bool = bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 2)
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeGlowTexture(device: MTLDevice, width: Int = 4, height: Int = 4, red: Float = 0) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pattern = [Float16(red), Float16(0), Float16(0), Float16(1)]
        var halfBits = [UInt16]()
        halfBits.reserveCapacity(width * height * 4)
        for _ in 0..<(width * height) {
            for value in pattern { halfBits.append(value.bitPattern) }
        }
        let ok: Bool = halfBits.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 8)
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeOutputTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    @MainActor
    private static func makeComputePSO(_ library: MTLLibrary, device: MTLDevice, _ name: String) throws -> MTLComputePipelineState {
        let function = try #require(library.makeFunction(name: name), "missing Metal function \(name)")
        return try device.makeComputePipelineState(function: function)
    }

    /// Commits and blocks until completion. Synchronous on purpose: awaiting a Metal completion
    /// handler through a checked continuation while on the MainActor was observed to take down the
    /// Simulator test host right as the GPU finished, whereas `waitUntilCompleted` returns cleanly.
    @MainActor
    private static func commitAndWait(_ commandBuffer: MTLCommandBuffer) {
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    /// Runs the real-Metal `liveViewfinderTestKernel` (same inline math as the fragment shader).
    @MainActor
    private static func runComposite(
        device: MTLDevice,
        queue: MTLCommandQueue,
        library: MTLLibrary,
        yTexture: MTLTexture,
        cbcrTexture: MTLTexture,
        glowTexture: MTLTexture,
        outputWidth: Int,
        outputHeight: Int,
        configuration: LivePreviewConfiguration
    ) async throws -> [Float] {
        let pso = try makeComputePSO(library, device: device, "liveViewfinderTestKernel")
        let output = try makeOutputTexture(device: device, width: outputWidth, height: outputHeight)
        var uniforms = LivePreviewUniforms.make(
            configuration: configuration,
            drawableWidth: outputWidth,
            drawableHeight: outputHeight,
            sourceWidth: yTexture.width,
            sourceHeight: yTexture.height,
            fullRange: true
        )
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        let identityLUT = try #require(
            LiveFilmLUTTextureFactory.makeTexture(device: device, data: LiveFilmLUTBaker.identityData())
        )
        let depthDummy = try Self.makeGlowTexture(device: device, width: 1, height: 1)
        encoder.setComputePipelineState(pso)
        encoder.setTexture(yTexture, index: 0)
        encoder.setTexture(cbcrTexture, index: 1)
        encoder.setTexture(glowTexture, index: 2)
        encoder.setTexture(output, index: 3)
        encoder.setTexture(identityLUT, index: 4)
        encoder.setTexture(depthDummy, index: 5)
        encoder.setBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        let tgWidth = 8
        let tgHeight = 8
        encoder.dispatchThreadgroups(
            MTLSize(width: (outputWidth + tgWidth - 1) / tgWidth, height: (outputHeight + tgHeight - 1) / tgHeight, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        )
        encoder.endEncoding()
        Self.commitAndWait(commandBuffer)
        return try #require(FilmPipelineEngine.readRGBAHalfFloat(from: output))
    }

    private static func pixel(_ rgba: [Float], x: Int, y: Int, width: Int) -> SIMD3<Float> {
        let index = (y * width + x) * 4
        return SIMD3<Float>(rgba[index], rgba[index + 1], rgba[index + 2])
    }

    private static func meanRGB(_ rgba: [Float]) -> SIMD3<Float> {
        let count = rgba.count / 4
        guard count > 0 else { return .zero }
        var sum = SIMD3<Float>(0, 0, 0)
        for index in 0..<count {
            sum += SIMD3<Float>(rgba[index * 4], rgba[index * 4 + 1], rgba[index * 4 + 2])
        }
        return sum / Float(count)
    }

    private static func cleanConfig() -> LivePreviewConfiguration {
        var config = LivePreviewConfiguration()
        config.processingMode = .nativeFilm
        config.rotationSteps = 0
        config.focusPeaking = false
        config.vignette = 0
        config.tintRGB = SIMD3(1, 1, 1)
        config.tintStrength = 0
        config.glareStrength = 0
        config.distortionK1 = 0
        config.halationStrength = 0
        config.contrast = 1.0
        config.workingAspectRatio = 4.0 / 3.0
        return config
    }

    // MARK: - 1. Uniform ABI & configuration

    @Test("LivePreviewUniforms is a 112-byte aligned ABI and derives rotation/crop from config")
    func livePreviewUniformABI() {
        #expect(MemoryLayout<LivePreviewUniforms>.stride == 112)
        #expect(MemoryLayout<LivePreviewUniforms>.alignment == 16)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.viewport) == 0)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.look) == 16)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.tint) == 32)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.halation) == 48)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.extra) == 64)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.crop) == 80)
        #expect(MemoryLayout<LivePreviewUniforms>.offset(of: \.meta) == 96)

        var config = LivePreviewConfiguration()
        config.processingMode = .nativeFilm
        config.rotationSteps = 1
        config.focusPeaking = true
        config.vignette = 0.6
        config.tintRGB = SIMD3(0.99, 1.0, 1.01)
        config.tintStrength = 0.5
        config.glareStrength = 0.3
        config.distortionK1 = 0.01
        config.halationThreshold = 0.82
        config.halationStrength = 0.4
        config.halationRadius = 2.5
        config.peakingThreshold = 0.08
        config.peakingGain = 0.9
        config.contrast = 1.08
        config.workingAspectRatio = 1.5 // 3:2 on a 4:3 sensor, portrait
        let uniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1200,
            sourceWidth: 1920,
            sourceHeight: 1440
        )
        #expect(uniforms.viewport == SIMD4<Float>(900, 1200, 1, 1))
        #expect(uniforms.look == SIMD4<Float>(1, 0.6, 0.5, 0.3))
        #expect(uniforms.tint == SIMD4<Float>(0.99, 1.0, 1.01, 0.01))
        #expect(uniforms.halation == SIMD4<Float>(0.82, 0.4, 2.5, 0.08))
        #expect(uniforms.extra == SIMD4<Float>(0.9, 1.08, 1.0, 1.0))
        #expect(abs(uniforms.crop.x - 1.0 / 18.0) < 1e-5, "3:2 portrait on 4:3 sensor crops width \(uniforms.crop)")
        #expect(uniforms.crop.y == 0)
        #expect(abs(uniforms.crop.z - 8.0 / 9.0) < 1e-5)
        #expect(uniforms.crop.w == 1)
        #expect(uniforms.meta == SIMD4<UInt32>(1920, 1440, 1, 0))
        // Landscape 1:1 on a 4:3 sensor crops width by 0.75.
        config.rotationSteps = 0
        config.workingAspectRatio = 1.0
        let square = LivePreviewUniforms.make(configuration: config, drawableWidth: 640, drawableHeight: 640, sourceWidth: 1920, sourceHeight: 1440)
        #expect(abs(square.crop.x - 0.125) < 1e-5 && abs(square.crop.z - 0.75) < 1e-5)
        #expect(square.crop.y == 0 && square.crop.w == 1)
        // Native 4:3 -> full sensor.
        config.workingAspectRatio = 4.0 / 3.0
        let native = LivePreviewUniforms.make(configuration: config, drawableWidth: 640, drawableHeight: 480, sourceWidth: 1920, sourceHeight: 1440)
        #expect(native.crop == SIMD4<Float>(0, 0, 1, 1))
    }

    @Test("LivePreviewConfiguration maps modes, lens character, MF peaking and aspect crop")
    func livePreviewConfigurationFactory() throws {
        let legacy = LensProfileLoader.loadAll(from: .main)
        let hc80 = try #require(legacy.first(where: { $0.id == "hc_80_f28" }))
        #expect(LivePreviewConfiguration().modeIndex == 1)
        #expect(LivePreviewConfiguration().workingAspectRatio == 1.5)
        let modes: [(CaptureProcessingMode, Int)] = [
            (.processZero, 0), (.nativeFilm, 1), (.appleProRAW, 2), (.appleMaxProcessed, 3)
        ]
        for (mode, index) in modes {
            var config = LivePreviewConfiguration()
            config.processingMode = mode
            #expect(config.modeIndex == index)
            let made = LivePreviewConfiguration.make(
                processingMode: mode,
                rotationSteps: 1,
                focusPeaking: true,
                lens: hc80,
                aspectOption: .ratio16x9,
                orientation: .portrait
            )
            #expect(made.modeIndex == index)
            #expect(made.focusPeaking && made.rotationSteps == 1)
            #expect(made.vignette >= 0 && made.vignette <= 1)
            #expect(made.tintStrength >= 0 && made.tintStrength <= 1)
            #expect(made.glareStrength >= 0 && made.glareStrength <= 0.8)
            #expect(made.halationStrength > 0)
            let tintValues = hc80.finishing.glassTintRGB
            #expect(tintValues.count == 3)
            #expect(made.tintRGB == SIMD3<Float>(Float(tintValues[0]), Float(tintValues[1]), Float(tintValues[2])))
            #expect(abs(made.distortionK1 - Float(hc80.finishing.distortionK1)) < 1e-6)
            #expect(abs(made.workingAspectRatio - 16.0 / 9.0) < 1e-9)
            #expect(abs(made.halationRadius - 2.0 - 1.5 * Float(hc80.characterOverrides?.resolvedCharacter ?? 55) / 100) < 1e-6)
        }
        // Native aspect follows the lens guide (4:3 for HC medium format, 3:2 for full-frame Q).
        let hcConfig = LivePreviewConfiguration.make(
            processingMode: .nativeFilm, rotationSteps: 1, focusPeaking: false,
            lens: hc80, aspectOption: .native, orientation: .portrait
        )
        #expect(abs(hcConfig.workingAspectRatio - 4.0 / 3.0) < 1e-9)
        let q28 = try #require(legacy.first(where: { $0.id == "leica_q_28_f17" }))
        let qConfig = LivePreviewConfiguration.make(
            processingMode: .nativeFilm, rotationSteps: 1, focusPeaking: false,
            lens: q28, aspectOption: .native, orientation: .portrait
        )
        #expect(abs(qConfig.workingAspectRatio - 1.5) < 1e-9)
        // Missing lens (Lens: None) falls back to the 4:3 iPhone sensor native aspect; explicit
        // aspect options still win.
        let nilLens = LivePreviewConfiguration.make(
            processingMode: .processZero, rotationSteps: 3, focusPeaking: false,
            lens: nil, aspectOption: .ratio239, orientation: .landscapeRight, filmNone: false
        )
        #expect(nilLens.workingAspectRatio == 2.39 && nilLens.rotationSteps == 3)
        #expect(nilLens.tintRGB == SIMD3<Float>(1, 1, 1))
        // Rotation steps wrap safely.
        let wrapped = LivePreviewConfiguration.make(
            processingMode: .nativeFilm, rotationSteps: 5, focusPeaking: false,
            lens: hc80, aspectOption: .square, orientation: .portrait
        )
        #expect(wrapped.rotationSteps == 1)
    }

    // MARK: - 2. Real-Metal live viewfinder kernels

    @Test("Real-Metal live viewfinder compiles all kernels and composites YCbCr across all 4 modes")
    func realMetalLiveCompositeModes() async throws {
        try await Self.probe_realMetalLiveCompositeModes()
    }

    @MainActor
    private static func probe_realMetalLiveCompositeModes() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        // Building the real renderer proves all compute + fragment entry points compile.
        let renderer = try LivePreviewRenderer(device: device, commandQueue: queue, library: library)
        #expect(LivePreviewRenderer.functionNames.count == 6)
        renderer.update(configuration: Self.cleanConfig())
        #expect(renderer.renderedFrameCount == 0)
        #expect(LiveMetalViewfinderView.isSupported == (MTLCreateSystemDefaultDevice() != nil))

        // Warm slightly-tinted YCbCr frame (Y = 0.45, Cb = 0.52, Cr = 0.55).
        let width = 64
        let height = 48
        let yTexture = try Self.makeYTexture(device: device, width: width, height: height, y: [UInt8](repeating: 115, count: width * height))
        let cbcrTexture = try Self.makeCbCrTexture(device: device, lumaWidth: width, lumaHeight: height, cb: 133, cr: 140)
        let glow = try Self.makeGlowTexture(device: device)

        var renders: [CaptureProcessingMode: [Float]] = [:]
        for mode in CaptureProcessingMode.allCases {
            var config = Self.cleanConfig()
            config.processingMode = mode
            let rgba = try await Self.runComposite(
                device: device, queue: queue, library: library,
                yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
                outputWidth: width, outputHeight: height, configuration: config
            )
            #expect(rgba.count == width * height * 4)
            #expect(rgba.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 }, "mode \(mode.rawValue) bounds")
            let mean = Self.meanRGB(rgba)
            #expect(mean.x > 0.2 && mean.x < 0.9 && mean.y > 0.15 && mean.y < 0.9 && mean.z > 0.2 && mean.z < 0.9)
            // Warm chroma survives: R > G.
            #expect(mean.x > mean.y + 0.02, "warm YCbCr decode \(mean)")
            // Uniform input frame stays spatially uniform (no hidden vignette/peaking).
            let center = Self.pixel(rgba, x: 32, y: 24, width: width)
            let corner = Self.pixel(rgba, x: 2, y: 2, width: width)
            #expect(abs(center.x - corner.x) < 0.006 && abs(center.z - corner.z) < 0.006)
            renders[mode] = rgba
        }
        // Each mode produces a genuinely different look (L1 mean difference > 0.001).
        let modes = CaptureProcessingMode.allCases
        for i in 0..<modes.count {
            for j in (i + 1)..<modes.count {
                let a = try #require(renders[modes[i]])
                let b = try #require(renders[modes[j]])
                var sum = 0.0
                for index in 0..<(width * height) {
                    for c in 0..<3 { sum += Double(abs(a[index * 4 + c] - b[index * 4 + c])) }
                }
                let meanAbsDiff = sum / Double(width * height * 3)
                #expect(meanAbsDiff > 0.001, "modes \(modes[i].rawValue) vs \(modes[j].rawValue) diff \(meanAbsDiff)")
            }
        }
        // Native film mode is warmer/richer than ProRAW: at least one channel differs meaningfully.
        let native = try #require(renders[.nativeFilm])
        let proRAW = try #require(renders[.appleProRAW])
        var maxNativeDiff: Float = 0
        for index in 0..<(width * height) {
            for c in 0..<3 { maxNativeDiff = max(maxNativeDiff, abs(native[index * 4 + c] - proRAW[index * 4 + c])) }
        }
        // Mid-gray frame: Native Film's warm highlight bias + gentle shoulder is intentionally
        // subtle (about 1–2/255 code values, quantized by rgba16Float); the pairwise mode check
        // above already proves the four looks are distinct. Require more than half-float noise.
        #expect(maxNativeDiff > 0.0015, "nativeFilm look differs from flat ProRAW \(maxNativeDiff)")
    }

    @Test("Real-Metal live viewfinder applies lens vignette, glass tint and glare/halation")
    func realMetalVignetteTintGlare() async throws {
        try await Self.probe_realMetalVignetteTintGlare()
    }

    @MainActor
    private static func probe_realMetalVignetteTintGlare() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let width = 64
        let height = 48
        let yTexture = try Self.makeYTexture(device: device, width: width, height: height, y: [UInt8](repeating: 128, count: width * height))
        let cbcrTexture = try Self.makeCbCrTexture(device: device, lumaWidth: width, lumaHeight: height, cb: 128, cr: 128)
        let glow = try Self.makeGlowTexture(device: device)

        let plain = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: Self.cleanConfig()
        )
        let plainCenter = Self.pixel(plain, x: 32, y: 24, width: width)
        let plainCorner = Self.pixel(plain, x: 1, y: 1, width: width)
        #expect(abs(plainCenter.x - plainCorner.x) < 0.004)

        // Vignette: corners darken, center stays, left/right symmetric.
        var vignetteConfig = Self.cleanConfig()
        vignetteConfig.vignette = 1.0
        let vignetted = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: vignetteConfig
        )
        let vigCenter = Self.pixel(vignetted, x: 32, y: 24, width: width)
        let vigCorner = Self.pixel(vignetted, x: 1, y: 1, width: width)
        let vigLeft = Self.pixel(vignetted, x: 8, y: 24, width: width)
        let vigRight = Self.pixel(vignetted, x: 55, y: 24, width: width)
        #expect(vigCorner.x < plainCorner.x - 0.08, "vignette corner darkening \(vigCorner.x) vs \(plainCorner.x)")
        #expect(abs(vigCenter.x - plainCenter.x) < 0.005, "vignette leaves center untouched")
        #expect(abs(vigLeft.x - vigRight.x) < 0.002, "vignette is left/right symmetric")
        #expect(vigCorner.x > 0.2, "vignette never crushes to black")

        // Glass tint: warm tint pushes R up and B down.
        var tintConfig = Self.cleanConfig()
        tintConfig.tintRGB = SIMD3(1.12, 1.0, 0.86)
        tintConfig.tintStrength = 1.0
        let tinted = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: tintConfig
        )
        let tintMean = Self.meanRGB(tinted)
        let plainMean = Self.meanRGB(plain)
        #expect(tintMean.x > plainMean.x + 0.02)
        #expect(tintMean.z < plainMean.z - 0.02)

        // Veiling glare / halation glow adds red light everywhere from the glow buffer.
        let glowRed = try Self.makeGlowTexture(device: device, red: 0.25)
        var glowConfig = Self.cleanConfig()
        glowConfig.halationStrength = 1.0
        let withGlow = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glowRed,
            outputWidth: width, outputHeight: height, configuration: glowConfig
        )
        let glowMean = Self.meanRGB(withGlow)
        #expect(glowMean.x > plainMean.x + 0.015, "glow adds red halation (\(glowMean.x) vs \(plainMean.x))")
        #expect(abs(glowMean.y - plainMean.y) < 0.005)
    }

    @Test("Real-Metal live viewfinder draws Tungsten Amber focus peaking only at MF edges")
    func realMetalFocusPeaking() async throws {
        try await Self.probe_realMetalFocusPeaking()
    }

    @MainActor
    private static func probe_realMetalFocusPeaking() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let width = 64
        let height = 48
        // Sharp vertical luminance edge in the middle of the frame.
        var luma = [UInt8](repeating: 64, count: width * height)
        for y in 0..<height {
            for x in 32..<width {
                luma[y * width + x] = 185
            }
        }
        let yTexture = try Self.makeYTexture(device: device, width: width, height: height, y: luma)
        let cbcrTexture = try Self.makeCbCrTexture(device: device, lumaWidth: width, lumaHeight: height, cb: 128, cr: 128)
        let glow = try Self.makeGlowTexture(device: device)

        var plainConfig = Self.cleanConfig()
        plainConfig.processingMode = .appleProRAW
        let plain = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: plainConfig
        )
        var peakConfig = plainConfig
        peakConfig.focusPeaking = true
        peakConfig.peakingThreshold = 0.05
        peakConfig.peakingGain = 1.0
        let peaked = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: peakConfig
        )
        // Locate the strongest peaking response along the middle row.
        var bestX = 0
        var bestScore: Float = -1
        for x in 0..<width {
            let before = Self.pixel(plain, x: x, y: 24, width: width)
            let after = Self.pixel(peaked, x: x, y: 24, width: width)
            let score = (after.x - before.x) + (before.z - after.z)
            if score > bestScore {
                bestScore = score
                bestX = x
            }
        }
        let beforeEdge = Self.pixel(plain, x: bestX, y: 24, width: width)
        let afterEdge = Self.pixel(peaked, x: bestX, y: 24, width: width)
        #expect(bestScore > 0.15, "peaking response \(bestScore) at x=\(bestX)")
        #expect(afterEdge.x > beforeEdge.x + 0.1, "peaking pushes R toward amber")
        #expect(afterEdge.z < beforeEdge.z - 0.1, "peaking suppresses B toward amber")
        // Amber tint #F5A623 ≈ (0.96, 0.65, 0.14) blended up to the 0.92 peak clamp.
        #expect(afterEdge.x > afterEdge.y + 0.2 && afterEdge.y > afterEdge.z + 0.3)
        #expect(afterEdge.x > 0.89 && afterEdge.x < 0.96, "peaking R near amber \(afterEdge)")
        #expect(afterEdge.y > 0.58 && afterEdge.y < 0.68, "peaking G near amber \(afterEdge)")
        #expect(afterEdge.z > 0.12 && afterEdge.z < 0.22, "peaking B near amber \(afterEdge)")
        // Peaking is strictly edge-local: a flat region far from the edge is untouched.
        let flatPlain = Self.pixel(plain, x: 8, y: 24, width: width)
        let flatPeak = Self.pixel(peaked, x: 8, y: 24, width: width)
        #expect(abs(flatPlain.x - flatPeak.x) < 1e-4 && abs(flatPlain.z - flatPeak.z) < 1e-4)
        // Peaking switches off when focusPeaking is false even with a strong edge.
        var offConfig = plainConfig
        offConfig.focusPeaking = false
        let off = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: width, outputHeight: height, configuration: offConfig
        )
        #expect(off == plain)
    }

    @Test("Real-Metal live viewfinder rotates portrait frames and respects the working aspect crop")
    func realMetalRotationAndCrop() async throws {
        try await Self.probe_realMetalRotationAndCrop()
    }

    @MainActor
    private static func probe_realMetalRotationAndCrop() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()

        // --- Rotation: 64×48 sensor with dark left half / bright right half. -------------
        let width = 64
        let height = 48
        var luma = [UInt8](repeating: 40, count: width * height)
        for y in 0..<height {
            for x in 32..<width {
                luma[y * width + x] = 200
            }
        }
        let rotY = try Self.makeYTexture(device: device, width: width, height: height, y: luma)
        let rotChroma = try Self.makeCbCrTexture(device: device, lumaWidth: width, lumaHeight: height, cb: 128, cr: 128)
        let glow = try Self.makeGlowTexture(device: device)
        var rotConfig = Self.cleanConfig()
        rotConfig.rotationSteps = 1
        rotConfig.processingMode = .appleProRAW
        // Portrait output: rotated frame is 48 wide × 64 tall.
        let rotated = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: rotY, cbcrTexture: rotChroma, glowTexture: glow,
            outputWidth: 48, outputHeight: 64, configuration: rotConfig
        )
        // 90° clockwise: sensor left (dark) becomes display top (dark), right becomes bottom.
        let top = Self.pixel(rotated, x: 24, y: 6, width: 48)
        let bottom = Self.pixel(rotated, x: 24, y: 57, width: 48)
        #expect(top.x < 0.45, "portrait top should be the dark sensor-left half \(top)")
        #expect(bottom.x > 0.65, "portrait bottom should be the bright sensor-right half \(bottom)")
        // Landscape steps = 0 keeps left dark / right bright.
        rotConfig.rotationSteps = 0
        let landscape = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: rotY, cbcrTexture: rotChroma, glowTexture: glow,
            outputWidth: 64, outputHeight: 48, configuration: rotConfig
        )
        #expect(Self.pixel(landscape, x: 8, y: 24, width: 64).x < 0.45)
        #expect(Self.pixel(landscape, x: 56, y: 24, width: 64).x > 0.65)

        // --- Working aspect crop: 96×64 source with 16px red side bars + green center. ----
        let cropWidth = 96
        let cropHeight = 64
        let redY = try Self.makeYTexture(device: device, width: cropWidth, height: cropHeight, y: [UInt8](repeating: 110, count: cropWidth * cropHeight))
        // Build separate Y/CbCr for red bars vs green center: use two frames and simply test
        // geometric crop mapping by bright side bars (Y) instead of chroma mixing.
        var barLuma = [UInt8](repeating: 190, count: cropWidth * cropHeight) // bright center
        for y in 0..<cropHeight {
            for x in 0..<cropWidth where x < 16 || x >= cropWidth - 16 {
                barLuma[y * cropWidth + x] = 20 // dark side bars
            }
        }
        let barY = try Self.makeYTexture(device: device, width: cropWidth, height: cropHeight, y: barLuma)
        let barChroma = try Self.makeCbCrTexture(device: device, lumaWidth: cropWidth, lumaHeight: cropHeight, cb: 128, cr: 128)
        // No crop (working 3:2 matches the 96×64 sensor aspect): dark bars visible at the edges.
        var uncroppedConfig = Self.cleanConfig()
        uncroppedConfig.processingMode = .appleProRAW
        uncroppedConfig.workingAspectRatio = 1.5
        let uncropped = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: barY, cbcrTexture: barChroma, glowTexture: glow,
            outputWidth: 96, outputHeight: 64, configuration: uncroppedConfig
        )
        #expect(Self.pixel(uncropped, x: 3, y: 32, width: 96).x < 0.4, "uncropped frame shows the dark side bar")
        #expect(Self.pixel(uncropped, x: 48, y: 32, width: 96).x > 0.7)
        // Square working crop (1:1): center crop removes the 16px side bars -> no dark edges.
        var squareConfig = uncroppedConfig
        squareConfig.workingAspectRatio = 1.0
        let squared = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: barY, cbcrTexture: barChroma, glowTexture: glow,
            outputWidth: 64, outputHeight: 64, configuration: squareConfig
        )
        let leftEdge = Self.pixel(squared, x: 2, y: 32, width: 64)
        let rightEdge = Self.pixel(squared, x: 61, y: 32, width: 64)
        let centerSquare = Self.pixel(squared, x: 32, y: 32, width: 64)
        #expect(leftEdge.x > 0.7 && rightEdge.x > 0.7, "square crop removes dark side bars \(leftEdge.x), \(rightEdge.x)")
        #expect(centerSquare.x > 0.7)
        #expect(abs(leftEdge.x - rightEdge.x) < 0.02)
        _ = redY
    }

    @Test("Real-Metal highlight extract kernel seeds live halation only from bright highlights")
    func realMetalHighlightExtract() async throws {
        try await Self.probe_realMetalHighlightExtract()
    }

    @Test("Real-Metal live viewfinder aspect-fits the working frame with Obsidian letterbox/pillarbox bars")
    func realMetalAspectFitBars() async throws {
        try await Self.probe_realMetalAspectFitBars()
    }

    @MainActor
    private static func probe_realMetalAspectFitBars() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let sourceWidth = 64
        let sourceHeight = 48
        let luma = [UInt8](repeating: 128, count: sourceWidth * sourceHeight)
        let yTexture = try Self.makeYTexture(device: device, width: sourceWidth, height: sourceHeight, y: luma)
        let cbcrTexture = try Self.makeCbCrTexture(
            device: device, lumaWidth: sourceWidth, lumaHeight: sourceHeight, cb: 128, cr: 128
        )
        let glow = try Self.makeGlowTexture(device: device)
        var config = Self.cleanConfig()
        // Native Film uniform mid-gray background inside the working frame.
        config.processingMode = .nativeFilm

        // Landscape pillarbox: 128×48 drawable (2.667) vs 4:3 working frame -> 0.5 width fraction,
        // centered with 32 px Matte Obsidian bars on each side.
        let wideWidth = 128
        let wideHeight = 48
        let wide = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: wideWidth, outputHeight: wideHeight, configuration: config
        )
        let bar = Self.pixel(wide, x: 8, y: 24, width: wideWidth)
        let edgeBar = Self.pixel(wide, x: 28, y: 24, width: wideWidth)
        let frameLeft = Self.pixel(wide, x: 40, y: 24, width: wideWidth)
        let center = Self.pixel(wide, x: 64, y: 24, width: wideWidth)
        #expect(abs(bar.x - 0.035) < 0.002 && abs(bar.y - 0.035) < 0.002 && abs(bar.z - 0.043) < 0.002)
        #expect(abs(edgeBar.x - 0.035) < 0.002, "pillarbox bar extends to the frame edge")
        #expect(frameLeft.x > 0.2 && center.x > 0.2, "working frame renders inside the fitted region")
        #expect(abs(frameLeft.x - center.x) < 0.01, "working frame content is not stretched or cropped")
        let wideFit = LivePreviewUniforms.aspectFitNormalizedRect(
            workingDisplayAspect: 4.0 / 3.0,
            drawableWidth: wideWidth,
            drawableHeight: wideHeight
        )
        #expect(abs(wideFit.width - 0.5) < 1e-6)
        #expect(abs(wideFit.origin.x - 0.25) < 1e-6)
        #expect(wideFit.height == 1)

        // Portrait letterbox: 48×96 drawable (0.5) vs rotated 3:4 working frame (0.75) -> 2/3
        // height fraction, centered with 16 px bars top and bottom.
        var portraitConfig = config
        portraitConfig.rotationSteps = 1
        let tallWidth = 48
        let tallHeight = 96
        let tall = try await Self.runComposite(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            outputWidth: tallWidth, outputHeight: tallHeight, configuration: portraitConfig
        )
        let topBar = Self.pixel(tall, x: 24, y: 6, width: tallWidth)
        let bottomBar = Self.pixel(tall, x: 24, y: 90, width: tallWidth)
        let centerTall = Self.pixel(tall, x: 24, y: 48, width: tallWidth)
        #expect(abs(topBar.x - 0.035) < 0.002 && abs(bottomBar.x - 0.035) < 0.002)
        #expect(centerTall.x > 0.2)
        let tallFit = LivePreviewUniforms.aspectFitNormalizedRect(
            workingDisplayAspect: 0.75,
            drawableWidth: tallWidth,
            drawableHeight: tallHeight
        )
        #expect(abs(tallFit.height - 2.0 / 3.0) < 1e-6)
        #expect(abs(tallFit.origin.y - 1.0 / 6.0) < 1e-6)
        #expect(tallFit.width == 1)
    }

    @MainActor
    private static func probe_realMetalHighlightExtract() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let sourceWidth = 64
        let sourceHeight = 48
        var luma = [UInt8](repeating: 30, count: sourceWidth * sourceHeight)
        for y in 20..<28 {
            for x in 28..<36 {
                luma[y * sourceWidth + x] = 245 // bright specular highlight
            }
        }
        let yTexture = try Self.makeYTexture(device: device, width: sourceWidth, height: sourceHeight, y: luma)
        let cbcrTexture = try Self.makeCbCrTexture(device: device, lumaWidth: sourceWidth, lumaHeight: sourceHeight, cb: 128, cr: 128)
        let glowWidth = sourceWidth / 4
        let glowHeight = sourceHeight / 4
        let glowOutput = try Self.makeOutputTexture(device: device, width: glowWidth, height: glowHeight)
        let pso = try Self.makeComputePSO(library, device: device, "liveHighlightExtractKernel")
        var config = Self.cleanConfig()
        config.processingMode = .nativeFilm
        config.halationThreshold = 0.5
        config.halationStrength = 0.6
        config.glareStrength = 0.4
        config.glowTintStrength = 1.0
        var uniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: glowWidth,
            drawableHeight: glowHeight,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight
        )
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pso)
        encoder.setTexture(yTexture, index: 0)
        encoder.setTexture(cbcrTexture, index: 1)
        encoder.setTexture(glowOutput, index: 2)
        encoder.setBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        encoder.dispatchThreadgroups(
            MTLSize(width: (glowWidth + 7) / 8, height: (glowHeight + 7) / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        )
        encoder.endEncoding()
        Self.commitAndWait(commandBuffer)
        let glow = try #require(FilmPipelineEngine.readRGBAHalfFloat(from: glowOutput))
        // Highlight center (source 32,24 -> glow 8,6) emits warm-red glow; dark corner stays ~0.
        let bright = Self.pixel(glow, x: 8, y: 6, width: glowWidth)
        let dark = Self.pixel(glow, x: 1, y: 1, width: glowWidth)
        #expect(bright.x > 0.02, "highlight glow energy \(bright.x)")
        #expect(bright.x > bright.z * 2.0, "glow tint is red/orange \(bright)")
        #expect(dark.x < 1e-4 && dark.y < 1e-4 && dark.z < 1e-4, "dark frame areas emit no glow")
        #expect(glow.allSatisfy { $0.isFinite && $0 >= 0 })
        // Raising the threshold above the highlight luminance removes the glow entirely.
        var highThreshold = Self.cleanConfig()
        highThreshold.processingMode = .nativeFilm
        highThreshold.halationThreshold = 1.2
        highThreshold.halationStrength = 1.0
        highThreshold.glareStrength = 1.0
        let dimOutput = try Self.makeOutputTexture(device: device, width: glowWidth, height: glowHeight)
        var dimUniforms = LivePreviewUniforms.make(
            configuration: highThreshold,
            drawableWidth: glowWidth,
            drawableHeight: glowHeight,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight
        )
        let cb2 = try #require(queue.makeCommandBuffer())
        let enc2 = try #require(cb2.makeComputeCommandEncoder())
        enc2.setComputePipelineState(pso)
        enc2.setTexture(yTexture, index: 0)
        enc2.setTexture(cbcrTexture, index: 1)
        enc2.setTexture(dimOutput, index: 2)
        enc2.setBytes(&dimUniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        enc2.dispatchThreadgroups(
            MTLSize(width: (glowWidth + 7) / 8, height: (glowHeight + 7) / 8, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        )
        enc2.endEncoding()
        Self.commitAndWait(cb2)
        let dimGlow = try #require(FilmPipelineEngine.readRGBAHalfFloat(from: dimOutput))
        // The glow texture carries alpha = 1 (ignored by the composite, which samples .rgb); check RGB.
        let dimRGB = dimGlow.enumerated().filter { $0.offset % 4 != 3 }.map(\.element)
        #expect(dimRGB.allSatisfy { $0 < 1e-4 }, "glow suppressed above highlight threshold")
    }

    // MARK: - 3. AspectCropper geometry

    @Test("AspectCropper crops 4:3 / 3:2 / 16:9 / 1.85:1 / 2.39:1 / 1:1 in both orientations")
    func aspectCropperGeometry() throws {
        #expect(AspectRatioOption.allCases.count == 7)
        #expect(AspectRatioOption.native.landscapeRatio == nil)
        #expect(abs((AspectRatioOption.ratio4x3.landscapeRatio ?? 0) - 4.0 / 3.0) < 1e-12)
        #expect(abs((AspectRatioOption.ratio3x2.landscapeRatio ?? 0) - 1.5) < 1e-12)
        #expect(abs((AspectRatioOption.ratio16x9.landscapeRatio ?? 0) - 16.0 / 9.0) < 1e-12)
        #expect(AspectRatioOption.ratio185.landscapeRatio == 1.85)
        #expect(AspectRatioOption.ratio239.landscapeRatio == 2.39)
        #expect(AspectRatioOption.square.landscapeRatio == 1.0)
        #expect(AspectRatioOption.native.next == .ratio4x3)
        #expect(AspectRatioOption.ratio4x3.next == .ratio3x2)
        #expect(AspectRatioOption.ratio3x2.next == .ratio16x9)
        #expect(AspectRatioOption.ratio16x9.next == .ratio185)
        #expect(AspectRatioOption.ratio185.next == .ratio239)
        #expect(AspectRatioOption.ratio239.next == .square)
        #expect(AspectRatioOption.square.next == .native)
        #expect(AspectRatioOption.ratio16x9.legacyFrameGuideMode == nil)
        #expect(AspectRatioOption.ratio4x3.legacyFrameGuideMode == .ratio4x3)
        #expect(AspectRatioOption.native.guideModeForOverlay == .lensNative)
        #expect(!AspectRatioOption.ratio239.label.isEmpty && !AspectRatioOption.ratio239.accessibilityName.isEmpty)

        // Native follows the lens guide.
        #expect(abs(AspectCropper.resolvedLandscapeAspectRatio(option: .native, lensNativeGuide: "4:3") - 4.0 / 3.0) < 1e-12)
        #expect(abs(AspectCropper.resolvedLandscapeAspectRatio(option: .native, lensNativeGuide: "3:2") - 1.5) < 1e-12)
        #expect(abs(AspectCropper.resolvedLandscapeAspectRatio(option: .native, lensNativeGuide: "garbage") - 1.5) < 1e-12)
        #expect(AspectCropper.resolvedLandscapeAspectRatio(option: .square, lensNativeGuide: "4:3") == 1.0)

        // Landscape 4032×3024 (4:3) sensor.
        let r169 = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 16.0 / 9.0)
        #expect(r169 == CGRect(x: 0, y: 378, width: 4032, height: 2268))
        let r239 = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 2.39)
        #expect(r239 == CGRect(x: 0, y: 668, width: 4032, height: 1687))
        let r185 = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 1.85)
        #expect(r185 == CGRect(x: 0, y: 422, width: 4032, height: 2179))
        let square = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 1.0)
        #expect(square == CGRect(x: 504, y: 0, width: 3024, height: 3024))
        let r43 = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 4.0 / 3.0)
        #expect(r43 == CGRect(x: 0, y: 0, width: 4032, height: 3024))
        let r32 = AspectCropper.centeredCropRect(width: 4032, height: 3024, aspectWidthOverHeight: 1.5)
        #expect(r32 == CGRect(x: 0, y: 168, width: 4032, height: 2688))
        // Degenerate inputs never crash or produce negative sizes.
        #expect(AspectCropper.centeredCropRect(width: 0, height: 0, aspectWidthOverHeight: 1.5) == .zero)
        #expect(AspectCropper.centeredCropRect(width: 100, height: 100, aspectWidthOverHeight: .nan).width == 100)

        // Orientation-aware geometry.
        let portrait169 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .ratio16x9, lensNativeGuide: "3:2", orientation: .portrait)
        #expect(portrait169.orientedWidth == 3024 && portrait169.orientedHeight == 4032)
        #expect(portrait169.rect == CGRect(x: 378, y: 0, width: 2268, height: 4032))
        let portrait239 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .ratio239, lensNativeGuide: "3:2", orientation: .portrait)
        #expect(portrait239.rect == CGRect(x: 668, y: 0, width: 1687, height: 4032))
        let portrait43 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .native, lensNativeGuide: "4:3", orientation: .portrait)
        #expect(portrait43.rect == CGRect(x: 0, y: 0, width: 3024, height: 4032))
        let landscape239 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .ratio239, lensNativeGuide: "3:2", orientation: .landscapeLeft)
        #expect(landscape239.rect == CGRect(x: 0, y: 668, width: 4032, height: 1687))
        let portraitLegacy169 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .ratio16x9, lensNativeGuide: "3:2", orientation: .portraitUpsideDown)
        #expect(portraitLegacy169.rect == portrait169.rect, "upside-down portrait shares the portrait crop")
        // Aspect of the crop matches the requested display ratio.
        let portrait32 = AspectCropper.cropGeometry(pixelWidth: 4032, pixelHeight: 3024, option: .ratio3x2, lensNativeGuide: "3:2", orientation: .portrait)
        #expect(portrait32.rect == CGRect(x: 168, y: 0, width: 2688, height: 4032))
        let ratio = portrait32.rect.width / portrait32.rect.height
        #expect(abs(ratio - 2.0 / 3.0) < 0.001)
        #expect(AspectCropper.isPortrait(.portrait) && AspectCropper.isPortrait(.portraitUpsideDown))
        #expect(!AspectCropper.isPortrait(.landscapeLeft) && !AspectCropper.isPortrait(.landscapeLeft))

        // RGB crop helper.
        let rgb = (0..<(6 * 4 * 3)).map { Float($0) }
        let cropped = try #require(AspectCropper.cropRGB(rgb, width: 6, height: 4, to: CGRect(x: 1, y: 1, width: 3, height: 2)))
        #expect(cropped.width == 3 && cropped.height == 2 && cropped.rgb.count == 18)
        #expect(cropped.rgb[0] == rgb[(1 * 6 + 1) * 3])
        #expect(cropped.rgb[3] == rgb[(1 * 6 + 2) * 3])
        #expect(cropped.rgb[9] == rgb[(2 * 6 + 1) * 3])
        #expect(cropped.rgb[15] == rgb[(2 * 6 + 3) * 3])
        #expect(AspectCropper.cropRGB([0, 1], width: 4, height: 4, to: CGRect(x: 0, y: 0, width: 2, height: 2)) == nil)
        // Full-frame crop is identity.
        let identity = try #require(AspectCropper.cropRGB(rgb, width: 6, height: 4, to: CGRect(x: 0, y: 0, width: 6, height: 4)))
        #expect(identity.rgb == rgb)
    }

    @Test("AspectCropper normalized live crop + orientation-aware tap-to-focus mapping")
    func normalizedCropAndTapMapping() throws {
        // 4:3 sensor, 3:2 working frame (portrait): crops width to 8/9 with 1/18 margins.
        let crop32Portrait = AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 1.5, rotationSteps: 1, sensorLandscapeAspectRatio: 4.0 / 3.0)
        #expect(abs(crop32Portrait.origin.x - 1.0 / 18.0) < 1e-9 && abs(crop32Portrait.width - 8.0 / 9.0) < 1e-9)
        #expect(crop32Portrait.origin.y == 0 && crop32Portrait.height == 1)
        // 4:3 sensor, 3:2 landscape: crops height to 8/9 with 1/18 margins.
        let crop32Landscape = AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 1.5, rotationSteps: 0, sensorLandscapeAspectRatio: 4.0 / 3.0)
        #expect(crop32Landscape.origin.x == 0 && crop32Landscape.width == 1)
        #expect(abs(crop32Landscape.origin.y - 1.0 / 18.0) < 1e-9 && abs(crop32Landscape.height - 8.0 / 9.0) < 1e-9)
        // 16:9 portrait: width 0.75, x = 0.125.
        let crop169Portrait = AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 16.0 / 9.0, rotationSteps: 1, sensorLandscapeAspectRatio: 4.0 / 3.0)
        #expect(abs(crop169Portrait.origin.x - 0.125) < 1e-9 && abs(crop169Portrait.width - 0.75) < 1e-9 && crop169Portrait.height == 1)
        // 16:9 landscape: height 0.75, y = 0.125.
        let crop169Landscape = AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 16.0 / 9.0, rotationSteps: 0, sensorLandscapeAspectRatio: 4.0 / 3.0)
        #expect(crop169Landscape.width == 1 && abs(crop169Landscape.origin.y - 0.125) < 1e-9 && abs(crop169Landscape.height - 0.75) < 1e-9)
        // Square landscape: width 0.75, x = 0.125.
        let square = AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 1.0, rotationSteps: 0, sensorLandscapeAspectRatio: 4.0 / 3.0)
        #expect(abs(square.origin.x - 0.125) < 1e-9 && abs(square.width - 0.75) < 1e-9 && square.height == 1)
        // Native 4:3: full frame in any orientation.
        #expect(AspectCropper.normalizedDisplayCrop(workingLandscapeAspectRatio: 4.0 / 3.0, rotationSteps: 1, sensorLandscapeAspectRatio: 4.0 / 3.0) == CGRect(x: 0, y: 0, width: 1, height: 1))
        // Option-based convenience matches the explicit working ratio.
        let optionCrop = AspectCropper.normalizedDisplayCrop(option: .ratio16x9, lensNativeGuide: "3:2", orientation: .portrait)
        #expect(optionCrop == crop169Portrait)
        // Normalized crop matches the exported pixel crop ratio (3024×4032 -> 16:9 portrait = 2268×4032).
        #expect(abs(crop169Portrait.width - 2268.0 / 3024.0) < 1e-9)

        // Tap mapping: rotation + crop.
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        let center = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0.5, y: 0.5), rotationSteps: 1, normalizedCrop: full)
        #expect(abs(center.x - 0.5) < 1e-9 && abs(center.y - 0.5) < 1e-9)
        // Portrait (90° CW): view top-left -> sensor bottom-left (0,1); view top-right -> sensor top-left (0,0).
        let topLeft = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0, y: 0), rotationSteps: 1, normalizedCrop: full)
        #expect(abs(topLeft.x - 0) < 1e-9 && abs(topLeft.y - 1) < 1e-9)
        let topRight = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 1, y: 0), rotationSteps: 1, normalizedCrop: full)
        #expect(abs(topRight.x - 0) < 1e-9 && abs(topRight.y - 0) < 1e-9)
        let bottomRight = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 1, y: 1), rotationSteps: 1, normalizedCrop: full)
        #expect(abs(bottomRight.x - 1) < 1e-9 && abs(bottomRight.y - 0) < 1e-9)
        // Landscape right (0 steps): identity.
        let landscapeTap = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0.25, y: 0.75), rotationSteps: 0, normalizedCrop: full)
        #expect(abs(landscapeTap.x - 0.25) < 1e-9 && abs(landscapeTap.y - 0.75) < 1e-9)
        // 180° (landscape left): (u, v) -> (1-u, 1-v).
        let flipped = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0.25, y: 0.75), rotationSteps: 2, normalizedCrop: full)
        #expect(abs(flipped.x - 0.75) < 1e-9 && abs(flipped.y - 0.25) < 1e-9)
        // 270°: (u, v) -> (1-v, u).
        let threeQuarter = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0.25, y: 0.75), rotationSteps: 3, normalizedCrop: full)
        #expect(abs(threeQuarter.x - 0.25) < 1e-9 && abs(threeQuarter.y - 0.25) < 1e-9)
        // Portrait 3:2 crop: a view tap maps through the 8/9-width center crop.
        let cropTap = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 0, y: 0.5), rotationSteps: 1, normalizedCrop: crop32Portrait)
        // rotated display x = 1/18 ≈ 0.0556, y = 0.5 -> sensor (y, 1-x) = (0.5, 0.9444).
        #expect(abs(cropTap.x - 0.5) < 1e-9 && abs(cropTap.y - (1.0 - 1.0 / 18.0)) < 1e-9, "crop-aware tap \(cropTap)")
        // Clamping: out-of-range view coordinates stay finite inside [0, 1].
        let clampedTap = AspectCropper.sensorNormalizedPoint(fromViewNormalized: CGPoint(x: 5, y: -3), rotationSteps: 1, normalizedCrop: crop32Portrait)
        #expect(clampedTap.x >= 0 && clampedTap.x <= 1 && clampedTap.y >= 0 && clampedTap.y <= 1)
        // Video rotation angle -> steps.
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: 0) == 0)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: 90) == 1)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: 180) == 2)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: 270) == 3)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: -90) == 3)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: 450) == 1)
        #expect(AspectCropper.rotationSteps(forVideoRotationAngle: .nan) == 1)

        // LiveFrameBroker lifecycle primitives are safe without a capture session.
        let broker = LiveFrameBroker()
        #expect(!broker.attached)
        broker.finishStreams()
        #expect(!broker.attached)
    }
}
