import CoreGraphics
import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 12A verification suite:
/// 1. `ViewfinderAssistSettings` defaults (all false) + persistence round-trip.
/// 2. Pure horizon math across Portrait / Landscape Left / Right, ±0.5° lock-in / ±1.2° unlock
///    hysteresis, and > 65° overhead fade-out.
/// 3. Motion monitor lifecycle gate (`shouldRunMotion == levelEnabled && shouldResumeCamera`).
/// 4. Live LUT 3D half-texel coordinate formula + LRU cache key/eviction + real-Metal live LUT
///    bake parity (Tri-X strictly neutral, Classic Neg / Portra 800 distinct non-identity,
///    Standard V2 remains untouched).
@Suite("Stage 12A Live Viewfinder Parity & Pro Assists")
struct Stage12AViewfinderParityAndAssistsTests {
    // MARK: - 1. Assist settings

    @Test("ViewfinderAssistSettings defaults to all false and persists round-trip")
    func assistSettingsDefaultsAndPersistence() throws {
        let suiteName = "cineglass.stage12a.assist.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultsLoaded = ViewfinderAssistSettings.load(from: defaults)
        #expect(defaultsLoaded.levelEnabled == false)
        #expect(defaultsLoaded.focusPeakingEnabled == false)
        #expect(defaultsLoaded.zebrasEnabled == false)
        #expect(defaultsLoaded == ViewfinderAssistSettings())
        for assist in ViewfinderAssistSettings.Assist.allCases {
            #expect(defaultsLoaded.isEnabled(assist) == false)
        }

        var settings = defaultsLoaded
        settings.setEnabled(true, for: .level)
        settings.toggle(.focusPeaking)
        settings.toggle(.zebras)
        ViewfinderAssistSettings.save(settings, to: defaults)

        let roundTrip = ViewfinderAssistSettings.load(from: defaults)
        #expect(roundTrip == settings)
        #expect(roundTrip.levelEnabled && roundTrip.focusPeakingEnabled && roundTrip.zebrasEnabled)
        #expect(roundTrip.isEnabled(.level) && roundTrip.isEnabled(.focusPeaking) && roundTrip.isEnabled(.zebras))

        settings.toggle(.level)
        ViewfinderAssistSettings.save(settings, to: defaults)
        let toggledOff = ViewfinderAssistSettings.load(from: defaults)
        #expect(toggledOff.levelEnabled == false)
        #expect(toggledOff.focusPeakingEnabled && toggledOff.zebrasEnabled)
    }

    // MARK: - 2. Pure horizon math

    private static func gravity(
        relativeTiltDegrees: Double,
        orientation: CameraInterfaceOrientation,
        pitchDegrees: Double = 0
    ) -> (gx: Double, gy: Double, gz: Double) {
        let rawDegrees = HorizonLevelTracker.targetTiltDegrees(for: orientation) + relativeTiltDegrees
        let raw = rawDegrees * .pi / 180.0
        let pitch = pitchDegrees * .pi / 180.0
        let horizontal = cos(pitch)
        return (
            gx: horizontal * sin(raw),
            gy: -horizontal * cos(raw),
            gz: sin(pitch)
        )
    }

    @Test("Pure horizon math: Portrait 0° / ±5°, Landscape Left/Right ±90°, hysteresis and >65° fade")
    func horizonMathAnglesHysteresisAndOverheadFade() throws {
        // Raw device-frame tilt: portrait upright = 0°, landscape level = ±90°.
        #expect(abs(HorizonLevelTracker.rawTiltDegrees(gx: 0, gy: -1)) < 1e-9)
        #expect(abs(HorizonLevelTracker.rawTiltDegrees(gx: 1, gy: 0) - 90) < 1e-9)
        #expect(abs(HorizonLevelTracker.rawTiltDegrees(gx: -1, gy: 0) + 90) < 1e-9)
        #expect(HorizonLevelTracker.rawTiltDegrees(gx: 0, gy: 0) == 0)

        for tilt in [5.0, -5.0] {
            let g = Self.gravity(relativeTiltDegrees: tilt, orientation: .portrait)
            let raw = HorizonLevelTracker.rawTiltDegrees(gx: g.gx, gy: g.gy)
            #expect(abs(raw - tilt) < 1e-6)
            #expect(abs(HorizonLevelTracker.relativeTiltDegrees(rawTiltDegrees: raw, orientation: .portrait) - tilt) < 1e-6)
        }

        // Landscape Left target +90°, Landscape Right target -90°; level reads 0° relative.
        for orientation in [CameraInterfaceOrientation.landscapeLeft, .landscapeRight] {
            let g = Self.gravity(relativeTiltDegrees: 0, orientation: orientation)
            let raw = HorizonLevelTracker.rawTiltDegrees(gx: g.gx, gy: g.gy)
            let expected = orientation == .landscapeLeft ? 90.0 : -90.0
            #expect(abs(raw - expected) < 1e-6, "\(orientation.rawValue) raw \(raw) expected \(expected)")
            #expect(abs(HorizonLevelTracker.relativeTiltDegrees(rawTiltDegrees: raw, orientation: orientation)) < 1e-6)
            var tracker = HorizonLevelTracker()
            let reading = tracker.update(gx: g.gx, gy: g.gy, gz: g.gz, orientation: orientation)
            #expect(reading.isLevel)
            #expect(reading.lockInEvent)
            #expect(abs(reading.relativeTiltDegrees) < 1e-6)
        }

        // Hysteresis: lock at ±0.5°, stay locked until ±1.2°, unlock then re-lock only at ±0.5°.
        var tracker = HorizonLevelTracker()
        func feed(_ relative: Double, pitch: Double = 0) -> HorizonLevelReading {
            let g = Self.gravity(relativeTiltDegrees: relative, orientation: .portrait, pitchDegrees: pitch)
            return tracker.update(gx: g.gx, gy: g.gy, gz: g.gz, orientation: .portrait)
        }
        let lockIn = feed(0.5)
        #expect(lockIn.isLevel && lockIn.lockInEvent, "exact +0.5° should lock in once")
        let stillLocked = feed(0.3)
        #expect(stillLocked.isLevel && !stillLocked.lockInEvent, "no repeat haptic while locked")
        let between = feed(0.9)
        #expect(between.isLevel, "0.9° stays locked inside ±1.2° unlock hysteresis")
        let stillBetween = feed(-1.1)
        #expect(stillBetween.isLevel && !stillBetween.lockInEvent)
        let unlock = feed(1.2)
        #expect(!unlock.isLevel && !unlock.lockInEvent, "exact +1.2° unlocks")
        let unlockedMid = feed(0.9)
        #expect(!unlockedMid.isLevel, "0.9° must not re-lock before ±0.5°")
        let relock = feed(-0.5)
        #expect(relock.isLevel && relock.lockInEvent, "re-lock at -0.5° fires one new haptic")
        let quiet = feed(-0.1)
        #expect(quiet.isLevel && !quiet.lockInEvent)

        // Overhead / tabletop fade-out past 65° pitch.
        var overheadTracker = HorizonLevelTracker()
        let uprightG = Self.gravity(relativeTiltDegrees: 0, orientation: .portrait, pitchDegrees: 0)
        let upright = overheadTracker.update(
            gx: uprightG.gx, gy: uprightG.gy, gz: uprightG.gz, orientation: .portrait
        )
        #expect(abs(upright.pitchDegrees) < 1e-6)
        #expect(abs(upright.opacity - 1) < 1e-6)
        #expect(upright.isVisible)

        var hiddenTracker = HorizonLevelTracker()
        let overheadG = Self.gravity(relativeTiltDegrees: 0, orientation: .portrait, pitchDegrees: 70)
        let overhead = hiddenTracker.update(
            gx: overheadG.gx, gy: overheadG.gy, gz: overheadG.gz, orientation: .portrait
        )
        #expect(abs(overhead.pitchDegrees - 70) < 1e-5)
        #expect(overhead.opacity == 0)
        #expect(!overhead.isVisible)
        #expect(!overhead.lockInEvent, "hidden overhead reading must not fire a haptic")

        let threshold = HorizonLevelTracker.overlayOpacity(pitchDegrees: 65)
        #expect(threshold == 0)
        #expect(HorizonLevelTracker.overlayOpacity(pitchDegrees: 66) == 0)
        #expect(HorizonLevelTracker.overlayOpacity(pitchDegrees: 58) == 1)
    }

    // MARK: - 3. Motion monitor lifecycle gate

    @Test("Motion monitor lifecycle gate equals levelEnabled && shouldResumeCamera")
    @MainActor
    func motionMonitorLifecycleGate() {
        for levelEnabled in [false, true] {
            for shouldResumeCamera in [false, true] {
                let expected = levelEnabled && shouldResumeCamera
                #expect(
                    HorizonLevelMonitor.shouldRunMotion(
                        levelEnabled: levelEnabled,
                        shouldResumeCamera: shouldResumeCamera
                    ) == expected
                )
            }
        }

        let monitor = HorizonLevelMonitor()
        monitor.update(isLevelEnabled: false, shouldResumeCamera: true, orientation: .portrait)
        #expect(!monitor.isRunning)
        #expect(monitor.reading == .hidden)
        monitor.update(isLevelEnabled: true, shouldResumeCamera: false, orientation: .landscapeLeft)
        #expect(!monitor.isRunning)
        #expect(monitor.reading == .hidden)
        monitor.stop()
        #expect(!monitor.isRunning)
    }

    // MARK: - 4. Live LUT coordinate, LRU cache, real-Metal parity

    @Test("Live LUT half-texel coordinate formula keeps endpoints exact and 0.5 at mid-gray")
    func halfTexelCoordinateFormula() {
        let zero = LivePreviewUniforms.halfTexelLUTCoordinate(rgb: SIMD3<Float>(0, 0, 0))
        let one = LivePreviewUniforms.halfTexelLUTCoordinate(rgb: SIMD3<Float>(1, 1, 1))
        let mid = LivePreviewUniforms.halfTexelLUTCoordinate(rgb: SIMD3<Float>(0.5, 0.5, 0.5))
        #expect(abs(zero.x - 0.5 / 33.0) < 1e-7)
        #expect(abs(one.x - 32.5 / 33.0) < 1e-7)
        #expect(abs(mid.x - 0.5) < 1e-7)
        for channel in 0..<3 {
            #expect(abs(zero[channel] - 0.5 / 33.0) < 1e-7)
            #expect(abs(one[channel] - 32.5 / 33.0) < 1e-7)
        }
        let quarter = LivePreviewUniforms.halfTexelLUTCoordinate(rgb: SIMD3<Float>(0.25, 0.5, 0.75))
        #expect(abs(quarter.x - (0.5 + 0.25 * 32.0) / 33.0) < 1e-7)
        #expect(abs(quarter.y - (0.5 + 0.5 * 32.0) / 33.0) < 1e-7)
        #expect(abs(quarter.z - (0.5 + 0.75 * 32.0) / 33.0) < 1e-7)
        // Out-of-range inputs clamp to the exact lattice endpoints.
        let clamped = LivePreviewUniforms.halfTexelLUTCoordinate(rgb: SIMD3<Float>(-1, 2, .nan))
        #expect(abs(clamped.x - 0.5 / 33.0) < 1e-7)
        #expect(abs(clamped.y - 32.5 / 33.0) < 1e-7)
        #expect(abs(clamped.z - 0.5 / 33.0) < 1e-7)
        // Phase byte stays in the 0...255 range.
        #expect(LivePreviewUniforms.zebraPhaseByte(timeSeconds: -1) <= 255)
        #expect(LivePreviewUniforms.zebraPhaseByte(timeSeconds: 1.234) <= 255)
    }

    @Test("Live LUT LRU cache evicts least-recently-used entries and respects key signature")
    func lruCacheKeyAndEviction() throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let stock = try #require(catalog.first { $0.id == "fuji_classic_neg" })
        let base = LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: LabTimingOverrides())
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: LabTimingOverrides()) == base)
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v4, overrides: LabTimingOverrides()) != base)
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v2, overrides: LabTimingOverrides()) != base)
        var lights = LabTimingOverrides()
        lights.printerLightsRGB = SIMD3<Float>(30, 25, 20)
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: lights) != base)
        var contrast = LabTimingOverrides()
        contrast.printContrast = 1.25
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: contrast) != base)
        var exposure = LabTimingOverrides()
        exposure.negativeExposureEV = 0.5
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: exposure) != base)
        var saturation = LabTimingOverrides()
        saturation.saturation = 0.75
        #expect(LiveSpectralLUTKey(stock: stock, engine: .v3, overrides: saturation) != base)

        let cost = LiveSpectralLUTData.byteSize
        #expect(cost == 33 * 33 * 33 * 4 * 2)
        #expect(LiveSpectralLUTCachePolicy.maxEntries == 8)
        #expect(LiveSpectralLUTCachePolicy.maxEntries * cost <= LiveSpectralLUTCachePolicy.maxCachedBytes)

        var cache = LiveLUTLRUCache<Int, String>(
            maxEntries: LiveSpectralLUTCachePolicy.maxEntries,
            maxCostBytes: LiveSpectralLUTCachePolicy.maxCachedBytes
        )
        for key in 0..<8 {
            cache.insert("value-\(key)", forKey: key, costBytes: cost)
        }
        #expect(cache.count == 8)
        #expect(cache.totalCostBytes == 8 * cost)
        // Touch key 0 so key 1 becomes the least-recently-used entry.
        #expect(cache.value(forKey: 0) == "value-0")
        cache.insert("value-8", forKey: 8, costBytes: cost)
        #expect(cache.count == 8)
        #expect(cache.totalCostBytes == 8 * cost)
        #expect(cache.value(forKey: 1) == nil, "LRU entry 1 should be evicted")
        #expect(cache.value(forKey: 0) == "value-0", "recently touched entry 0 survives")
        #expect(cache.value(forKey: 8) == "value-8")

        // Byte-cost ceiling evicts older entries even before maxEntries is reached.
        var small = LiveLUTLRUCache<Int, Int>(maxEntries: 4, maxCostBytes: 250)
        small.insert(1, forKey: 1, costBytes: 100)
        small.insert(2, forKey: 2, costBytes: 100)
        small.insert(3, forKey: 3, costBytes: 100)
        #expect(small.count == 2)
        #expect(small.value(forKey: 1) == nil)
        #expect(small.value(forKey: 2) == 2 && small.value(forKey: 3) == 3)
        small.insert(4, forKey: 4, costBytes: 300)
        #expect(small.count == 2, "oversized single entry is not stored")
        small.removeAll()
        #expect(small.count == 0 && small.totalCostBytes == 0)
    }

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
    private static func makeYTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        y: [UInt8]
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let ok: Bool = y.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width
            )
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
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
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
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 2
            )
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeGlowTexture(device: MTLDevice, width: Int = 4, height: Int = 4) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let zeros = [UInt16](repeating: 0, count: width * height * 4)
        let ok: Bool = zeros.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride
            )
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeOutputTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    @MainActor
    private static func runLiveKernel(
        device: MTLDevice,
        queue: MTLCommandQueue,
        library: MTLLibrary,
        yTexture: MTLTexture,
        cbcrTexture: MTLTexture,
        glowTexture: MTLTexture,
        lutTexture: MTLTexture,
        configuration: LivePreviewConfiguration,
        zebraPhase: UInt32 = 0
    ) throws -> [Float] {
        let function = try #require(library.makeFunction(name: "liveViewfinderTestKernel"))
        let pso = try device.makeComputePipelineState(function: function)
        let width = yTexture.width
        let height = yTexture.height
        let output = try makeOutputTexture(device: device, width: width, height: height)
        var uniforms = LivePreviewUniforms.make(
            configuration: configuration,
            drawableWidth: width,
            drawableHeight: height,
            sourceWidth: width,
            sourceHeight: height,
            fullRange: true,
            zebraPhase: zebraPhase
        )
        let depthDummy = try makeGlowTexture(device: device, width: 1, height: 1)
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pso)
        encoder.setTexture(yTexture, index: 0)
        encoder.setTexture(cbcrTexture, index: 1)
        encoder.setTexture(glowTexture, index: 2)
        encoder.setTexture(output, index: 3)
        encoder.setTexture(lutTexture, index: 4)
        encoder.setTexture(depthDummy, index: 5)
        encoder.setBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        let tgWidth = 8
        let tgHeight = 8
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + tgWidth - 1) / tgWidth, height: (height + tgHeight - 1) / tgHeight, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        )
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return try #require(FilmPipelineEngine.readRGBAHalfFloat(from: output))
    }

    private static func cleanConfig(stock: FilmStockProfile, engine: FilmEngineVersion) -> LivePreviewConfiguration {
        var config = LivePreviewConfiguration.make(
            processingMode: .nativeFilm,
            rotationSteps: 0,
            focusPeaking: false,
            lens: nil,
            aspectOption: .ratio4x3,
            orientation: .landscapeRight,
            stock: stock,
            targetFocalLength35mm: 35,
            physicalCameraBaseFocalMm: 24,
            filmLab: FilmLabSettings(),
            filmEngine: engine
        )
        config.vignette = 0
        config.tintRGB = SIMD3<Float>(1, 1, 1)
        config.tintStrength = 0
        config.glareStrength = 0
        config.distortionK1 = 0
        config.halationStrength = 0
        config.grainStrength = 0
        config.workingAspectRatio = 4.0 / 3.0
        config.filmOverrides = LabTimingOverrides(grainEnabled: false)
        return config
    }

    private static func halfFloatRGB(from data: LiveSpectralLUTData, index: Int) -> SIMD3<Float> {
        let base = index * 4
        return SIMD3<Float>(
            Float(Float16(bitPattern: data.halfBits[base])),
            Float(Float16(bitPattern: data.halfBits[base + 1])),
            Float(Float16(bitPattern: data.halfBits[base + 2]))
        )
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

    @Test("Real-Metal live LUT bake: Tri-X neutral, Classic Neg/Portra 800 distinct non-identity, V2 untouched")
    @MainActor
    func realMetalLiveSpectralLUTBakeParity() async throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let triX = try #require(catalog.first { $0.id == "kodak_trix_400" })
        let classicNeg = try #require(catalog.first { $0.id == "fuji_classic_neg" })
        let portra800 = try #require(catalog.first { $0.id == "kodak_portra_800" })

        let baker = LiveSpectralLUTBaker()
        let triData = try await baker.bake(stock: triX, engine: .v3)
        #expect(triData.dimension == 33)
        #expect(triData.halfBits.count == 35_937 * 4)

        // (a) Tri-X 3D LUT is strictly neutral R == G == B across all 35,937 entries.
        var maxTriSpread = 0.0
        var maxTriIdentityDiff = 0.0
        for index in 0..<35_937 {
            let base = index * 4
            let rBits = triData.halfBits[base]
            let gBits = triData.halfBits[base + 1]
            let bBits = triData.halfBits[base + 2]
            #expect(rBits == gBits && gBits == bBits, "Tri-X LUT entry \(index) not strictly neutral")
            let rgb = Self.halfFloatRGB(from: triData, index: index)
            maxTriSpread = max(maxTriSpread, Double(max(abs(rgb.x - rgb.y), max(abs(rgb.y - rgb.z), abs(rgb.x - rgb.z)))))
            let b = index / 1089
            let g = (index / 33) % 33
            let r = index % 33
            let identity = SIMD3<Float>(Float(r) / 32.0, Float(g) / 32.0, Float(b) / 32.0)
            for channel in 0..<3 {
                maxTriIdentityDiff = max(maxTriIdentityDiff, Double(abs(rgb[channel] - identity[channel])))
            }
        }
        #expect(maxTriSpread == 0)
        #expect(maxTriIdentityDiff > 0.1, "Tri-X LUT collapsed to identity: \(maxTriIdentityDiff)")

        // (b) Classic Neg and Portra 800 produce distinct non-identity 3D LUTs.
        let cnData = try await baker.bake(stock: classicNeg, engine: .v3)
        let p800Data = try await baker.bake(stock: portra800, engine: .v3)
        #expect(cnData.halfBits.count == 35_937 * 4)
        #expect(p800Data.halfBits.count == 35_937 * 4)
        var cnIdentityDiff = 0.0
        var p800IdentityDiff = 0.0
        var cnVsP800 = 0.0
        for index in 0..<35_937 {
            let cn = Self.halfFloatRGB(from: cnData, index: index)
            let p800 = Self.halfFloatRGB(from: p800Data, index: index)
            let b = index / 1089
            let g = (index / 33) % 33
            let r = index % 33
            let identity = SIMD3<Float>(Float(r) / 32.0, Float(g) / 32.0, Float(b) / 32.0)
            for channel in 0..<3 {
                cnIdentityDiff = max(cnIdentityDiff, Double(abs(cn[channel] - identity[channel])))
                p800IdentityDiff = max(p800IdentityDiff, Double(abs(p800[channel] - identity[channel])))
                cnVsP800 = max(cnVsP800, Double(abs(cn[channel] - p800[channel])))
            }
        }
        #expect(cnIdentityDiff > 0.1, "Classic Neg live LUT collapsed to identity: \(cnIdentityDiff)")
        #expect(p800IdentityDiff > 0.1, "Portra 800 live LUT collapsed to identity: \(p800IdentityDiff)")
        #expect(cnVsP800 > 0.05, "Classic Neg and Portra 800 live LUTs collapsed together: \(cnVsP800)")

        // (c) Real-Metal live shader sampling of the Spectral LUTs (Display P3 target flag):
        // Tri-X stays neutral even on a strongly colored YCbCr frame; Classic Neg vs Portra 800
        // differ visibly through the live kernel.
        let (device, queue, library) = try Self.makeDeviceAssets()
        let width = 32
        let height = 24
        let yTexture = try Self.makeYTexture(
            device: device, width: width, height: height,
            y: [UInt8](repeating: 128, count: width * height)
        )
        let cbcrTexture = try Self.makeCbCrTexture(
            device: device, lumaWidth: width, lumaHeight: height, cb: 104, cr: 158
        )
        let glow = try Self.makeGlowTexture(device: device)

        let triTexture = try #require(LiveFilmLUTTextureFactory.makeTexture(device: device, data: triData))
        let cnTexture = try #require(LiveFilmLUTTextureFactory.makeTexture(device: device, data: cnData))
        let p800Texture = try #require(LiveFilmLUTTextureFactory.makeTexture(device: device, data: p800Data))

        let triConfig = Self.cleanConfig(stock: triX, engine: .v3)
        #expect(triConfig.usesSpectralLUT)
        let triUniforms = LivePreviewUniforms.make(
            configuration: triConfig,
            drawableWidth: width,
            drawableHeight: height,
            sourceWidth: width,
            sourceHeight: height
        )
        #expect((triUniforms.meta.z & 2) != 0, "film LUT flag set")
        #expect((triUniforms.meta.z & 128) != 0, "Spectral P3 LUT flag set")
        let triOutput = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            lutTexture: triTexture, configuration: triConfig
        )
        var liveTriSpread: Float = 0
        for index in 0..<(width * height) {
            let r = triOutput[index * 4]
            let g = triOutput[index * 4 + 1]
            let b = triOutput[index * 4 + 2]
            liveTriSpread = max(liveTriSpread, max(abs(r - g), max(abs(g - b), abs(r - b))))
        }
        #expect(liveTriSpread < 0.002, "Tri-X live preview not neutral: \(liveTriSpread)")

        let cnOutput = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            lutTexture: cnTexture, configuration: Self.cleanConfig(stock: classicNeg, engine: .v3)
        )
        let p800Output = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: yTexture, cbcrTexture: cbcrTexture, glowTexture: glow,
            lutTexture: p800Texture, configuration: Self.cleanConfig(stock: portra800, engine: .v3)
        )
        let cnMean = Self.meanRGB(cnOutput)
        let p800Mean = Self.meanRGB(p800Output)
        let liveDiff = abs(cnMean.x - p800Mean.x) + abs(cnMean.y - p800Mean.y) + abs(cnMean.z - p800Mean.z)
        #expect(liveDiff > 0.02, "Classic Neg vs Portra 800 live preview too similar: \(liveDiff)")

        // (d) Standard V2 remains untouched: no Spectral flag, V2 LUT flag still set, V2 baker
        // still returns a 33³ half-float payload.
        let v2Config = Self.cleanConfig(stock: classicNeg, engine: .v2)
        #expect(!v2Config.usesSpectralLUT)
        #expect(v2Config.usesFilmLUT)
        let v2Uniforms = LivePreviewUniforms.make(
            configuration: v2Config,
            drawableWidth: width,
            drawableHeight: height,
            sourceWidth: width,
            sourceHeight: height
        )
        #expect((v2Uniforms.meta.z & 2) != 0)
        #expect((v2Uniforms.meta.z & 128) == 0)
        let v2Data = LiveFilmLUTBaker.bakeSync(stock: classicNeg, overrides: v2Config.filmOverrides)
        #expect(v2Data.dimension == 33)
        #expect(v2Data.halfBits.count == 35_937 * 4)

        // Texture cache stores and clears cleanly (memory-warning path).
        let triKey = LiveSpectralLUTKey(stock: triX, engine: .v3, overrides: triConfig.filmOverrides)
        LiveSpectralLUTTextureCache.shared.removeAll()
        LiveSpectralLUTTextureCache.shared.store(triTexture, for: triKey)
        #expect(LiveSpectralLUTTextureCache.shared.count == 1)
        #expect(LiveSpectralLUTTextureCache.shared.texture(for: triKey) === triTexture)
        LiveSpectralLUTTextureCache.shared.removeAll()
        #expect(LiveSpectralLUTTextureCache.shared.count == 0)
        #expect(LiveSpectralLUTTextureCache.shared.texture(for: triKey) == nil)
    }

    @Test("Real-Metal preview-only zebras hatch clipped highlights only and stay off for mid-gray")
    @MainActor
    func realMetalPreviewOnlyZebras() throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let width = 32
        let height = 24
        let identity = try #require(
            LiveFilmLUTTextureFactory.makeTexture(device: device, data: LiveFilmLUTBaker.identityData())
        )
        let glow = try Self.makeGlowTexture(device: device)

        func zebraConfig(enabled: Bool, reduceMotion: Bool) -> LivePreviewConfiguration {
            var config = LivePreviewConfiguration.make(
                processingMode: .appleProRAW,
                rotationSteps: 0,
                focusPeaking: false,
                lens: nil,
                aspectOption: .ratio4x3,
                orientation: .landscapeRight,
                stock: nil,
                filmEngine: .v2,
                filmNone: true
            )
            config.vignette = 0
            config.tintStrength = 0
            config.glareStrength = 0
            config.halationStrength = 0
            config.contrast = 1.0
            config.workingAspectRatio = 4.0 / 3.0
            config.zebrasEnabled = enabled
            config.zebrasReduceMotion = reduceMotion
            return config
        }

        // Clipped white frame: zebras must alter pixels only when enabled.
        let whiteY = try Self.makeYTexture(
            device: device, width: width, height: height,
            y: [UInt8](repeating: 255, count: width * height)
        )
        let neutralChroma = try Self.makeCbCrTexture(
            device: device, lumaWidth: width, lumaHeight: height, cb: 128, cr: 128
        )
        let whiteOff = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: whiteY, cbcrTexture: neutralChroma, glowTexture: glow,
            lutTexture: identity, configuration: zebraConfig(enabled: false, reduceMotion: false)
        )
        let whiteOn = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: whiteY, cbcrTexture: neutralChroma, glowTexture: glow,
            lutTexture: identity, configuration: zebraConfig(enabled: true, reduceMotion: true)
        )
        let whiteOnPhaseShift = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: whiteY, cbcrTexture: neutralChroma, glowTexture: glow,
            lutTexture: identity, configuration: zebraConfig(enabled: true, reduceMotion: true),
            zebraPhase: 128
        )
        // Reduce Motion ignores the phase byte (static hatch).
        #expect(whiteOn == whiteOnPhaseShift)
        #expect(whiteOn != whiteOff)
        // Crisp 45° bands alternate amber (R > B) and darkened pixels.
        let p0 = SIMD3<Float>(whiteOff[0], whiteOff[1], whiteOff[2])
        var sawAmberBand = false
        var sawDarkBand = false
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let rgb = SIMD3<Float>(whiteOn[idx], whiteOn[idx + 1], whiteOn[idx + 2])
                let stripe = ((Float(x + y) / 8.0).truncatingRemainder(dividingBy: 1.0) + 1.0)
                    .truncatingRemainder(dividingBy: 1.0)
                if stripe >= 0.5 {
                    #expect(rgb.x > rgb.z, "amber zebra band should be warm at (\(x),\(y)): \(rgb)")
                    sawAmberBand = true
                } else {
                    #expect(rgb.x < p0.x - 0.02, "dark zebra band should darken at (\(x),\(y)): \(rgb) vs \(p0)")
                    sawDarkBand = true
                }
            }
        }
        #expect(sawAmberBand && sawDarkBand)

        // Mid-gray frame is below the 0.95 pre-LUT clip threshold: zebras leave it untouched.
        let grayY = try Self.makeYTexture(
            device: device, width: width, height: height,
            y: [UInt8](repeating: 128, count: width * height)
        )
        let grayOff = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: grayY, cbcrTexture: neutralChroma, glowTexture: glow,
            lutTexture: identity, configuration: zebraConfig(enabled: false, reduceMotion: false)
        )
        let grayOn = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: grayY, cbcrTexture: neutralChroma, glowTexture: glow,
            lutTexture: identity, configuration: zebraConfig(enabled: true, reduceMotion: false)
        )
        #expect(grayOn == grayOff)
    }
}
