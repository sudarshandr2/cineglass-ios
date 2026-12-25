import Foundation
import Metal
import simd

/// Errors thrown by `PhotochemicalEngine`.
enum PhotochemicalEngineError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case commandQueueUnavailable
    case missingKernel(String)
    case pipelineCreationFailed(String)
    case invalidInput(String)
    case textureAllocationFailed
    case commandBufferFailed
    case encoderUnavailable
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a photochemical command queue."
        case .missingKernel(let name): "Missing photochemical Metal kernel: \(name)"
        case .pipelineCreationFailed(let detail): "Photochemical pipeline creation failed: \(detail)"
        case .invalidInput(let detail): "Invalid photochemical input: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a photochemical transient texture."
        case .commandBufferFailed: "Metal could not allocate a photochemical command buffer."
        case .encoderUnavailable: "Metal could not create a photochemical compute encoder."
        case .renderFailed: "The photochemical GPU command buffer did not complete."
        }
    }
}

/// Photochemical engine configuration (scanner, inspection mode, timing, structure).
struct PhotochemicalConfig: Sendable, Equatable {
    var scanner: ScannerProfile = .stockDefault
    var inspection: NegativeInspectionMode = .positive
    var exposureEV: Float = 0.0
    var contrast: Float = 1.0
    var grainScale: Float = 1.0
    var structuralMTFEnabled: Bool = true
    var paperTone: Float = 0.35
    var viewGamma: Float = 2.2
    var logEReference: Float = 0.0
    var isoGain: Float = 1.0
    var seed: UInt32 = 1337

    init() {}
}

/// 16-byte-aligned photochemical uniform block (144 bytes) mirrored in
/// `Shaders/PhotochemicalStages.metal` (`struct PhotochemicalUniforms`).
struct PhotochemicalUniforms: Sendable, Equatable {
    var exposure: SIMD4<Float>
    var curve: SIMD4<Float>
    var dMin: SIMD4<Float>
    var dMax: SIMD4<Float>
    var maskD0: SIMD4<Float>
    var baseFog: SIMD4<Float>
    var grain: SIMD4<Float>
    var scanner: SIMD4<Float>
    var dims: SIMD4<UInt32>

    /// Builds the ABI block for a stock + config + inspection mode.
    static func make(
        stock: FilmStockProfile,
        config: PhotochemicalConfig,
        inspection: NegativeInspectionMode = .positive
    ) -> PhotochemicalUniforms {
        let process = stock.resolvedProcessType
        let iso = Float(stock.resolvedISO)
        let isoScale = Float(min(max(0.55 + 0.45 * (stock.resolvedISO / 400.0), 0.5), 2.0))
        let sigmaPx = Float(stock.resolvedStructuralMTFSigma) * isoScale * 1.6

        let gammaArray = stock.negativeCurve.gammaRGB.count == 3 ? stock.negativeCurve.gammaRGB : [0.60, 0.60, 0.60]
        let dMinArray = stock.negativeCurve.dMinRGB.count == 3 ? stock.negativeCurve.dMinRGB : [0.16, 0.15, 0.19]
        let dMaxArray = stock.negativeCurve.dMaxRGB.count == 3 ? stock.negativeCurve.dMaxRGB : [2.52, 2.56, 2.60]
        var gamma = SIMD3<Float>(Float(gammaArray[0]), Float(gammaArray[1]), Float(gammaArray[2]))
        var dMin = SIMD3<Float>(Float(dMinArray[0]), Float(dMinArray[1]), Float(dMinArray[2]))
        var dMax = SIMD3<Float>(Float(dMaxArray[0]), Float(dMaxArray[1]), Float(dMaxArray[2]))
        if process == .blackAndWhite {
            let g = Float(max(gammaArray[0], 0.3))
            gamma = SIMD3(repeating: g)
            dMin = SIMD3(repeating: Float(dMinArray[0]))
            dMax = SIMD3(repeating: Float(dMaxArray[0]))
        }

        // C-41 integral orange mask is present only for colour negative stocks. E-6 slides and
        // silver gelatin B&W carry zero mask density.
        let orangeMask: OrangeMask? = process == .colorNegative ? stock.resolvedOrangeMask : nil
        let maskD0 = orangeMask?.dMask0RGB ?? [0.0, 0.0, 0.0]
        let kappa = orangeMask?.kappa ?? 0.0
        let base = orangeMask?.dBaseRGB ?? [0.04, 0.04, 0.04]
        let maskVector = SIMD3<Float>(
            Float(maskD0.count == 3 ? maskD0[0] : 0.0),
            Float(maskD0.count == 3 ? maskD0[1] : 0.0),
            Float(maskD0.count == 3 ? maskD0[2] : 0.0)
        )
        let baseVector = SIMD3<Float>(
            Float(base.count == 3 ? base[0] : 0.04),
            Float(base.count == 3 ? base[1] : 0.04),
            Float(base.count == 3 ? base[2] : 0.04)
        )

        let grainSigma = stock.grain.sigmaRGB
        let avgGrain = grainSigma.isEmpty ? 0.006 : grainSigma.reduce(0, +) / Double(grainSigma.count)
        let grainAmplitude = Float(avgGrain) * 3.0 * max(config.grainScale, 0.0)
        let clump = Float(max(stock.grain.clumpSigmaPx, 0.5))

        let processRatio: Float
        switch process {
        case .colorNegative: processRatio = 0.0
        case .e6Slide: processRatio = 1.0
        case .blackAndWhite: processRatio = 2.0
        }

        return PhotochemicalUniforms(
            exposure: SIMD4<Float>(config.exposureEV, config.contrast, sigmaPx, iso),
            curve: SIMD4<Float>(gamma.x, gamma.y, gamma.z, processRatio),
            dMin: SIMD4<Float>(dMin.x, dMin.y, dMin.z, config.grainScale),
            dMax: SIMD4<Float>(dMax.x, dMax.y, dMax.z, config.paperTone),
            maskD0: SIMD4<Float>(maskVector.x, maskVector.y, maskVector.z, Float(kappa)),
            baseFog: SIMD4<Float>(baseVector.x, baseVector.y, baseVector.z, 0),
            grain: SIMD4<Float>(grainAmplitude, clump, Float(config.seed), config.isoGain),
            scanner: SIMD4<Float>(
                Float(config.scanner.scannerIndex),
                Float(inspection.scannerInspectionIndex),
                config.logEReference,
                config.viewGamma
            ),
            dims: SIMD4<UInt32>(0, 0, 0, 0)
        )
    }
}

/// Render output of the photochemical engine: display-encoded sRGB floats (`0...1`, row-major RGB).
struct PhotochemicalInspection: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Scanned positive image.
    let positive: [Float]
    /// Orange-masked negative view (present for `.negative` and `.triptychOriginalNegativePositive`).
    let negative: [Float]?
    /// Original neutral scene frame (present for `.triptychOriginalNegativePositive`).
    let original: [Float]?

    /// Mean RGB of the positive scan (helper for tests / telemetry).
    func meanPositiveRGB() -> SIMD3<Float> {
        Self.meanRGB(positive)
    }

    /// Mean RGB of the negative view, when rendered.
    func meanNegativeRGB() -> SIMD3<Float>? {
        negative.map(Self.meanRGB)
    }

    /// Mean RGB of the original frame, when rendered.
    func meanOriginalRGB() -> SIMD3<Float>? {
        original.map(Self.meanRGB)
    }

    static func meanRGB(_ rgb: [Float]) -> SIMD3<Float> {
        let pixelCount = rgb.count / 3
        guard pixelCount > 0 else { return .zero }
        var sum = SIMD3<Float>.zero
        for index in 0..<pixelCount {
            sum += SIMD3<Float>(rgb[index * 3], rgb[index * 3 + 1], rgb[index * 3 + 2])
        }
        return sum / Float(pixelCount)
    }
}

/// Real-Metal Expose -> Orange-Masked Negative -> Virtual Scanner engine (Stage 9B).
///
/// Extends Film V2 additively: Film V2's 15-step pipeline and its golden vectors are untouched;
/// this engine evaluates the true 3-stage photochemical model (structural-MTF exposure diffusion,
/// H&D characteristic curves, integral C-41 orange coupler mask `T_neg = 10^-(D_base + D_img +
/// D_mask)`, rebate-referenced scanner inversion with switchable `ScannerProfile`, E-6 direct
/// positive slides with zero mask, panchromatic silver B&W + paper tone, and negative inspection).
actor PhotochemicalEngine {
    static let shared: PhotochemicalEngine? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() ?? (try? device.makeDefaultLibrary(bundle: .main)) else {
            return nil
        }
        return try? PhotochemicalEngine(device: device, commandQueue: queue, library: library)
    }()

    static let structuralMTFKernel = "photochemicalStructuralMTFKernel"
    static let developKernel = "photochemicalDevelopKernel"
    static let scannerKernel = "photochemicalScannerKernel"
    static let kernelNames: [String] = [structuralMTFKernel, developKernel, scannerKernel]

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let structuralPSO: MTLComputePipelineState
    private let developPSO: MTLComputePipelineState
    private let scannerPSO: MTLComputePipelineState

    init(device: MTLDevice, commandQueue: MTLCommandQueue, library: MTLLibrary) throws {
        func makePSO(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw PhotochemicalEngineError.missingKernel(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw PhotochemicalEngineError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.device = device
        self.commandQueue = commandQueue
        self.structuralPSO = try makePSO(Self.structuralMTFKernel)
        self.developPSO = try makePSO(Self.developKernel)
        self.scannerPSO = try makePSO(Self.scannerKernel)
    }

    /// Evaluates the 3-stage photochemical model on a scene-linear RGB image (`0...~8`).
    func render(
        linearRGB: [Float],
        width: Int,
        height: Int,
        stock: FilmStockProfile,
        config: PhotochemicalConfig = PhotochemicalConfig()
    ) async throws -> PhotochemicalInspection {
        guard width > 0, height > 0, linearRGB.count >= width * height * 3 else {
            throw PhotochemicalEngineError.invalidInput("linearRGB must contain width*height*3 floats.")
        }
        let pixelCount = width * height
        var rgba = [Float](repeating: 1.0, count: pixelCount * 4)
        for index in 0..<pixelCount {
            rgba[index * 4] = linearRGB[index * 3]
            rgba[index * 4 + 1] = linearRGB[index * 3 + 1]
            rgba[index * 4 + 2] = linearRGB[index * 3 + 2]
        }

        let inputTex = try makeTexture(width: width, height: height, format: .rgba32Float, shared: true)
        fill(rgba, into: inputTex, width: width, height: height)
        let structuralA = try makeTexture(width: width, height: height, format: .rgba32Float, shared: false)
        let structuralB = try makeTexture(width: width, height: height, format: .rgba32Float, shared: false)
        let negativeTex = try makeTexture(width: width, height: height, format: .rgba32Float, shared: false)
        let positiveTex = try makeTexture(width: width, height: height, format: .rgba16Float, shared: true)
        let negativeViewTex: MTLTexture? = config.inspection == .positive
            ? nil
            : try makeTexture(width: width, height: height, format: .rgba16Float, shared: true)
        let originalTex: MTLTexture? = config.inspection == .triptychOriginalNegativePositive
            ? try makeTexture(width: width, height: height, format: .rgba16Float, shared: true)
            : nil

        var uniforms = PhotochemicalUniforms.make(stock: stock, config: config, inspection: .positive)
        uniforms.dims = SIMD4<UInt32>(UInt32(clamping: width), UInt32(clamping: height), 0, 0)

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw PhotochemicalEngineError.commandBufferFailed
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw PhotochemicalEngineError.encoderUnavailable
        }

        // 1. Exposure-formed structural MTF diffusion (H then V 9-tap Gaussian).
        let process = stock.resolvedProcessType
        let useStructural = config.structuralMTFEnabled && process != .blackAndWhite && uniforms.exposure.z > 0.05
        var developInput = inputTex
        if useStructural {
            encodeStructural(encoder, src: inputTex, dst: structuralA, uniforms: &uniforms, axis: SIMD2<Int32>(1, 0), width: width, height: height)
            encoder.memoryBarrier(scope: .textures)
            encodeStructural(encoder, src: structuralA, dst: structuralB, uniforms: &uniforms, axis: SIMD2<Int32>(0, 1), width: width, height: height)
            encoder.memoryBarrier(scope: .textures)
            developInput = structuralB
        }

        // 2. Exposure curves + sqrt(D) grain + orange mask -> T_neg.
        encoder.setComputePipelineState(developPSO)
        encoder.setTexture(developInput, index: 0)
        encoder.setTexture(negativeTex, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PhotochemicalUniforms>.stride, index: 0)
        dispatch(encoder, pso: developPSO, width: width, height: height)
        encoder.memoryBarrier(scope: .textures)

        // 3. Rebate-referenced scanner -> positive / negative view / original.
        encodeScanner(encoder, negativeTex: negativeTex, output: positiveTex, mode: .positive, uniforms: &uniforms, width: width, height: height)
        if let negativeViewTex {
            encoder.memoryBarrier(scope: .textures)
            encodeScanner(encoder, negativeTex: negativeTex, output: negativeViewTex, mode: .negative, uniforms: &uniforms, width: width, height: height)
        }
        if let originalTex {
            encoder.memoryBarrier(scope: .textures)
            encodeScanner(encoder, negativeTex: negativeTex, output: originalTex, mode: .triptychOriginalNegativePositive, uniforms: &uniforms, width: width, height: height)
        }
        encoder.endEncoding()

        try await commitAndWait(commandBuffer)

        let positive = try readDisplayRGB(from: positiveTex, width: width, height: height)
        let negative = try negativeViewTex.map { try readDisplayRGB(from: $0, width: width, height: height) }
        let original = try originalTex.map { try readDisplayRGB(from: $0, width: width, height: height) }
        return PhotochemicalInspection(
            width: width,
            height: height,
            positive: positive,
            negative: negative,
            original: original
        )
    }

    // MARK: - Encoding

    private func encodeStructural(
        _ encoder: MTLComputeCommandEncoder,
        src: MTLTexture,
        dst: MTLTexture,
        uniforms: inout PhotochemicalUniforms,
        axis: SIMD2<Int32>,
        width: Int,
        height: Int
    ) {
        var direction = axis
        encoder.setComputePipelineState(structuralPSO)
        encoder.setTexture(src, index: 0)
        encoder.setTexture(dst, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PhotochemicalUniforms>.stride, index: 0)
        encoder.setBytes(&direction, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
        dispatch(encoder, pso: structuralPSO, width: width, height: height)
    }

    private func encodeScanner(
        _ encoder: MTLComputeCommandEncoder,
        negativeTex: MTLTexture,
        output: MTLTexture,
        mode: NegativeInspectionMode,
        uniforms: inout PhotochemicalUniforms,
        width: Int,
        height: Int
    ) {
        let scannerMode: Float
        switch mode {
        case .negative: scannerMode = 1.0
        case .triptychOriginalNegativePositive: scannerMode = 2.0
        case .positive: scannerMode = 0.0
        }
        uniforms.scanner.y = scannerMode
        encoder.setComputePipelineState(scannerPSO)
        encoder.setTexture(negativeTex, index: 0)
        encoder.setTexture(output, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PhotochemicalUniforms>.stride, index: 0)
        dispatch(encoder, pso: scannerPSO, width: width, height: height)
    }

    private func dispatch(_ encoder: MTLComputeCommandEncoder, pso: MTLComputePipelineState, width: Int, height: Int) {
        let threadWidth = max(pso.threadExecutionWidth, 1)
        let threadHeight = max(pso.maxTotalThreadsPerThreadgroup / threadWidth, 1)
        encoder.dispatchThreads(
            MTLSize(width: width, height: height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
        )
    }

    private func makeTexture(width: Int, height: Int, format: MTLPixelFormat, shared: Bool) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = shared ? .shared : .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PhotochemicalEngineError.textureAllocationFailed
        }
        return texture
    }

    private func fill(_ rgba: [Float], into texture: MTLTexture, width: Int, height: Int) {
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4 * MemoryLayout<Float>.stride
                )
            }
        }
    }

    private func readDisplayRGB(from texture: MTLTexture, width: Int, height: Int) throws -> [Float] {
        guard let rgba = FilmPipelineEngine.readRGBAHalfFloat(from: texture) else {
            throw PhotochemicalEngineError.renderFailed
        }
        let rgb = FilmPipelineEngine.rgb(fromRGBA: rgba)
        guard rgb.count == width * height * 3 else {
            throw PhotochemicalEngineError.renderFailed
        }
        return rgb
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        if commandBuffer.status != .completed {
            throw PhotochemicalEngineError.renderFailed
        }
    }
}
