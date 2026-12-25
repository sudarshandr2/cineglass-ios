import Foundation
import Metal

/// Errors raised while building a cached Stage 23 distortion LUT texture.
enum DistortionLUTError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case invalidDimensions
    case textureAllocationFailed
    case uploadFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .invalidDimensions: "Distortion LUT dimensions must be positive."
        case .textureAllocationFailed: "Metal could not allocate the RG32Float distortion LUT texture."
        case .uploadFailed: "Unable to upload the distortion LUT pixel data."
        }
    }
}

/// Cached `RG32Float` Brown-Conrady distortion LUT texture.
struct DistortionLUTTexture: @unchecked Sendable {
    let width: Int
    let height: Int
    let k1: Float
    let k2: Float
    let cropScale: Float
    let texture: MTLTexture
}

/// Non-`MainActor` actor caching Stage 23 `RG32Float` Brown-Conrady distortion
/// LUT textures keyed by `(width, height, k1, k2)`.
actor DistortionLUTGenerator {
    private struct CacheKey: Hashable {
        let width: Int
        let height: Int
        let k1Micro: Int
        let k2Micro: Int
    }

    private let device: MTLDevice?
    private var cache: [CacheKey: DistortionLUTTexture] = [:]

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        self.device = device
    }

    /// Quantizes distortion coefficients to 1e-6 for stable cache keys.
    nonisolated static func quantized(_ value: Float) -> Int {
        Int((Double(value) * 1_000_000.0).rounded())
    }

    /// Returns (building and caching on first use) the distortion LUT texture.
    func lut(width: Int, height: Int, k1: Float, k2: Float) throws -> DistortionLUTTexture {
        guard let device else {
            throw DistortionLUTError.metalUnavailable
        }
        let w = width
        let h = height
        guard w > 0, h > 0 else {
            throw DistortionLUTError.invalidDimensions
        }
        let key = CacheKey(
            width: w,
            height: h,
            k1Micro: Self.quantized(k1),
            k2Micro: Self.quantized(k2)
        )
        if let cached = cache[key] {
            return cached
        }
        let computed = DistortionLUTMath.lutValues(width: w, height: h, k1: k1, k2: k2)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rg32Float,
            width: w,
            height: h,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw DistortionLUTError.textureAllocationFailed
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: w, height: h, depth: 1)
        )
        let copied: Bool = computed.values.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: w * 2 * MemoryLayout<Float>.stride
            )
            return true
        }
        guard copied else {
            throw DistortionLUTError.uploadFailed
        }
        let result = DistortionLUTTexture(
            width: w,
            height: h,
            k1: k1,
            k2: k2,
            cropScale: computed.cropScale,
            texture: texture
        )
        cache[key] = result
        return result
    }

    /// Number of cached LUT textures.
    func cachedCount() -> Int {
        cache.count
    }

    /// Drops every cached LUT texture.
    func clearCache() {
        cache.removeAll()
    }
}
