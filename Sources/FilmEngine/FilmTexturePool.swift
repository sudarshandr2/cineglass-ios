import Metal

/// Actor-owned recycler for transient Film V2 `MTLTexture` intermediates.
///
/// Textures are returned to the pool only after the command buffer that wrote them has
/// completed, so reusing a texture in a later phase is a safe aliasing operation. For a
/// 12 MP capture this keeps only the live phase textures resident (and `drain()` releases
/// them once the render finishes, preventing long-lived GPU memory retention).
final class FilmTexturePool {
    private let device: MTLDevice
    private var available: [String: [MTLTexture]] = [:]
    private(set) var allocationCount = 0
    private(set) var reuseCount = 0

    init(device: MTLDevice) {
        self.device = device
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

    /// Releases every cached transient texture (called when a render finishes).
    func drain() {
        available.removeAll()
    }

    private static func key(width: Int, height: Int, pixelFormat: MTLPixelFormat) -> String {
        "\(width)x\(height):\(pixelFormat.rawValue)"
    }
}
