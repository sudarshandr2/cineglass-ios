import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

/// Sendable readback result of `FilmPipelineEngine.renderForReadback`: interleaved RGBA floats
/// (display-encoded Display P3) for a `width × height` frame.
struct ChromagraphReadback: Sendable, Equatable {
    let rgba: [Float]
    let width: Int
    let height: Int

    /// Row-major RGB floats (`width * height * 3`).
    var rgb: [Float] {
        FilmPipelineEngine.rgb(fromRGBA: rgba)
    }
}

/// Errors thrown by the Stage 9B Chromagraph non-destructive GPU film engine.
enum FilmPipelineEngineError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case missingKernel(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed
    case commandEncoderFailed
    case invalidOutputTexture
    case renderingFailed
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .missingKernel(let name): "Missing Chromagraph Metal kernel: \(name)"
        case .pipelineCreationFailed(let detail): "Chromagraph pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Failed to allocate a transient Chromagraph Metal texture."
        case .commandEncoderFailed: "Failed to create a Chromagraph Metal compute command encoder."
        case .invalidOutputTexture: "The Chromagraph output texture format or size is invalid."
        case .renderingFailed: "The Chromagraph GPU command buffer did not complete."
        case .encodingFailed: "CineGlass could not encode the Display P3 Chromagraph export."
        }
    }
}

/// Non-destructive Chromagraph GPU film graph evaluator.
///
/// Runs on flat scene-linear ACEScg `rgba16Float` textures decoded by `SceneLinearDecoder`
/// (proxy <= 1280 px for instant 60 fps slider scrubbing, or full sensor resolution for export):
/// 1. Primary linear grade (EV, Kelvin/Tint, log contrast around 18%), colour crossover and
///    subtractive filmic density.
/// 2. Dual-Kawase scene-linear red/orange halation pyramid (highlight extract -> 4-tap down ->
///    8-tap up).
/// 3. Filmic tone scale in Display P3, screen-blended halation, toe lift, optional exact
///    6-tetrahedra 3D `.cube` LUT, pixel-locked midtone-weighted organic grain, Display P3 OETF.
///
/// Export: 10-bit HEIC in `CGColorSpace.displayP3` (half-float 16-bit source) with Display P3
/// JPEG fallback, preserving full CineGlass EXIF metadata.
actor FilmPipelineEngine {
    static let shared: FilmPipelineEngine? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() ?? (try? device.makeDefaultLibrary(bundle: .main)) else {
            return nil
        }
        return try? FilmPipelineEngine(device: device, commandQueue: queue, library: library)
    }()

    static let primaryGradeKernel = "chromagraphPrimaryGradeKernel"
    static let halationExtractKernel = "halationExtractKernel"
    static let kawaseDownKernel = "dualKawaseDownsampleKernel"
    static let kawaseUpKernel = "dualKawaseUpsampleKernel"
    static let finalFilmKernel = "chromagraphFinalFilmP3Kernel"
    static let kernelNames: [String] = [
        primaryGradeKernel, halationExtractKernel, kawaseDownKernel, kawaseUpKernel, finalFilmKernel
    ]

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let primaryGradePSO: MTLComputePipelineState
    private let halationExtractPSO: MTLComputePipelineState
    private let kawaseDownPSO: MTLComputePipelineState
    private let kawaseUpPSO: MTLComputePipelineState
    private let finalFilmPSO: MTLComputePipelineState
    private let fallbackDummyLUT: MTLTexture

    init(device: MTLDevice, commandQueue: MTLCommandQueue, library: MTLLibrary) throws {
        func makePSO(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw FilmPipelineEngineError.missingKernel(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw FilmPipelineEngineError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.device = device
        self.commandQueue = commandQueue
        self.primaryGradePSO = try makePSO(Self.primaryGradeKernel)
        self.halationExtractPSO = try makePSO(Self.halationExtractKernel)
        self.kawaseDownPSO = try makePSO(Self.kawaseDownKernel)
        self.kawaseUpPSO = try makePSO(Self.kawaseUpKernel)
        self.finalFilmPSO = try makePSO(Self.finalFilmKernel)
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = 2
        descriptor.height = 2
        descriptor.depth = 2
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let dummy = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineEngineError.textureAllocationFailed
        }
        self.fallbackDummyLUT = dummy
    }

    // MARK: - Public API

    /// Evaluates the full Chromagraph graph for one scene-linear negative into `outputTexture`
    /// (an `rgba16Float` texture receiving display-encoded Display P3 RGB).
    ///
    /// `lut3D` supplies a parsed `.cube` 3D texture + dimension (optional).
    func render(
        source: DecodedLinearNegative,
        sidecar: FilmEditSidecar,
        lut3D: (texture: MTLTexture, dimension: Int)? = nil,
        outputTexture: MTLTexture
    ) async throws {
        let w = outputTexture.width
        let h = outputTexture.height
        guard w > 0, h > 0, outputTexture.pixelFormat == .rgba16Float else {
            throw FilmPipelineEngineError.invalidOutputTexture
        }
        guard source.texture.width > 0, source.texture.height > 0 else {
            throw FilmPipelineEngineError.invalidOutputTexture
        }
        let mip1 = try makeTransientTexture(width: max(w / 2, 1), height: max(h / 2, 1))
        let mip2 = try makeTransientTexture(width: max(w / 4, 1), height: max(h / 4, 1))
        let mip3 = try makeTransientTexture(width: max(w / 8, 1), height: max(h / 8, 1))
        let up2 = try makeTransientTexture(width: max(w / 4, 1), height: max(h / 4, 1))
        let up1 = try makeTransientTexture(width: max(w / 2, 1), height: max(h / 2, 1))
        let graded = try makeTransientTexture(width: w, height: h)

        let clean = sidecar.sanitized()
        var uniforms = ChromagraphUniforms.make(
            sidecar: clean,
            sourceScaleFactor: source.scaleFactor,
            seed: 1337,
            lutDimension: lut3D?.dimension
        )
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineEngineError.commandEncoderFailed
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineEngineError.commandEncoderFailed
        }

        // 1. Primary linear grade + crossover + subtractive filmic density (ACEScg).
        encode(
            encoder,
            pso: primaryGradePSO,
            textures: [source.texture, graded],
            uniforms: &uniforms,
            width: w,
            height: h
        )

        // 2. Dual-Kawase halation pyramid (quarter-res extract -> 1/4 -> 1/8 -> 1/16 -> up -> up).
        encoder.memoryBarrier(scope: .textures)
        encode(
            encoder,
            pso: halationExtractPSO,
            textures: [graded, mip1],
            uniforms: &uniforms,
            width: mip1.width,
            height: mip1.height
        )
        encoder.memoryBarrier(scope: .textures)
        var offset1 = clean.halationRadius
        encodeKawase(encoder, pso: kawaseDownPSO, src: mip1, dst: mip2, offset: &offset1)
        encoder.memoryBarrier(scope: .textures)
        var offset2 = clean.halationRadius * 1.5
        encodeKawase(encoder, pso: kawaseDownPSO, src: mip2, dst: mip3, offset: &offset2)
        encoder.memoryBarrier(scope: .textures)
        encodeKawase(encoder, pso: kawaseUpPSO, src: mip3, dst: up2, offset: &offset2)
        encoder.memoryBarrier(scope: .textures)
        encodeKawase(encoder, pso: kawaseUpPSO, src: up2, dst: up1, offset: &offset1)

        // 3. Screen-blend halation -> filmic Print -> tetrahedral LUT -> pixel-locked grain -> P3.
        encoder.memoryBarrier(scope: .textures)
        encoder.setComputePipelineState(finalFilmPSO)
        encoder.setTexture(graded, index: 0)
        encoder.setTexture(up1, index: 1)
        encoder.setTexture(lut3D?.texture ?? fallbackDummyLUT, index: 2)
        encoder.setTexture(outputTexture, index: 3)
        encoder.setBytes(&uniforms, length: MemoryLayout<ChromagraphUniforms>.stride, index: 0)
        dispatchThreads(encoder, pso: finalFilmPSO, width: w, height: h)
        encoder.endEncoding()

        try await commitAndWait(commandBuffer)
    }

    /// Convenience: renders into a fresh shared-storage texture and returns readback RGBA floats.
    /// The texture stays actor-local; only the Sendable pixel readback crosses the actor boundary.
    func renderForReadback(
        source: DecodedLinearNegative,
        sidecar: FilmEditSidecar,
        lutCubeText: String? = nil
    ) async throws -> ChromagraphReadback {
        let width = source.texture.width
        let height = source.texture.height
        let output = try makeReadbackTexture(width: width, height: height)
        var lut: (texture: MTLTexture, dimension: Int)?
        if let lutCubeText {
            let parsed = try CubeLUTParser.parse(lutCubeText)
            lut = (try CubeLUTParser.makeTexture3D(from: parsed, device: device), parsed.dimension)
        }
        try await render(source: source, sidecar: sidecar, lut3D: lut, outputTexture: output)
        guard let rgba = Self.readRGBAHalfFloat(from: output) else {
            throw FilmPipelineEngineError.renderingFailed
        }
        return ChromagraphReadback(rgba: rgba, width: width, height: height)
    }

    // MARK: - Texture helpers

    private func makeTransientTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineEngineError.textureAllocationFailed
        }
        return texture
    }

    /// Shared-storage `rgba16Float` output texture suitable for `getBytes` readback.
    func makeReadbackTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineEngineError.textureAllocationFailed
        }
        return texture
    }

    /// Parses `.cube` text and uploads it as a `.type3D` `rgba16Float` LUT texture.
    func makeLUTTexture(cubeText: String) throws -> (texture: MTLTexture, dimension: Int) {
        let parsed = try CubeLUTParser.parse(cubeText)
        let texture = try CubeLUTParser.makeTexture3D(from: parsed, device: device)
        return (texture, parsed.dimension)
    }

    // MARK: - Encoding helpers

    private func encode(
        _ encoder: MTLComputeCommandEncoder,
        pso: MTLComputePipelineState,
        textures: [MTLTexture],
        uniforms: inout ChromagraphUniforms,
        width: Int,
        height: Int
    ) {
        encoder.setComputePipelineState(pso)
        for (index, texture) in textures.enumerated() {
            encoder.setTexture(texture, index: index)
        }
        encoder.setBytes(&uniforms, length: MemoryLayout<ChromagraphUniforms>.stride, index: 0)
        dispatchThreads(encoder, pso: pso, width: width, height: height)
    }

    private func encodeKawase(
        _ encoder: MTLComputeCommandEncoder,
        pso: MTLComputePipelineState,
        src: MTLTexture,
        dst: MTLTexture,
        offset: inout Float
    ) {
        encoder.setComputePipelineState(pso)
        encoder.setTexture(src, index: 0)
        encoder.setTexture(dst, index: 1)
        encoder.setBytes(&offset, length: MemoryLayout<Float>.stride, index: 0)
        dispatchThreads(encoder, pso: pso, width: dst.width, height: dst.height)
    }

    private func dispatchThreads(_ encoder: MTLComputeCommandEncoder, pso: MTLComputePipelineState, width: Int, height: Int) {
        let threadWidth = max(pso.threadExecutionWidth, 1)
        let threadHeight = max(pso.maxTotalThreadsPerThreadgroup / threadWidth, 1)
        encoder.dispatchThreads(
            MTLSize(width: max(width, 1), height: max(height, 1), depth: 1),
            threadsPerThreadgroup: MTLSize(width: threadWidth, height: threadHeight, depth: 1)
        )
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        if commandBuffer.status != .completed {
            throw FilmPipelineEngineError.renderingFailed
        }
    }

    // MARK: - Display P3 readback, CGImage & HEIC encoding

    /// Reads an `rgba16Float` display texture into interleaved RGBA floats.
    nonisolated static func readRGBAHalfFloat(from texture: MTLTexture) -> [Float]? {
        guard texture.pixelFormat == .rgba16Float else { return nil }
        let width = texture.width
        let height = texture.height
        guard width > 0, height > 0 else { return nil }
        var halfBits = [UInt16](repeating: 0, count: width * height * 4)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let ok: Bool = halfBits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: width * 8, from: region, mipmapLevel: 0)
            return true
        }
        guard ok else { return nil }
        var rgba = [Float](repeating: 0, count: width * height * 4)
        for index in 0..<(width * height * 4) {
            rgba[index] = Float(Float16(bitPattern: halfBits[index]))
        }
        return rgba
    }

    /// Extracts row-major interleaved RGB floats from interleaved RGBA floats.
    nonisolated static func rgb(fromRGBA rgba: [Float]) -> [Float] {
        let pixelCount = rgba.count / 4
        var rgb = [Float]()
        rgb.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            rgb.append(rgba[index * 4])
            rgb.append(rgba[index * 4 + 1])
            rgb.append(rgba[index * 4 + 2])
        }
        return rgb
    }

    /// Display P3 color space (`CGColorSpace.displayP3`).
    nonisolated static func displayP3ColorSpace() -> CGColorSpace? {
        CGColorSpace(name: CGColorSpace.displayP3)
    }

    /// Builds a 16-bit deep Display P3 `CGImage` from display-encoded RGB floats (`0...1`).
    nonisolated static func makeDisplayP3CGImage(fromRGB rgb: [Float], width: Int, height: Int) -> CGImage? {
        guard let space = displayP3ColorSpace() else { return nil }
        if let deep = PhotoKitSaver.makeHalfFloatSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: space) {
            return deep
        }
        return PhotoKitSaver.make16BitIntegerSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: space)
    }

    /// Encodes display-encoded Display P3 RGB floats into a 10-bit HEIC with Display P3 colour
    /// tags and full CineGlass EXIF metadata, falling back to a Display P3 JPEG.
    nonisolated static func encodeDisplayP3HEIC(
        displayRGB rgb: [Float],
        width: Int,
        height: Int,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag,
        quality: Double = 0.95
    ) throws -> Data {
        guard let image = makeDisplayP3CGImage(fromRGB: rgb, width: width, height: height) else {
            throw FilmPipelineEngineError.encodingFailed
        }
        let properties = try PhotoKitSaver.metadataProperties(metadata: metadata, filmTag: filmTag)
        if let heic = encodeImage(image, typeIdentifier: UTType.heic.identifier as CFString, properties: properties, quality: quality) {
            return heic
        }
        if let jpeg = encodeImage(image, typeIdentifier: UTType.jpeg.identifier as CFString, properties: properties, quality: quality) {
            return jpeg
        }
        throw FilmPipelineEngineError.encodingFailed
    }

    /// Encodes an existing CGImage into HEIC (preferred) or JPEG with the supplied properties.
    nonisolated static func encodeImage(
        _ image: CGImage,
        typeIdentifier: CFString,
        properties: [CFString: Any],
        quality: Double
    ) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, typeIdentifier, 1, nil) else {
            return nil
        }
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
