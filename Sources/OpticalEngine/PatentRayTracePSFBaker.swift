import Foundation
import Metal
import simd

/// Errors thrown by the Stage 9B patent ray-trace PSF baker.
enum PatentRayTraceError: Error, LocalizedError, Sendable, Equatable {
    case missingPrescription(String)
    case invalidGeometry(String)
    case missingKernel(String)
    case pipelineCreationFailed(String)
    case bufferAllocationFailed
    case textureAllocationFailed
    case commandBufferFailed
    case encoderFailed
    case readbackFailed

    var errorDescription: String? {
        switch self {
        case .missingPrescription(let lensID):
            "Lens \(lensID) has no patent prescription; use the Stage 5 analytic baker."
        case .invalidGeometry(let detail):
            "Patent prescription cannot be traced: \(detail)"
        case .missingKernel(let name):
            "Missing patent ray-trace Metal kernel: \(name)"
        case .pipelineCreationFailed(let detail):
            "Patent ray-trace pipeline creation failed: \(detail)"
        case .bufferAllocationFailed:
            "Metal could not allocate a patent ray-trace buffer."
        case .textureAllocationFailed:
            "Metal could not allocate a patent PSF atlas texture."
        case .commandBufferFailed:
            "Metal could not allocate a patent ray-trace command buffer."
        case .encoderFailed:
            "Metal could not create a patent ray-trace compute encoder."
        case .readbackFailed:
            "Unable to read back patent PSF atlas / diagnostics."
        }
    }
}

/// Swift mirror of `struct PatentSurfaceGPU` (64 bytes) in `PatentRayTracePSFBaker.metal`.
struct PatentSurfaceGPU: Sendable, Equatable {
    var geometry: SIMD4<Float>   // x=radiusMM (0 plano), y=thicknessMM, z=semiDiameterMM, w=nd
    var shape: SIMD4<Float>      // x=conicK, y=vd, z=isStop, w=asphereFlag
    var asphereA: SIMD4<Float>   // x=a4, y=a6, z=a8, w=a10
    var asphereB: SIMD4<Float>   // x=a12, y=a14, z=a16, w=0
}

/// Swift mirror of `struct PatentRayBakeUniforms` (128 bytes) in `PatentRayTracePSFBaker.metal`.
struct PatentRayBakeUniforms: Sendable, Equatable {
    var camera: SIMD4<Float>       // x=eflMM, y=bfdMM, z=entrancePupilOffsetMM, w=entrancePupilRadiusMM
    var field: SIMD4<Float>        // x=formatHalfDiagonalMM, y=stopRadiusMM, z=anamorphicOval, w=defocusMaxMM
    var character: SIMD4<Float>    // x=fringingScale, y=vignette, z=character01, w=lastVertexZMM
    var grid: SIMD4<Float>         // x=rayGridN, y=fieldCount, z=defocusCount, w=cellSize
    var atlas: SIMD4<Float>        // x=atlasCols, y=atlasRows, z=signNum, w=mmPerAtlasPixel
    var wavelengths: SIMD4<Float>  // x=lambdaR, y=lambdaG, z=lambdaB, w=reserved
    var counts: SIMD4<UInt32>      // x=surfaceCount, y=stopIndex, z=atlasWidth, w=atlasHeight
    var extras: SIMD4<UInt32>      // x=channelCount, y=reserved, z=reserved, w=reserved
}

/// Per-sign field diagnostics exported by the patent baker.
struct PatentFieldDiagnostics: Sendable, Equatable {
    /// Relative illumination per atlas field column `0..12` (fraction of unclipped pupil rays).
    let relativeIllumination: [Double]
    /// Radial distortion percentage per field column relative to the paraxial image height.
    let distortionPercent: [Double]
    /// Post-quantization energy sums per atlas cell (row-major 8×13), each channel ≈ 1.0.
    let rgbEnergySums: [SIMD3<Double>]

    /// Worst absolute energy deviation across all cells / channels.
    var maxEnergyDeviation: Double {
        var worst = 0.0
        for sum in rgbEnergySums {
            worst = max(worst, abs(Double(sum.x) - 1.0))
            worst = max(worst, abs(Double(sum.y) - 1.0))
            worst = max(worst, abs(Double(sum.z) - 1.0))
        }
        return worst
    }

    /// Minimum relative illumination over the field.
    var minimumRelativeIllumination: Double {
        relativeIllumination.min() ?? 0.0
    }
}

/// Full patent bake product: dual-sign atlases + Stage 21/23 diagnostics.
struct PatentBakeResult: @unchecked Sendable {
    let pair: PSFAtlasPair
    let frontDiagnostics: PatentFieldDiagnostics
    let rearDiagnostics: PatentFieldDiagnostics
    let geometry: PatentParaxialGeometry
    let rayGrid: Int
    let mmPerAtlasPixel: Float
    let anamorphicOval: Double
}

/// Non-`MainActor` Metal actor tracing real 3D skew-ray bundles through patent glass
/// prescriptions and baking dual-sign `13 × 8` `637 × 392` `rgba16Float` PSF atlases.
///
/// Routed to automatically from `PSFBaker` whenever `lens.prescription != nil`.
actor PatentRayTracePSFBaker {
    static let shared: PatentRayTracePSFBaker? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary() ?? (try? device.makeDefaultLibrary(bundle: .main)) else {
            return nil
        }
        return try? PatentRayTracePSFBaker(device: device, commandQueue: queue, library: library)
    }()

    static let rayTraceKernel = "patentRayTraceKernel"
    static let packKernel = "patentPackKernel"
    static let residualKernel = "patentResidualKernel"
    static let centerPatchKernel = "patentCenterPatchKernel"
    static let fieldStatsKernel = "patentFieldStatsKernel"
    static let kernelNames: [String] = [
        rayTraceKernel, packKernel, residualKernel, centerPatchKernel, fieldStatsKernel
    ]

    static let fieldCount = PSFAtlasLayout.cols
    static let defocusCount = PSFAtlasLayout.rows
    static let cellSize = PSFAtlasLayout.cellSize
    static let atlasWidth = PSFAtlasLayout.width
    static let atlasHeight = PSFAtlasLayout.height
    /// Atlas cell radius in texels used for the mm -> atlas-pixel mapping.
    static let atlasReachPixels: Double = 0.5 * Double(PSFAtlasLayout.cellSize) - 1.5
    static let channelCount = 3

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let rayTracePSO: MTLComputePipelineState
    private let packPSO: MTLComputePipelineState
    private let residualPSO: MTLComputePipelineState
    private let centerPatchPSO: MTLComputePipelineState
    private let fieldStatsPSO: MTLComputePipelineState

    init(device: MTLDevice, commandQueue: MTLCommandQueue, library: MTLLibrary) throws {
        func makePSO(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw PatentRayTraceError.missingKernel(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw PatentRayTraceError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.device = device
        self.commandQueue = commandQueue
        self.rayTracePSO = try makePSO(Self.rayTraceKernel)
        self.packPSO = try makePSO(Self.packKernel)
        self.residualPSO = try makePSO(Self.residualKernel)
        self.centerPatchPSO = try makePSO(Self.centerPatchKernel)
        self.fieldStatsPSO = try makePSO(Self.fieldStatsKernel)
    }

    // MARK: - Public API

    /// Bakes both dual-sign atlases for `lens` at `aperture` (defaults to the lens open stop).
    func bakeDualSignAtlases(
        for lens: LensProfile,
        aperture: Double? = nil,
        rayGrid: Int = 32
    ) async throws -> PSFAtlasPair {
        try await bake(for: lens, aperture: aperture, rayGrid: rayGrid).pair
    }

    /// Full bake: atlases + per-field radial distortion (Stage 23) / relative illumination (Stage 21).
    func bake(
        for lens: LensProfile,
        aperture: Double? = nil,
        rayGrid: Int = 32
    ) async throws -> PatentBakeResult {
        guard let prescription = lens.prescription else {
            throw PatentRayTraceError.missingPrescription(lens.id)
        }
        let effectiveAperture = aperture ?? lens.physicalMinAperture
        guard effectiveAperture.isFinite, effectiveAperture > 0,
              let geometry = PatentCardinalMath.cardinals(for: prescription, apertureN: effectiveAperture),
              geometry.entrancePupilRadiusMM > 1e-6, geometry.stopRadiusMM > 1e-6 else {
            throw PatentRayTraceError.invalidGeometry("invalid paraxial cardinals for \(lens.id)")
        }
        let grid = min(max(rayGrid, 4), 64)
        let overrides = lens.characterOverrides ?? LensCharacterOverrides()
        let fringingScale = Float(0.75 + 0.5 * overrides.resolvedFringing / 100.0)
        let vignette = overrides.resolvedVignette / 100.0
        let oval = overrides.resolvedAnamorphicOval
        let character01 = overrides.resolvedCharacter / 100.0
        // Higher mechanical vignette tightens the clear apertures slightly (never below 0.85x).
        let semiDiameterScale = Float(1.0 - 0.20 * max(vignette - 0.5, 0.0))

        let surfaces = Self.makeSurfaceBuffer(prescription: prescription, stopRadius: geometry.stopRadiusMM, semiDiameterScale: semiDiameterScale)
        guard !surfaces.isEmpty else {
            throw PatentRayTraceError.invalidGeometry("empty surface list")
        }

        let formatShortEdge = min(prescription.formatWidthMM, prescription.formatHeightMM)
        let maxCoCRadiusMM = 0.06 * max(formatShortEdge, 1.0)
        let mmPerAtlasPixel = maxCoCRadiusMM / Self.atlasReachPixels
        let defocusMaxMM = maxCoCRadiusMM * 2.0 * max(prescription.designFNumber, 0.7) * 0.95

        // Static buffers.
        let surfaceBuffer = try makeBuffer(
            bytes: surfaces,
            length: surfaces.count * MemoryLayout<PatentSurfaceGPU>.stride,
            shared: false
        )
        let bundleCount = Self.channelCount * Self.fieldCount * Self.defocusCount
        let bundleLength = bundleCount * Self.cellSize * Self.cellSize * MemoryLayout<Float>.stride
        let bundleBuffer = try makeEmptyBuffer(length: bundleLength, shared: false)
        let validBuffer = try makeEmptyBuffer(length: bundleCount * MemoryLayout<Float>.stride, shared: false)
        let chiefBuffer = try makeEmptyBuffer(length: Self.fieldCount * MemoryLayout<Float>.stride, shared: false)
        let residualBuffer = try makeEmptyBuffer(
            length: Self.fieldCount * Self.defocusCount * 3 * MemoryLayout<Float>.stride,
            shared: false
        )
        let fieldStatsLength = Self.fieldCount * MemoryLayout<SIMD4<Float>>.stride
        let fieldStatsBuffer = try makeEmptyBuffer(length: fieldStatsLength, shared: true)

        var frontAtlas: MTLTexture?
        var rearAtlas: MTLTexture?
        var frontDiagnostics: PatentFieldDiagnostics?
        var rearDiagnostics: PatentFieldDiagnostics?

        for sign in [PSFSign.front, PSFSign.rear] {
            let signNumber: Float = sign == .front ? -1.0 : 1.0
            var uniforms = PatentRayBakeUniforms(
                camera: SIMD4<Float>(
                    Float(geometry.eflMM),
                    Float(geometry.bfdMM),
                    Float(geometry.entrancePupilOffsetMM),
                    Float(geometry.entrancePupilRadiusMM)
                ),
                field: SIMD4<Float>(
                    Float(0.5 * prescription.formatDiagonalMM),
                    Float(geometry.stopRadiusMM),
                    Float(oval),
                    Float(defocusMaxMM)
                ),
                character: SIMD4<Float>(
                    fringingScale,
                    Float(vignette),
                    Float(character01),
                    Float(geometry.lastVertexZMM)
                ),
                grid: SIMD4<Float>(
                    Float(grid),
                    Float(Self.fieldCount),
                    Float(Self.defocusCount),
                    Float(Self.cellSize)
                ),
                atlas: SIMD4<Float>(
                    Float(PSFAtlasLayout.cols),
                    Float(PSFAtlasLayout.rows),
                    signNumber,
                    Float(mmPerAtlasPixel)
                ),
                wavelengths: SIMD4<Float>(
                    Float(PatentCardinalMath.wavelengthRNm),
                    Float(PatentCardinalMath.wavelengthGNm),
                    Float(PatentCardinalMath.wavelengthBNm),
                    0
                ),
                counts: SIMD4<UInt32>(
                    UInt32(surfaces.count),
                    UInt32(geometry.stopIndex),
                    UInt32(Self.atlasWidth),
                    UInt32(Self.atlasHeight)
                ),
                extras: SIMD4<UInt32>(UInt32(Self.channelCount), 0, 0, 0)
            )

            if sign == .front {
                print("STAGE9B_DEBUG swift uniforms camera=\(uniforms.camera) field=\(uniforms.field) character=\(uniforms.character) grid=\(uniforms.grid) atlas=\(uniforms.atlas) counts=\(uniforms.counts) surfaces=\(surfaces.count)")
            }
            let atlas = try makeAtlasTexture()
            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw PatentRayTraceError.commandBufferFailed
            }
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw PatentRayTraceError.encoderFailed
            }

            // 1. Trace bundles (one thread per channel/field/defocus; 32x32 rays each).
            encoder.setComputePipelineState(rayTracePSO)
            encoder.setBuffer(surfaceBuffer, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<PatentRayBakeUniforms>.stride, index: 1)
            encoder.setBuffer(bundleBuffer, offset: 0, index: 2)
            encoder.setBuffer(validBuffer, offset: 0, index: 3)
            encoder.setBuffer(chiefBuffer, offset: 0, index: 4)
            let traceThreads = min(max(rayTracePSO.threadExecutionWidth, 1), 64)
            let traceGroups = (bundleCount + traceThreads - 1) / traceThreads
            encoder.dispatchThreadgroups(
                MTLSize(width: traceGroups, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: traceThreads, height: 1, depth: 1)
            )
            encoder.memoryBarrier(scope: [.buffers, .textures])

            // 2. Pack: average the 8 defocus bundles into every atlas texel of the field column.
            encoder.setComputePipelineState(packPSO)
            encoder.setBuffer(bundleBuffer, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<PatentRayBakeUniforms>.stride, index: 1)
            encoder.setTexture(atlas, index: 0)
            dispatchThreads(
                encoder,
                pso: packPSO,
                width: Self.atlasWidth,
                height: Self.atlasHeight
            )
            encoder.memoryBarrier(scope: [.buffers, .textures])

            // 3. Residual: sum the half-float quantized cell per channel.
            encoder.setComputePipelineState(residualPSO)
            encoder.setTexture(atlas, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<PatentRayBakeUniforms>.stride, index: 0)
            encoder.setBuffer(residualBuffer, offset: 0, index: 1)
            let residualCount = Self.fieldCount * Self.defocusCount * 3
            let residualThreads = 64
            encoder.dispatchThreadgroups(
                MTLSize(width: (residualCount + residualThreads - 1) / residualThreads, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: residualThreads, height: 1, depth: 1)
            )
            encoder.memoryBarrier(scope: [.buffers, .textures])

            // 4. Patch the cell center with `1 - sum` so post-quantization energy is 1.0 ± 1e-4.
            encoder.setComputePipelineState(centerPatchPSO)
            encoder.setTexture(atlas, index: 0)
            encoder.setTexture(atlas, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<PatentRayBakeUniforms>.stride, index: 0)
            encoder.setBuffer(residualBuffer, offset: 0, index: 1)
            let cellCount = Self.fieldCount * Self.defocusCount
            encoder.dispatchThreadgroups(
                MTLSize(width: (cellCount + 63) / 64, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
            )
            encoder.memoryBarrier(scope: [.buffers, .textures])

            // 5. Field diagnostics: relative illumination + radial distortion.
            encoder.setComputePipelineState(fieldStatsPSO)
            encoder.setBuffer(validBuffer, offset: 0, index: 0)
            encoder.setBuffer(chiefBuffer, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<PatentRayBakeUniforms>.stride, index: 2)
            encoder.setBuffer(fieldStatsBuffer, offset: 0, index: 3)
            encoder.dispatchThreadgroups(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: max(Self.fieldCount, 1), height: 1, depth: 1)
            )
            encoder.endEncoding()

            try await commitAndWait(commandBuffer)
            let diagnostics = try readDiagnostics(fieldStatsBuffer: fieldStatsBuffer, atlas: atlas)
            if sign == .front {
                frontAtlas = atlas
                frontDiagnostics = diagnostics
            } else {
                rearAtlas = atlas
                rearDiagnostics = diagnostics
            }
        }

        guard let frontAtlas, let rearAtlas, let frontDiagnostics, let rearDiagnostics else {
            throw PatentRayTraceError.readbackFailed
        }
        let pair = PSFAtlasPair(
            lensID: lens.id,
            aperture: effectiveAperture,
            apertureFactor: Float((try? SignedCoCMath.apertureFactor(lens: lens, aperture: effectiveAperture)) ?? 1.0),
            frontAtlas: frontAtlas,
            rearAtlas: rearAtlas,
            width: Self.atlasWidth,
            height: Self.atlasHeight
        )
        return PatentBakeResult(
            pair: pair,
            frontDiagnostics: frontDiagnostics,
            rearDiagnostics: rearDiagnostics,
            geometry: geometry,
            rayGrid: grid,
            mmPerAtlasPixel: Float(mmPerAtlasPixel),
            anamorphicOval: oval
        )
    }

    /// Bakes a single canonical `49 × 49` RGB kernel at a field height (reads the central-row
    /// atlas cell of a full bake). Used by parity tests / previews.
    func bakeCanonicalKernel(
        for lens: LensProfile,
        sign: PSFSign,
        fieldHeight: Double,
        aperture: Double? = nil
    ) async throws -> [Float] {
        let pair = try await bakeDualSignAtlases(for: lens, aperture: aperture)
        let atlas = pair.atlas(for: sign)
        guard let rgba = PSFBaker.readAtlasRGBA(from: atlas) else {
            throw PatentRayTraceError.readbackFailed
        }
        let col = min(max(Int((min(max(fieldHeight, 0.0), 1.0) * Double(Self.fieldCount - 1)).rounded()), 0), Self.fieldCount - 1)
        let row = Self.defocusCount / 2
        let cell = Self.cellSize
        var rgb = [Float]()
        rgb.reserveCapacity(cell * cell * 3)
        for y in 0..<cell {
            for x in 0..<cell {
                let gx = col * cell + x
                let gy = row * cell + y
                let offset = (gy * Self.atlasWidth + gx) * 4
                rgb.append(rgba[offset])
                rgb.append(rgba[offset + 1])
                rgb.append(rgba[offset + 2])
            }
        }
        return rgb
    }

    // MARK: - Surface / uniform helpers

    private static func makeSurfaceBuffer(
        prescription: OpticalPrescription,
        stopRadius: Double,
        semiDiameterScale: Float
    ) -> [PatentSurfaceGPU] {
        prescription.surfaces.map { surface in
            let radius = surface.isPlano ? Float(0.0) : Float(surface.radiusMM)
            let isStop: Float = surface.stopFlag ? 1.0 : 0.0
            let asphereFlag: Float = surface.isAspheric ? 1.0 : 0.0
            let nd = Float(surface.nd ?? 1.0)
            let vd = Float(surface.vd ?? 0.0)
            // The stop plane is a pure clipping plane at r_stop; give it generous clear aperture
            // so only the iris radius clips.
            let sd = surface.stopFlag
                ? Float(stopRadius) * 4.0
                : Float(surface.semiDiameterMM) * semiDiameterScale
            return PatentSurfaceGPU(
                geometry: SIMD4<Float>(radius, Float(max(surface.thicknessMM, 0.0)), max(sd, 1e-3), nd),
                shape: SIMD4<Float>(Float(surface.conicK ?? 0.0), vd, isStop, asphereFlag),
                asphereA: SIMD4<Float>(
                    Float(surface.a4 ?? 0.0),
                    Float(surface.a6 ?? 0.0),
                    Float(surface.a8 ?? 0.0),
                    Float(surface.a10 ?? 0.0)
                ),
                asphereB: SIMD4<Float>(
                    Float(surface.a12 ?? 0.0),
                    Float(surface.a14 ?? 0.0),
                    Float(surface.a16 ?? 0.0),
                    0.0
                )
            )
        }
    }

    // MARK: - Metal helpers

    private func makeAtlasTexture() throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: Self.atlasWidth,
            height: Self.atlasHeight,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PatentRayTraceError.textureAllocationFailed
        }
        return texture
    }

    /// Allocates a buffer pre-filled with `bytes`. Shared storage is used for every baker buffer
    /// (total footprint is only a few MB): `makeBuffer(bytes:length:options:.storageModePrivate)`
    /// was observed to arrive zero-filled in the iOS Simulator's paravirtual Metal device, which
    /// silently turned the ray tracer into a no-op. Shared buffers guarantee the initial copy.
    private func makeBuffer<T>(bytes: [T], length: Int, shared: Bool) throws -> MTLBuffer {
        _ = shared
        guard length > 0 else { throw PatentRayTraceError.bufferAllocationFailed }
        let options: MTLResourceOptions = .storageModeShared
        return try bytes.withUnsafeBytes { raw -> MTLBuffer in
            guard let base = raw.baseAddress, let buffer = device.makeBuffer(bytes: base, length: length, options: options) else {
                throw PatentRayTraceError.bufferAllocationFailed
            }
            return buffer
        }
    }

    private func makeEmptyBuffer(length: Int, shared: Bool) throws -> MTLBuffer {
        _ = shared
        let options: MTLResourceOptions = .storageModeShared
        guard length > 0, let buffer = device.makeBuffer(length: length, options: options) else {
            throw PatentRayTraceError.bufferAllocationFailed
        }
        return buffer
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
            throw PatentRayTraceError.commandBufferFailed
        }
    }

    private func readDiagnostics(fieldStatsBuffer: MTLBuffer, atlas: MTLTexture) throws -> PatentFieldDiagnostics {
        guard let rgba = PSFBaker.readAtlasRGBA(from: atlas) else {
            throw PatentRayTraceError.readbackFailed
        }
        let stats = fieldStatsBuffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: Self.fieldCount)
        var relativeIllumination: [Double] = []
        var distortion: [Double] = []
        relativeIllumination.reserveCapacity(Self.fieldCount)
        distortion.reserveCapacity(Self.fieldCount)
        for index in 0..<Self.fieldCount {
            let entry = stats[index]
            relativeIllumination.append(entry.x.isFinite ? Double(entry.x) : 0.0)
            distortion.append(entry.w.isFinite ? Double(entry.w) : 0.0)
        }
        var sums: [SIMD3<Double>] = []
        sums.reserveCapacity(Self.fieldCount * Self.defocusCount)
        for row in 0..<Self.defocusCount {
            for col in 0..<Self.fieldCount {
                var sum = SIMD3<Double>(0, 0, 0)
                for y in 0..<Self.cellSize {
                    for x in 0..<Self.cellSize {
                        let gx = col * Self.cellSize + x
                        let gy = row * Self.cellSize + y
                        let offset = (gy * Self.atlasWidth + gx) * 4
                        sum.x += Double(rgba[offset])
                        sum.y += Double(rgba[offset + 1])
                        sum.z += Double(rgba[offset + 2])
                    }
                }
                sums.append(sum)
            }
        }
        return PatentFieldDiagnostics(
            relativeIllumination: relativeIllumination,
            distortionPercent: distortion,
            rgbEnergySums: sums
        )
    }
}
