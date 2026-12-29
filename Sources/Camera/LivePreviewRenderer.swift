import Foundation
import Metal
import MetalKit
import QuartzCore

/// Errors raised when building the live Metal viewfinder renderer.
enum LivePreviewRendererError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case commandQueueUnavailable
    case missingKernel(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a live preview command queue."
        case .missingKernel(let name): "Missing live viewfinder Metal function: \(name)"
        case .pipelineCreationFailed(let detail): "Live viewfinder pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a live glare texture."
        }
    }
}

/// 60 fps zero-copy Metal live viewfinder renderer (< 3.5 ms/frame budget).
///
/// Consumes `LiveFrameTextures` from `LiveFrameBroker` (raw `r8Unorm` Y + `rg8Unorm` CbCr planes),
/// runs a quarter-resolution highlight extract + Dual-Kawase blur for live halation/glare, then
/// composites in one full-screen fragment pass with rotation, working aspect crop, live lens
/// character and active capture mode. MainActor-confined (MetalKit views are main-thread only).
@MainActor
final class LivePreviewRenderer {
    static let highlightExtractKernel = "liveHighlightExtractKernel"
    static let kawaseDownKernel = "liveKawaseDownKernel"
    static let kawaseUpKernel = "liveKawaseUpKernel"
    static let depthBokehKernel = "liveDepthBokehKernel"
    static let vertexFunction = "liveViewfinderVertex"
    static let fragmentFunction = "liveViewfinderFragment"
    static let functionNames: [String] = [
        highlightExtractKernel, kawaseDownKernel, kawaseUpKernel, depthBokehKernel, vertexFunction, fragmentFunction
    ]

    private struct GlowPyramid {
        let level0: MTLTexture   // quarter res
        let level1: MTLTexture   // 1/8 res
        let level2: MTLTexture   // 1/16 res
        let up1: MTLTexture      // 1/8 res
        let up0: MTLTexture      // quarter res
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let highlightPSO: MTLComputePipelineState
    private let kawaseDownPSO: MTLComputePipelineState
    private let kawaseUpPSO: MTLComputePipelineState
    private let depthBokehPSO: MTLComputePipelineState
    private let renderPSO: MTLRenderPipelineState

    private var glowPyramid: GlowPyramid?
    private var glowKey: (width: Int, height: Int)?
    private var filmLUTTexture: MTLTexture?
    private var fallbackIdentityLUT: MTLTexture?
    private var fallbackDepthTexture: MTLTexture?
    private var depthBokehTexture: MTLTexture?
    private var depthBokehKey: (width: Int, height: Int)?
    private var depthTexture: MTLTexture?
    private var liveDepthEnabled = false
    private var liveDepthVisualization: LiveDepthVisualization = .bokeh
    private(set) var latestFrame: LiveFrameTextures?
    private(set) var configuration = LivePreviewConfiguration()
    private(set) var lastEncodeMilliseconds: Double = 0
    private(set) var renderedFrameCount = 0
    /// Stage 9C: fires once per session start right after the first Metal drawable presents (via
    /// `MTLDrawable.addPresentedHandler`), triggering manual deferred photo-output start.
    var onFirstFramePresented: (@MainActor () -> Void)?
    private var didScheduleFirstPresented = false

    /// Re-arms the first-presented callback for the next capture session start.
    func resetPresentedGate() {
        didScheduleFirstPresented = false
    }

    init(device: MTLDevice, commandQueue: MTLCommandQueue, library: MTLLibrary) throws {
        func makeCompute(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw LivePreviewRendererError.missingKernel(name)
            }
            do {
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw LivePreviewRendererError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        guard let vertex = library.makeFunction(name: Self.vertexFunction) else {
            throw LivePreviewRendererError.missingKernel(Self.vertexFunction)
        }
        guard let fragment = library.makeFunction(name: Self.fragmentFunction) else {
            throw LivePreviewRendererError.missingKernel(Self.fragmentFunction)
        }
        self.device = device
        self.commandQueue = commandQueue
        self.highlightPSO = try makeCompute(Self.highlightExtractKernel)
        self.kawaseDownPSO = try makeCompute(Self.kawaseDownKernel)
        self.kawaseUpPSO = try makeCompute(Self.kawaseUpKernel)
        self.depthBokehPSO = try makeCompute(Self.depthBokehKernel)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "CineGlassLiveViewfinder"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            self.renderPSO = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw LivePreviewRendererError.pipelineCreationFailed("render: \(error.localizedDescription)")
        }
        self.fallbackIdentityLUT = LiveFilmLUTTextureFactory.makeTexture(
            device: device,
            data: LiveFilmLUTBaker.identityData()
        )
        self.fallbackDepthTexture = Self.makeFallbackDepthTexture(device: device)
        self.filmLUTTexture = nil
    }

    private static func makeFallbackDepthTexture(device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)
    }

    convenience init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw LivePreviewRendererError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw LivePreviewRendererError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw LivePreviewRendererError.libraryUnavailable
        }
        try self.init(device: device, commandQueue: queue, library: library)
    }

    // MARK: - State updates (main thread)

    func update(frame: LiveFrameTextures) {
        latestFrame = frame
    }

    func update(configuration: LivePreviewConfiguration) {
        self.configuration = configuration
    }

    func updateFilmLUT(_ texture: MTLTexture?) {
        filmLUTTexture = texture
    }

    /// Updates the Live View Depth Experiment Lab inputs for the next draw (MainActor).
    func updateLiveDepth(
        texture: MTLTexture?,
        isEnabled: Bool,
        visualization: LiveDepthVisualization
    ) {
        depthTexture = texture
        liveDepthEnabled = isEnabled
        liveDepthVisualization = visualization
    }

    /// Current live bokeh focus plane in meters (mirrors `configuration.liveDepthFocusDistanceMeters`).
    var liveFocusDistanceMeters: Float { configuration.liveDepthFocusDistanceMeters }

    /// Immediately shifts the live depth bokeh focus plane to the tapped subject (next draw).
    func updateLiveFocusDistance(_ meters: Float) {
        guard meters.isFinite, meters > 0.01 else { return }
        configuration.liveDepthFocusDistanceMeters = min(max(meters, 0.1), 10_000)
    }

    /// Currently bound 3D film LUT (tests inspect the baked texture).
    var activeFilmLUTTexture: MTLTexture? { filmLUTTexture ?? fallbackIdentityLUT }

    // MARK: - Draw

    /// Renders the latest frame into `view.currentDrawable`. Returns `true` when a frame was drawn.
    @discardableResult
    func render(into view: MTKView) -> Bool {
        guard let frame = latestFrame,
              let drawable = view.currentDrawable,
              let passDescriptor = view.currentRenderPassDescriptor else {
            return false
        }
        let start = CACurrentMediaTime()
        let outWidth = Int(max(view.drawableSize.width, 1))
        let outHeight = Int(max(view.drawableSize.height, 1))
        let pyramid: GlowPyramid
        do {
            pyramid = try ensureGlowTextures(sourceWidth: frame.width, sourceHeight: frame.height)
        } catch {
            return false
        }
        let depthActive = liveDepthEnabled && depthTexture != nil
        if depthActive {
            do {
                _ = try ensureDepthBokehTexture(sourceWidth: frame.width, sourceHeight: frame.height)
            } catch {
                return false
            }
        }
        var uniforms = LivePreviewUniforms.make(
            configuration: configuration,
            drawableWidth: outWidth,
            drawableHeight: outHeight,
            sourceWidth: frame.width,
            sourceHeight: frame.height,
            fullRange: frame.isFullRange,
            depthBokehEnabled: depthActive,
            depthHeatmapEnabled: depthActive && liveDepthVisualization == .heatmap
        )
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return false }
        guard let compute = commandBuffer.makeComputeCommandEncoder() else { return false }
        compute.label = "LiveGlarePass"

        // Pass 1a: quarter-res linear highlight extract.
        compute.setComputePipelineState(highlightPSO)
        compute.setTexture(frame.yTexture, index: 0)
        compute.setTexture(frame.cbcrTexture, index: 1)
        compute.setTexture(pyramid.level0, index: 2)
        compute.setBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        dispatchThreads(compute, pso: highlightPSO, width: pyramid.level0.width, height: pyramid.level0.height)
        compute.memoryBarrier(scope: .textures)

        // Pass 1b: Dual-Kawase downsample / upsample pyramid.
        let radius = max(configuration.halationRadius, 0.5)
        var offset1 = radius
        var offset2 = radius * 1.6
        encodeKawase(compute, pso: kawaseDownPSO, src: pyramid.level0, dst: pyramid.level1, offset: &offset1)
        compute.memoryBarrier(scope: .textures)
        encodeKawase(compute, pso: kawaseDownPSO, src: pyramid.level1, dst: pyramid.level2, offset: &offset2)
        compute.memoryBarrier(scope: .textures)
        encodeKawase(compute, pso: kawaseUpPSO, src: pyramid.level2, dst: pyramid.up1, offset: &offset2)
        compute.memoryBarrier(scope: .textures)
        encodeKawase(compute, pso: kawaseUpPSO, src: pyramid.up1, dst: pyramid.up0, offset: &offset1)
        compute.memoryBarrier(scope: .textures)

        // Pass 1c: lightweight 16-tap live depth bokeh / heatmap (never Optical23).
        if depthActive, let depthTexture, let bokehOutput = depthBokehTexture {
            var depthConfig = LiveDepthRenderConfiguration()
            depthConfig.isEnabled = true
            depthConfig.visualization = liveDepthVisualization
            depthConfig.focusDistanceMeters = configuration.liveDepthFocusDistanceMeters
            depthConfig.apertureFNumber = configuration.liveDepthApertureFNumber
            depthConfig.focalLengthMm = configuration.liveDepthFocalLengthMm
            var depthUniforms = depthConfig.uniforms(
                outputWidth: bokehOutput.width,
                outputHeight: bokehOutput.height,
                fullRange: frame.isFullRange
            )
            compute.setComputePipelineState(depthBokehPSO)
            compute.setTexture(frame.yTexture, index: 0)
            compute.setTexture(frame.cbcrTexture, index: 1)
            compute.setTexture(depthTexture, index: 2)
            compute.setTexture(bokehOutput, index: 3)
            compute.setBytes(&depthUniforms, length: MemoryLayout<LiveDepthUniforms>.stride, index: 0)
            dispatchThreads(compute, pso: depthBokehPSO, width: bokehOutput.width, height: bokehOutput.height)
            compute.memoryBarrier(scope: .textures)
        }
        compute.endEncoding()

        // Pass 2: full-resolution composite into the drawable.
        guard let render = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else {
            return false
        }
        render.label = "LiveCompositePass"
        render.setRenderPipelineState(renderPSO)
        render.setFragmentBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        render.setFragmentTexture(frame.yTexture, index: 0)
        render.setFragmentTexture(frame.cbcrTexture, index: 1)
        render.setFragmentTexture(pyramid.up0, index: 2)
        if let lut = filmLUTTexture ?? fallbackIdentityLUT {
            render.setFragmentTexture(lut, index: 3)
        }
        if let depthSource = depthActive ? (depthBokehTexture ?? fallbackDepthTexture) : fallbackDepthTexture {
            render.setFragmentTexture(depthSource, index: 4)
        }
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
        if !didScheduleFirstPresented {
            didScheduleFirstPresented = true
            // Erase to `Any` before the conditional cast so both toolchains that statically
            // know `CAMetalDrawable: MTLDrawable` (redundant-cast warning) and those that need
            // the runtime bridge compile warning-free.
            if let metalDrawable = (drawable as Any) as? any MTLDrawable {
                metalDrawable.addPresentedHandler { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.onFirstFramePresented?()
                    }
                }
            } else {
                // Defensive fallback for drawable implementations without MTLDrawable
                // conformance: fire on the next main-actor turn (the short CameraActor
                // deferred-start fallback also backs this up).
                Task { @MainActor [weak self] in
                    self?.onFirstFramePresented?()
                }
            }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        lastEncodeMilliseconds = (CACurrentMediaTime() - start) * 1000.0
        renderedFrameCount += 1
        return true
    }

    // MARK: - Helpers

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

    private func ensureGlowTextures(sourceWidth: Int, sourceHeight: Int) throws -> GlowPyramid {
        let steps = ((configuration.rotationSteps % 4) + 4) % 4
        let rotatedWidth = steps % 2 == 1 ? sourceHeight : sourceWidth
        let rotatedHeight = steps % 2 == 1 ? sourceWidth : sourceHeight
        let quarterW = max(rotatedWidth / 4, 1)
        let quarterH = max(rotatedHeight / 4, 1)
        if let existing = glowPyramid, let key = glowKey, key.width == quarterW, key.height == quarterH {
            return existing
        }
        let level0 = try makeGlowTexture(width: quarterW, height: quarterH)
        let level1 = try makeGlowTexture(width: max(quarterW / 2, 1), height: max(quarterH / 2, 1))
        let level2 = try makeGlowTexture(width: max(quarterW / 4, 1), height: max(quarterH / 4, 1))
        let up1 = try makeGlowTexture(width: level1.width, height: level1.height)
        let up0 = try makeGlowTexture(width: quarterW, height: quarterH)
        let pyramid = GlowPyramid(level0: level0, level1: level1, level2: level2, up1: up1, up0: up0)
        glowPyramid = pyramid
        glowKey = (quarterW, quarterH)
        return pyramid
    }

    private func makeGlowTexture(width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw LivePreviewRendererError.textureAllocationFailed
        }
        return texture
    }

    private func ensureDepthBokehTexture(sourceWidth: Int, sourceHeight: Int) throws -> MTLTexture {
        let outputWidth = max(sourceWidth / 2, 1)
        let outputHeight = max(sourceHeight / 2, 1)
        if let existing = depthBokehTexture,
           let key = depthBokehKey,
           key.width == outputWidth,
           key.height == outputHeight {
            return existing
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outputWidth,
            height: outputHeight,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw LivePreviewRendererError.textureAllocationFailed
        }
        depthBokehTexture = texture
        depthBokehKey = (outputWidth, outputHeight)
        return texture
    }
}
