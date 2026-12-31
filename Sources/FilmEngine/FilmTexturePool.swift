import Metal

/// Actor-owned recycler for transient Film V2 / Spectral V3-V4 `MTLTexture` intermediates.
///
/// Textures are returned to the pool only after the command buffer that wrote them has
/// completed, so reusing a texture in a later phase is a safe aliasing operation. For a
/// 12 MP capture this keeps only the live phase textures resident (and `drain()` releases
/// them once the render finishes, preventing long-lived GPU memory retention).
///
/// Stage 10D-Fix idle-memory trim: `purgeLargeTextures(aboveLongEdge:)` evicts cached
/// export-size intermediates (48 MP `rgba32Float` textures are ~510 MB each) and `drain()`
/// releases every remaining idle entry, so idle viewfinder RAM returns to baseline after
/// `queue:done` / `render:done` and on memory warnings.
final class FilmTexturePool {
    private let device: MTLDevice
    private var available: [String: [MTLTexture]] = [:]
    private(set) var allocationCount = 0
    private(set) var reuseCount = 0
    private(set) var releasedTextureCount = 0
    private(set) var releasedPixelCount = 0

    init(device: MTLDevice) {
        self.device = device
    }

    /// Number of textures currently cached for reuse.
    var cachedTextureCount: Int {
        available.values.reduce(0) { $0 + $1.count }
    }

    /// Total pixel count of every cached texture.
    var cachedPixelCount: Int {
        available.values.reduce(0) { total, bucket in
            total + bucket.reduce(0) { $0 + $1.width * $1.height }
        }
    }

    /// Returns a cached texture matching the descriptor or allocates a fresh one.
    func acquire(width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        let key = Self.key(width: width, height: height, pixelFormat: pixelFormat)
        if var bucket = available[key], let texture = bucket.popLast() {
            available[key] = bucket
            reuseCount += 1
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineError.textureAllocationFailed
        }
        allocationCount += 1
        return texture
    }

    /// Makes a completed texture available for reuse by a later pipeline phase.
    func recycle(_ texture: MTLTexture?) {
        guard let texture else { return }
        let key = Self.key(width: texture.width, height: texture.height, pixelFormat: texture.pixelFormat)
        available[key, default: []].append(texture)
    }

    /// Releases every cached transient texture (called when a render finishes). Returns the
    /// number of textures released.
    @discardableResult
    func drain() -> Int {
        let released = cachedTextureCount
        releasedTextureCount += released
        releasedPixelCount += cachedPixelCount
        available.removeAll()
        return released
    }

    /// Purges cached textures whose long edge exceeds `aboveLongEdge` (default 2048 px — every
    /// 12/24/48 MP full-resolution export intermediate). Returns the number of textures released.
    @discardableResult
    func purgeLargeTextures(aboveLongEdge: Int = 2048) -> Int {
        var released = 0
        for (key, bucket) in available {
            var kept: [MTLTexture] = []
            for texture in bucket {
                let pixels = texture.width * texture.height
                if max(texture.width, texture.height) > aboveLongEdge {
                    released += 1
                    releasedTextureCount += 1
                    releasedPixelCount += pixels
                } else {
                    kept.append(texture)
                }
            }
            if kept.isEmpty {
                available.removeValue(forKey: key)
            } else {
                available[key] = kept
            }
        }
        return released
    }

    private static func key(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> String {
        "\(width)x\(height):\(pixelFormat.rawValue)"
    }
}
