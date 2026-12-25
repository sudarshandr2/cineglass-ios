import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal

/// Errors raised while converting RAW / HEIF / JPEG capture bytes into linear scene-referred light.
enum RawDemosaicError: Error, LocalizedError, Sendable, Equatable {
    case noImageData
    case rawFilterUnavailable
    case imageDecodeFailed
    case textureCreationFailed
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .noImageData: "The capture payload contained no RAW or companion image data."
        case .rawFilterUnavailable: "CIRAWFilter could not open the RAW image data."
        case .imageDecodeFailed: "CGImageSource could not decode the companion image data."
        case .textureCreationFailed: "Metal could not allocate the linear demosaic texture."
        case .renderFailed: "Core Image could not render the linear demosaic texture."
        }
    }
}

/// Film V2 Step 1 — RAW demosaic / linear sRGB input decode.
///
/// * Apple ProRAW / Bayer RAW (`CIRAWFilter`): strictly neutral — zero boost, zero shadow
///   boost, zero luminance/chroma noise reduction, no gamut mapping, zero baseline exposure —
///   rendered into a linear sRGB `rgba16Float` `MTLTexture` at full resolution.
/// * Non-RAW HEIF / JPEG fallback (`CGImageSource` + `CGContext`): sRGB decoded and converted
///   with the exact inverse sRGB EOTF from `ref_film_v2.srgb_eotf` into an `rgba32Float` linear
///   sRGB texture, with an inverse rational shoulder for any extended (> 1.0) highlight encoding.
enum RawDemosaic {
    /// Converts a captured payload into a full-resolution linear sRGB Metal texture.
    static func makeLinearTexture(
        from payload: CapturedFramePayload,
        device: MTLDevice
    ) throws -> MTLTexture {
        if let raw = payload.rawDNGData, !raw.isEmpty {
            return try demosaicRAW(data: raw, pixelWidth: payload.pixelWidth, pixelHeight: payload.pixelHeight, device: device)
        }
        if let companion = payload.heifData, !companion.isEmpty {
            return try linearFromEncodedImage(data: companion, device: device)
        }
        throw RawDemosaicError.noImageData
    }

    /// Strictly neutral `CIRAWFilter` demosaic rendered into linear sRGB light.
    static func demosaicRAW(
        data: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        device: MTLDevice
    ) throws -> MTLTexture {
        guard let filter = CIRAWFilter(imageData: data) else {
            throw RawDemosaicError.rawFilterUnavailable
        }
        // Strictly neutral decode: no tone shaping, boost, denoise, or gamut mapping.
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.luminanceNoiseReductionAmount = 0
        filter.colorNoiseReductionAmount = 0
        filter.isGamutMappingEnabled = false
        filter.baselineExposure = 0

        guard let outputImage = filter.outputImage else {
            throw RawDemosaicError.rawFilterUnavailable
        }
        let extent = outputImage.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 0, height > 0 else {
            throw RawDemosaicError.rawFilterUnavailable
        }
        guard let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB) else {
            throw RawDemosaicError.renderFailed
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RawDemosaicError.textureCreationFailed
        }

        let normalized = outputImage.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let options: [CIContextOption: Any] = [
            .workingColorSpace: linearSpace,
            .outputColorSpace: linearSpace,
            .cacheIntermediates: false
        ]
        let context = CIContext(mtlDevice: device, options: options)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.render(normalized, to: texture, commandBuffer: nil, bounds: bounds, colorSpace: linearSpace)
        _ = pixelWidth
        _ = pixelHeight
        return texture
    }

    /// Fallback path for HEIF / JPEG captures and Darkroom imports (ProRAW-free photos).
    ///
    /// Non-identity EXIF orientations (common in Photos library HEIC / JPEG imports) are baked in
    /// through ImageIO's full-resolution transforming thumbnail path so the linear texture is
    /// upright and shares the orientation of the Photos preview.
    static func linearFromEncodedImage(data: Data, device: MTLDevice) throws -> MTLTexture {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw RawDemosaicError.imageDecodeFailed
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        var decoded: CGImage?
        if orientation != 1, sourceWidth > 0, sourceHeight > 0 {
            let uprightOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(sourceWidth, sourceHeight)
            ]
            decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, uprightOptions as CFDictionary)
        }
        if decoded == nil {
            decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image = decoded else {
            throw RawDemosaicError.imageDecodeFailed
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw RawDemosaicError.imageDecodeFailed
        }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw RawDemosaicError.imageDecodeFailed
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RawDemosaicError.textureCreationFailed
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))

        // Preferred path: 32-bit float RGBA context preserves extended (> 1.0) highlights so the
        // rational shoulder can be inverted before inverse sRGB EOTF.
        var floatPixels = [Float](repeating: 0, count: width * height * 4)
        let floatBitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
        )
        let drewFloat: Bool = floatPixels.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 32,
                      bytesPerRow: width * 4 * MemoryLayout<Float>.stride,
                      space: sRGB,
                      bitmapInfo: floatBitmapInfo.rawValue
                  ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        if drewFloat {
            for index in 0..<(width * height) {
                let offset = index * 4
                floatPixels[offset] = inverseDisplayTransfer(floatPixels[offset])
                floatPixels[offset + 1] = inverseDisplayTransfer(floatPixels[offset + 1])
                floatPixels[offset + 2] = inverseDisplayTransfer(floatPixels[offset + 2])
                floatPixels[offset + 3] = 1.0
            }
            let copied = writeFloatTexture(texture, pixels: floatPixels, region: region, bytesPerRow: width * 4 * MemoryLayout<Float>.stride)
            guard copied else { throw RawDemosaicError.textureCreationFailed }
            return texture
        }

        // Fallback: 8-bit sRGB RGBA context (standard contrast-stretched display-referred images).
        var encoded = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = encoded.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw RawDemosaicError.imageDecodeFailed
        }
        var pixels = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            let offset = index * 4
            pixels[offset] = inverseDisplayTransfer(Float(encoded[offset]) / 255.0)
            pixels[offset + 1] = inverseDisplayTransfer(Float(encoded[offset + 1]) / 255.0)
            pixels[offset + 2] = inverseDisplayTransfer(Float(encoded[offset + 2]) / 255.0)
            pixels[offset + 3] = 1.0
        }
        let copied = writeFloatTexture(texture, pixels: pixels, region: region, bytesPerRow: width * 4 * MemoryLayout<Float>.stride)
        guard copied else {
            throw RawDemosaicError.textureCreationFailed
        }
        return texture
    }

    private static func writeFloatTexture(
        _ texture: MTLTexture,
        pixels: [Float],
        region: MTLRegion,
        bytesPerRow: Int
    ) -> Bool {
        pixels.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            return true
        }
    }

    // MARK: Transfer functions (mirror ref_film_v2.srgb_eotf / extend_sensor_clip)

    /// Exact inverse sRGB EOTF for display-encoded values in `[0, 1]` (ref_film_v2.srgb_eotf).
    static func srgbEOTF(_ encoded: Float) -> Float {
        let e = min(max(encoded, 0.0), 1.0)
        if e <= 0.04045 {
            return e / 12.92
        }
        return Float(pow(Double((e + 0.055) / 1.055), 2.4))
    }

    /// Extended inverse sRGB EOTF for HDR display-referred encodings above 1.0.
    static func srgbEOTFExtended(_ encoded: Float) -> Float {
        if encoded <= 1.0 {
            return srgbEOTF(encoded)
        }
        let e = min(encoded, 100.0)
        return Float(pow(Double((e + 0.055) / 1.055), 2.4))
    }

    /// Inverse of the smooth rational highlight shoulder (`extend_sensor_clip` / `filmExtendSensorClip`).
    ///
    /// Recovers the pre-compression magnitude for a linear value compressed above `clipLevel`:
    /// `x = c + L·(y−c) / (L − (y−c))`, matching the Python reference asymptote at `c + L`.
    static func invertHighlightShoulder(
        _ value: Float,
        clipLevel: Float = 1.0,
        headroom: Float = 16.0
    ) -> Float {
        guard value > clipLevel else { return value }
        let bigL = max(headroom, 1e-6)
        let delta = min(value - clipLevel, bigL * 0.999)
        return clipLevel + bigL * delta / (bigL - delta)
    }

    private static func inverseDisplayTransfer(_ encoded: Float) -> Float {
        let linear = srgbEOTFExtended(encoded)
        if linear > 1.0 {
            return invertHighlightShoulder(linear)
        }
        return linear
    }
}
