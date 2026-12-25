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
/// Stage 9A P0 forensic hardening:
/// * **Neutral `CIRAWFilter`**: every look/tone/NR/sharpening control is explicitly switched off
///   (`boost`, `boostShadow`, `localToneMap`, `contrast`, `detail`, luminance/chroma NR, gamut
///   mapping, EDR) and baseline exposure / shadow bias / exposure are zeroed so Apple ProRAW and
///   Bayer DNG decode to **scene-linear** light where a neutral mid-gray lands near `0.18`, never
///   as a display-referred Smart HDR image with values above `1.0`. As-shot white balance (the
///   camera's neutral chromaticity) is preserved unless the caller supplies a valid override.
/// * **Explicit IEEE-754 half-float packing**: RAW pixels are rendered by Core Image into a
///   tightly packed `RGBAh` bitmap, sanitized (non-finite / negative → 0, clamped to the linear
///   headroom bound), and uploaded with `bytesPerRow = width × 8` into an `rgba16Float` texture —
///   `Float32` or raw `UInt16` bits are never copied into a half-float texture.
/// * **HEIF / JPEG fallback**: orientation is baked through ImageIO, the image is drawn into an
///   sRGB context with an explicitly aligned `bytesPerRow`, each row is read with that stride, and
///   the exact inverse sRGB EOTF converts display-encoded values back into `[0, 1]` linear light.
enum RawDemosaic {
    /// Maximum linear radiance accepted from `CIRAWFilter` (linear sRGB, mid-gray = 0.18).
    /// Values above this are clamped so a malformed decode can never poison downstream stages.
    static let maximumLinearRadiance: Float = 64.0
    /// Luma above which a pixel counts as "clipped" for the RAW decode health check.
    static let clippedLumaThreshold: Float = 4.0

    /// Linear exposure health of a decoded RAW frame (used to reject pathological decodes).
    struct LinearExposureHealth: Sendable, Equatable {
        let pixelCount: Int
        let meanLuma: Float
        let clippedFraction: Float
        let nonFiniteCount: Int

        /// `true` when the decode is clearly broken (e.g. an all-white frame from a bad tone map).
        /// A legitimate capture never has > 50 % of pixels above 4.0 linear luma with a mean > 2.0,
        /// nor > 95 % clipped pixels, so such a decode falls back to the companion HEIF if present.
        var isPathological: Bool {
            guard pixelCount > 0 else { return false }
            if clippedFraction > 0.95 { return true }
            if meanLuma > 2.0, clippedFraction > 0.50 { return true }
            return false
        }
    }

    /// Converts a captured payload into a full-resolution linear sRGB Metal texture.
    ///
    /// RAW data is demosaiced with the neutral filter recipe above. If that decode is
    /// pathological (or fails) and a companion HEIF/JPEG exists, the companion is decoded instead
    /// so a capture can never render as a blown-out white frame.
    static func makeLinearTexture(
        from payload: CapturedFramePayload,
        device: MTLDevice
    ) throws -> MTLTexture {
        let companion = payload.heifData.flatMap { $0.isEmpty ? nil : $0 }
        if let raw = payload.rawDNGData, !raw.isEmpty {
            do {
                let decoded = try autoreleasepool {
                    try demosaicRAWWithHealth(data: raw, device: device)
                }
                if decoded.health.isPathological, let companion {
                    if let fallback = try? autoreleasepool(invoking: {
                        try linearFromEncodedImage(data: companion, device: device)
                    }) {
                        return fallback
                    }
                }
                return decoded.texture
            } catch {
                if let companion {
                    return try autoreleasepool {
                        try linearFromEncodedImage(data: companion, device: device)
                    }
                }
                throw error
            }
        }
        if let companion {
            return try autoreleasepool {
                try linearFromEncodedImage(data: companion, device: device)
            }
        }
        throw RawDemosaicError.noImageData
    }

    /// Strictly neutral `CIRAWFilter` demosaic rendered into linear sRGB light (`rgba16Float`).
    static func demosaicRAW(
        data: Data,
        pixelWidth: Int,
        pixelHeight: Int,
        device: MTLDevice
    ) throws -> MTLTexture {
        _ = pixelWidth
        _ = pixelHeight
        return try demosaicRAWWithHealth(data: data, device: device).texture
    }

    /// Strictly neutral `CIRAWFilter` demosaic plus a pixel-exposure health report.
    static func demosaicRAWWithHealth(
        data: Data,
        device: MTLDevice,
        neutralChromaticity: CGPoint? = nil
    ) throws -> (texture: MTLTexture, health: LinearExposureHealth) {
        guard let filter = CIRAWFilter(imageData: data) else {
            throw RawDemosaicError.rawFilterUnavailable
        }
        configureNeutralFilter(filter, neutralChromaticity: neutralChromaticity)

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
        let pixelCount = width * height
        var halfBits = [UInt16](repeating: 0, count: pixelCount * 4)

        let normalized = outputImage.transformed(
            by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
        )
        let options: [CIContextOption: Any] = [
            .workingColorSpace: linearSpace,
            .outputColorSpace: linearSpace,
            .cacheIntermediates: false
        ]
        let context = autoreleasepool { CIContext(mtlDevice: device, options: options) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let rendered: Bool = halfBits.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            context.render(
                normalized,
                toBitmap: base,
                rowBytes: width * 4 * MemoryLayout<UInt16>.stride,
                bounds: bounds,
                format: .RGBAh,
                colorSpace: linearSpace
            )
            return true
        }
        guard rendered else {
            throw RawDemosaicError.renderFailed
        }
        let health = sanitizeHalfFloatRGBAInPlace(
            &halfBits,
            pixelCount: pixelCount,
            maximumLinearValue: maximumLinearRadiance
        )
        let texture = try makeHalfFloatTexture(bits: halfBits, width: width, height: height, device: device)
        return (texture, health)
    }

    /// Applies the canonical linear ProRAW / Bayer RAW recipe (WWDC21 "Capture and process ProRAW"):
    /// zero baseline exposure, shadow bias, boost, local tone map, contrast, detail, noise
    /// reduction, EDR and gamut mapping. The camera's as-shot neutral chromaticity is preserved.
    static func configureNeutralFilter(
        _ filter: CIRAWFilter,
        neutralChromaticity: CGPoint? = nil
    ) {
        filter.isEnabled = true
        filter.isDraftModeEnabled = false
        // Exposure & tone controls: all neutral ⇒ linear scene response (mid-gray ≈ 0.18).
        filter.baselineExposure = 0
        filter.exposure = 0
        filter.shadowBias = 0
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.localToneMapAmount = 0
        filter.contrastAmount = 0
        filter.detailAmount = 0
        // Noise reduction & domain shaping are disabled: film grain / optical halation need
        // honest sensor data, and Apple's NR / gamut mapping / EDR all distort linear light.
        filter.luminanceNoiseReductionAmount = 0
        filter.colorNoiseReductionAmount = 0
        filter.extendedDynamicRangeAmount = 0
        filter.isGamutMappingEnabled = false
        // Highlight recovery reconstructs over-exposed channels from neighboring data and avoids
        // magenta sensor-clip artifacts, so it stays on when the current RAW supports it.
        // The explicit property is iOS 26+; earlier systems keep their default (enabled).
        if #available(iOS 26.0, *) {
            filter.isHighlightRecoveryEnabled = true
        }
        // White balance: keep the camera's as-shot neutral unless a valid override is supplied.
        if let neutralChromaticity,
           neutralChromaticity.x.isFinite, neutralChromaticity.y.isFinite,
           neutralChromaticity.x > 0.05, neutralChromaticity.x < 0.95,
           neutralChromaticity.y > 0.05, neutralChromaticity.y < 0.95 {
            filter.neutralChromaticity = neutralChromaticity
        }
    }

    // MARK: - Half-float conversion & sanitizing

    /// Sanitizes interleaved RGBA IEEE-754 binary16 pixels in place and reports exposure health.
    ///
    /// Non-finite and negative samples become `0`, values above `maximumLinearValue` are clamped,
    /// alpha becomes `1.0`, and the sanitized IEEE half bit patterns stay exactly what an
    /// `rgba16Float` `MTLTexture` expects (`bytesPerRow = width × 8`).
    @discardableResult
    static func sanitizeHalfFloatRGBAInPlace(
        _ bits: inout [UInt16],
        pixelCount: Int,
        maximumLinearValue: Float = RawDemosaic.maximumLinearRadiance
    ) -> LinearExposureHealth {
        guard pixelCount > 0, bits.count >= pixelCount * 4 else {
            return LinearExposureHealth(pixelCount: 0, meanLuma: 0, clippedFraction: 0, nonFiniteCount: 0)
        }
        let ceiling = max(maximumLinearValue, 1.0)
        var lumaSum: Double = 0
        var clippedCount = 0
        var nonFiniteCount = 0
        let oneBits = Float16(1.0).bitPattern
        for index in 0..<pixelCount {
            let offset = index * 4
            var rgb = SIMD3<Float>(0, 0, 0)
            for channel in 0..<3 {
                let raw = bits[offset + channel]
                if raw == 0 || raw == 0x8000 {
                    // Fast path: ±0.0 stays zero.
                    bits[offset + channel] = 0
                    continue
                }
                let value = Float(Float16(bitPattern: raw))
                let sanitized: Float
                if value.isFinite {
                    sanitized = min(max(value, 0), ceiling)
                } else {
                    // +Inf (blown decode) clamps to the ceiling; NaN / -Inf become black.
                    sanitized = value > 0 ? ceiling : 0
                    nonFiniteCount += 1
                }
                bits[offset + channel] = Float16(sanitized).bitPattern
                rgb[channel] = sanitized
            }
            bits[offset + 3] = oneBits
            let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
            lumaSum += Double(luma)
            if luma > clippedLumaThreshold {
                clippedCount += 1
            }
        }
        let count = Double(pixelCount)
        return LinearExposureHealth(
            pixelCount: pixelCount,
            meanLuma: Float(lumaSum / count),
            clippedFraction: Float(Double(clippedCount) / count),
            nonFiniteCount: nonFiniteCount
        )
    }

    /// Packs a float into sanitized IEEE-754 binary16 bits (non-finite / negative → 0).
    static func halfBits(_ value: Float, maximumLinearValue: Float = RawDemosaic.maximumLinearRadiance) -> UInt16 {
        guard value.isFinite else {
            return value > 0 ? Float16(max(maximumLinearValue, 1.0)).bitPattern : 0
        }
        return Float16(min(max(value, 0), max(maximumLinearValue, 1.0))).bitPattern
    }

    /// Creates an `rgba16Float` shared texture and uploads tightly packed half-float RGBA pixels.
    static func makeHalfFloatTexture(
        bits: [UInt16],
        width: Int,
        height: Int,
        device: MTLDevice
    ) throws -> MTLTexture {
        guard width > 0, height > 0, bits.count == width * height * 4 else {
            throw RawDemosaicError.textureCreationFailed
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
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let rowBytes = width * 4 * MemoryLayout<UInt16>.stride
        let copied: Bool = bits.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: rowBytes)
            return true
        }
        guard copied else {
            throw RawDemosaicError.textureCreationFailed
        }
        return texture
    }

    // MARK: - HEIF / JPEG fallback decode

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
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )

        // Preferred path: 32-bit float RGBA sRGB context with a 64-byte aligned row stride.
        // CGContext stores display-encoded (non-linear) sRGB floats; the exact inverse sRGB EOTF
        // below turns them into linear light in [0, 1] (extended highlights keep the shoulder
        // inversion). Each row is read back with the *actual* aligned bytesPerRow.
        if let floatPixels = drawSRGBFloatPixels(image: image, width: width, height: height, colorSpace: sRGB) {
            var linear = [Float](repeating: 0, count: width * height * 4)
            for index in 0..<(width * height) {
                let offset = index * 4
                linear[offset] = inverseDisplayTransfer(floatPixels[offset])
                linear[offset + 1] = inverseDisplayTransfer(floatPixels[offset + 1])
                linear[offset + 2] = inverseDisplayTransfer(floatPixels[offset + 2])
                linear[offset + 3] = 1.0
            }
            let copied = writeFloatTexture(
                texture,
                pixels: linear,
                region: region,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
            guard copied else { throw RawDemosaicError.textureCreationFailed }
            return texture
        }

        // Fallback: 8-bit sRGB RGBA context (byteOrder32Big + premultipliedLast = RGBA in memory),
        // again with an explicitly aligned bytesPerRow and row-by-row readback.
        guard let encoded = drawSRGB8BitPixels(image: image, width: width, height: height, colorSpace: sRGB) else {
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
        let copied = writeFloatTexture(
            texture,
            pixels: pixels,
            region: region,
            bytesPerRow: width * 4 * MemoryLayout<Float>.stride
        )
        guard copied else {
            throw RawDemosaicError.textureCreationFailed
        }
        return texture
    }

    /// 64-byte aligned row stride for 8-bit RGBA pixels.
    static func alignedRowBytes(width: Int, bytesPerPixel: Int, alignment: Int = 64) -> Int {
        let raw = max(width, 1) * max(bytesPerPixel, 1)
        let align = max(alignment, 1)
        return ((raw + align - 1) / align) * align
    }

    /// Draws `image` into an sRGB 32-bit float RGBA context with a 64-byte aligned stride and
    /// returns tightly packed RGBA display-encoded floats (length `width * height * 4`).
    static func drawSRGBFloatPixels(
        image: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> [Float]? {
        let rowBytes = alignedRowBytes(width: width, bytesPerPixel: 4 * MemoryLayout<Float>.stride)
        var canvas = [UInt8](repeating: 0, count: rowBytes * height)
        let floatBitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
        )
        let drew: Bool = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 32,
                      bytesPerRow: rowBytes,
                      space: colorSpace,
                      bitmapInfo: floatBitmapInfo.rawValue
                  ) else {
                return false
            }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var pixels = [Float](repeating: 0, count: width * height * 4)
        canvas.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for y in 0..<height {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float.self)
                let outRow = y * width * 4
                for x in 0..<(width * 4) {
                    pixels[outRow + x] = row[x]
                }
            }
        }
        return pixels
    }

    /// Draws `image` into an sRGB 8-bit RGBA context (`byteOrder32Big | premultipliedLast`) with
    /// a 64-byte aligned stride and returns tightly packed RGBA bytes (length `width * height * 4`).
    static func drawSRGB8BitPixels(
        image: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> [UInt8]? {
        let rowBytes = alignedRowBytes(width: width, bytesPerPixel: 4)
        var canvas = [UInt8](repeating: 0, count: rowBytes * height)
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drew: Bool = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: rowBytes,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let sourceStart = y * rowBytes
            let targetStart = y * width * 4
            for x in 0..<(width * 4) {
                pixels[targetStart + x] = canvas[sourceStart + x]
            }
        }
        return pixels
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
        guard encoded.isFinite else { return encoded > 0 ? 1 : 0 }
        let e = min(max(encoded, 0.0), 1.0)
        if e <= 0.04045 {
            return e / 12.92
        }
        return Float(pow(Double((e + 0.055) / 1.055), 2.4))
    }

    /// Extended inverse sRGB EOTF for HDR display-referred encodings above 1.0.
    static func srgbEOTFExtended(_ encoded: Float) -> Float {
        guard encoded.isFinite else { return encoded > 0 ? 1 : 0 }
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
