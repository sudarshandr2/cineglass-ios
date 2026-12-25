import CoreGraphics
import CoreImage
import Foundation
import Metal

/// Scene-linear working colour space of the Chromagraph film graph.
enum WorkingColorSpace: String, Sendable, Codable, Hashable {
    /// ACEScg (AP1 primaries, D60 white) — default for the Chromagraph pipeline.
    case acesCG
    /// ITU-R BT.2020 linear (D65 white).
    case linearRec2020

    /// Matching CoreGraphics linear working space.
    var cgColorSpace: CGColorSpace {
        let primary: CFString = (self == .acesCG) ? CGColorSpace.acescgLinear : CGColorSpace.linearITUR_2020
        if let space = CGColorSpace(name: primary) {
            return space
        }
        if let fallback = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) {
            return fallback
        }
        return CGColorSpaceCreateDeviceRGB()
    }
}

/// A decoded, flat scene-linear negative held in an `rgba16Float` Metal texture.
struct DecodedLinearNegative: @unchecked Sendable {
    /// `.rgba16Float` texture in `workingSpace`, sanitized to finite non-negative light.
    let texture: MTLTexture
    let workingSpace: WorkingColorSpace
    /// Native sensor dimensions reported by `CIRAWFilter.nativeSize`.
    let fullSensorSize: CGSize
    /// `true` when this texture is a downsampled scrub proxy (<= `maxLongEdge`).
    let isProxy: Bool
    /// Output width / full sensor long edge (`1.0` for full-resolution decodes, `0.5` for a
    /// 1280px proxy of a 2560px sensor, …). Drives pixel-locked grain scaling.
    let scaleFactor: Float
}

/// Errors raised by `SceneLinearDecoder`.
enum SceneLinearDecodeError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedRAWFile(String)
    case emptyOutputImage
    case textureAllocationFailed
    case commandBufferFailed
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .unsupportedRAWFile(let name): "CIRAWFilter could not open \(name)."
        case .emptyOutputImage: "CIRAWFilter produced an empty image."
        case .textureAllocationFailed: "Failed to allocate scene-linear rgba16Float MTLTexture."
        case .commandBufferFailed: "Failed to create Metal command buffer."
        case .renderFailed: "Core Image could not render the scene-linear negative into Metal."
        }
    }
}

/// Decodes DNG negatives strictly into flat, extended-range, scene-linear floating-point Metal
/// textures and caches downsampled proxies for instant 60 fps slider scrubbing and live preview.
///
/// Every `CIRAWFilter` look control is forced to zero (`boostAmount`, `boostShadowAmount`,
/// `localToneMapAmount`, `contrastAmount`, `detailAmount`, `sharpnessAmount`,
/// `luminanceNoiseReductionAmount`, `colorNoiseReductionAmount`, `extendedDynamicRangeAmount`,
/// `exposure`, `baselineExposure`, `shadowBias`, `isGamutMappingEnabled = false`) so the output is
/// linear sensor response with only the DNG ColorMatrix + as-shot white balance applied. Core
/// Image renders directly into a private `.rgba16Float` `MTLTexture` in `workingSpace` (ACEScg by
/// default) — no 8-bit or display-referred intermediate is ever created.
actor SceneLinearDecoder {
    static let defaultProxyLongEdge: CGFloat = 1280.0
    static let defaultProxyCacheLimit = 6

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let ciContext: CIContext
    private let workingSpace: WorkingColorSpace
    private var proxyCache: [URL: DecodedLinearNegative] = [:]
    private var proxyLRUOrder: [URL] = []
    private let maxCachedProxies: Int

    init(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        workingSpace: WorkingColorSpace = .acesCG,
        maxCachedProxies: Int = SceneLinearDecoder.defaultProxyCacheLimit
    ) {
        self.device = device
        self.commandQueue = commandQueue
        self.workingSpace = workingSpace
        self.maxCachedProxies = max(maxCachedProxies, 1)
        self.ciContext = CIContext(
            mtlCommandQueue: commandQueue,
            options: [
                .workingColorSpace: workingSpace.cgColorSpace,
                .workingFormat: CIFormat.RGBAh,
                .cacheIntermediates: false,
                .allowLowPower: false
            ]
        )
    }

    // MARK: - Proxy cache API

    /// Decodes (or returns the LRU-cached) <=`maxLongEdge` scene-linear proxy of a DNG file.
    func decodeProxy(dngURL: URL, maxLongEdge: CGFloat = SceneLinearDecoder.defaultProxyLongEdge) async throws -> DecodedLinearNegative {
        if let cached = proxyCache[dngURL] {
            proxyLRUOrder.removeAll { $0 == dngURL }
            proxyLRUOrder.append(dngURL)
            return cached
        }
        let decoded = try await decode(
            source: .url(dngURL),
            maxLongEdge: maxLongEdge > 0 ? maxLongEdge : nil,
            isProxy: true
        )
        if proxyCache.count >= maxCachedProxies, let oldest = proxyLRUOrder.first {
            proxyLRUOrder.removeFirst()
            proxyCache.removeValue(forKey: oldest)
        }
        proxyCache[dngURL] = decoded
        proxyLRUOrder.append(dngURL)
        return decoded
    }

    /// Decodes a DNG held in memory (e.g. an imported PhotosPicker / Files DNG) as a proxy.
    func decodeProxy(dngData: Data, label: String = "imported.dng", maxLongEdge: CGFloat = SceneLinearDecoder.defaultProxyLongEdge) async throws -> DecodedLinearNegative {
        let trimmed = label.isEmpty ? "imported.dng" : label
        return try await decode(
            source: .data(dngData, label: trimmed),
            maxLongEdge: maxLongEdge > 0 ? maxLongEdge : nil,
            isProxy: true
        )
    }

    /// Decodes the full sensor resolution (no scale factor) for export.
    func decodeFullResolution(dngURL: URL) async throws -> DecodedLinearNegative {
        try await decode(source: .url(dngURL), maxLongEdge: nil, isProxy: false)
    }

    /// Decodes full sensor resolution from in-memory DNG bytes.
    func decodeFullResolution(dngData: Data, label: String = "imported.dng") async throws -> DecodedLinearNegative {
        let trimmed = label.isEmpty ? "imported.dng" : label
        return try await decode(source: .data(dngData, label: trimmed), maxLongEdge: nil, isProxy: false)
    }

    /// Number of proxies currently cached.
    func cachedProxyCount() -> Int {
        proxyCache.count
    }

    /// Clears every cached proxy texture.
    func clearProxyCache() {
        proxyCache.removeAll()
        proxyLRUOrder.removeAll()
    }

    // MARK: - Decoding

    private enum Source {
        case url(URL)
        case data(Data, label: String)
    }

    private func makeRawFilter(source: Source) throws -> CIRAWFilter {
        switch source {
        case .url(let url):
            guard let filter = CIRAWFilter(imageURL: url) else {
                throw SceneLinearDecodeError.unsupportedRAWFile(url.lastPathComponent)
            }
            return filter
        case .data(let data, let label):
            guard let filter = CIRAWFilter(imageData: data) else {
                throw SceneLinearDecodeError.unsupportedRAWFile(label)
            }
            return filter
        }
    }

    private func decode(
        source: Source,
        maxLongEdge: CGFloat?,
        isProxy: Bool
    ) async throws -> DecodedLinearNegative {
        // Configure and schedule the Core Image render inside an autoreleasepool so CIRAWFilter,
        // CIImage, CIContext and any full-resolution intermediate buffers release immediately
        // once the GPU commands are encoded (never piling up across Darkroom / export passes).
        // Keep the command buffer + render task alive until after the completion wait.
        let scheduled: (
            texture: MTLTexture,
            fullSize: CGSize,
            scale: Float,
            task: CIRenderTask,
            commandBuffer: MTLCommandBuffer
        ) = try autoreleasepool {
            let rawFilter = try makeRawFilter(source: source)
            // Canonical neutral recipe: zero ISP look / tone-map / NR / sharpening controls,
            // safely guarded per selector (newer CIRAWFilterImpl may omit SDK-declared setters).
            RawDemosaic.configureNeutralFilter(rawFilter)

            let filterObject = rawFilter as NSObject
            let fullSize: CGSize
            if filterObject.responds(to: NSSelectorFromString("nativeSize")) {
                fullSize = rawFilter.nativeSize
            } else if let output = rawFilter.outputImage {
                fullSize = output.extent.size
            } else {
                throw SceneLinearDecodeError.emptyOutputImage
            }
            var scale: Float = 1.0
            if let maxEdge = maxLongEdge, maxEdge > 1 {
                let longest = max(fullSize.width, fullSize.height)
                if longest > maxEdge {
                    scale = Float(maxEdge / longest)
                    if filterObject.responds(to: NSSelectorFromString("setScaleFactor:")) {
                        rawFilter.scaleFactor = scale
                    } else {
                        scale = 1.0
                    }
                }
            }
            guard let outputImage = rawFilter.outputImage else {
                throw SceneLinearDecodeError.emptyOutputImage
            }
            let extent = outputImage.extent.integral
            let width = Int(extent.width)
            let height = Int(extent.height)
            guard width > 0, height > 0 else {
                throw SceneLinearDecodeError.emptyOutputImage
            }

            let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: width,
                height: height,
                mipmapped: false
            )
            textureDescriptor.usage = [.shaderRead, .shaderWrite]
            textureDescriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: textureDescriptor) else {
                throw SceneLinearDecodeError.textureAllocationFailed
            }
            guard let commandBuffer = commandQueue.makeCommandBuffer() else {
                throw SceneLinearDecodeError.commandBufferFailed
            }
            let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: commandBuffer)
            destination.colorSpace = workingSpace.cgColorSpace
            destination.isFlipped = true
            let renderTask = try ciContext.startTask(toRender: outputImage, from: extent, to: destination, at: .zero)
            return (texture, fullSize, scale, renderTask, commandBuffer)
        }

        let commandBuffer = scheduled.commandBuffer
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        if commandBuffer.status != .completed {
            throw SceneLinearDecodeError.renderFailed
        }
        withExtendedLifetime(scheduled.task) {}
        return DecodedLinearNegative(
            texture: scheduled.texture,
            workingSpace: workingSpace,
            fullSensorSize: scheduled.fullSize,
            isProxy: isProxy,
            scaleFactor: scheduled.scale
        )
    }
}
