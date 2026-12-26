import CoreGraphics
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Typed failures from the PhotoKit save / EXIF export path.
enum PhotoKitSaveError: Error, LocalizedError, Sendable, Equatable {
    case permissionDenied
    case encodingFailed
    /// Photos rejected the asset; `reason` is a concise human-readable cause (permission text or
    /// the exact `NSError` domain/code/message) so a failed save is never opaque.
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Photos permission denied — enable Photos access in Settings to save captures."
        case .encodingFailed:
            "CineGlass could not encode the rendered film image."
        case .saveFailed(let reason):
            "Couldn't save to Photos · \(reason)"
        }
    }
}

/// One Photos resource planned for a `PHAssetCreationRequest` save (pure, unit-testable).
struct PhotoKitResourceSpec: Sendable, Equatable {
    enum Kind: String, Sendable {
        case photo
        case alternatePhoto
    }

    let kind: Kind
    let data: Data
    let uniformTypeIdentifier: String?
}

/// Pure resource plan for one Photos asset: proves the rendered graded image is the primary
/// `.photo` resource and that any RAW archive can only ever be an alternate resource.
struct PhotoKitSavePlan: Sendable, Equatable {
    let resources: [PhotoKitResourceSpec]

    var primaryPhotoData: Data? {
        resources.first(where: { $0.kind == .photo })?.data
    }

    var alternateResources: [PhotoKitResourceSpec] {
        resources.filter { $0.kind == .alternatePhoto }
    }
}

/// PhotoKit saver + custom cinema EXIF encoder for Film V2 renders.
///
/// Off-MainActor actor: requests add-only Photos authorization, embeds lens/film metadata
/// (`ExifLensModel`, 35mm focal length, aperture, shutter, ISO, `TIFFSoftware == "CineGlass"`,
/// structured JSON `ExifUserComment`) and saves the encoded HEIC / JPEG bytes through
/// `PHAssetCreationRequest` so the embedded EXIF survives intact in Apple Photos.
actor PhotoKitSaver {
    static let shared = PhotoKitSaver()

    // MARK: Save

    /// Saves encoded image bytes (HEIC with JPEG fallback) to the Photos library.
    func save(encodedData: Data) async throws {
        try await save(encodedData: encodedData, rawDNGData: nil, rawIsPrimary: false)
    }

    /// Saves a rendered / processed image and, when present, its untouched RAW DNG as a single
    /// paired Photos asset (`PHAssetCreationRequest` with a primary `.photo` resource and a
    /// paired `.alternatePhoto` resource).
    ///
    /// * `rawIsPrimary == false` (Darkroom export / Process Zero / Native Film): rendered HEIF is
    ///   primary, untouched DNG is attached as the paired RAW resource only when explicitly passed.
    /// * `rawIsPrimary == true` (Apple ProRAW Max capture mode): untouched full-resolution DNG is
    ///   the primary resource, with the companion HEIF as the alternate.
    func save(encodedData: Data?, rawDNGData: Data?, rawIsPrimary: Bool) async throws {
        guard let plan = Self.savePlan(encodedData: encodedData, rawDNGData: rawDNGData, rawIsPrimary: rawIsPrimary),
              let primary = plan.primaryPhotoData, !primary.isEmpty else {
            throw PhotoKitSaveError.encodingFailed
        }
        // Explicit add-only authorization check: request once when undetermined, otherwise honour
        // the current status and surface an actionable reason instead of an opaque failure.
        let status = await Self.requestAddAuthorization()
        guard status == .authorized || status == .limited else {
            throw PhotoKitSaveError.permissionDenied
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                for resource in plan.resources {
                    let options = PHAssetResourceCreationOptions()
                    options.uniformTypeIdentifier = resource.uniformTypeIdentifier
                    switch resource.kind {
                    case .photo:
                        request.addResource(with: .photo, data: resource.data, options: options)
                    case .alternatePhoto:
                        request.addResource(with: .alternatePhoto, data: resource.data, options: options)
                    }
                }
            }
        } catch {
            throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(error as NSError))
        }
    }

    /// Concise human-readable reason for a rejected Photos save (never opaque): domain + code when
    /// available, always paired with the underlying localized description.
    nonisolated static func describeSaveFailure(_ error: NSError) -> String {
        let message = error.localizedDescription
        let code = error.domain == PHPhotosErrorDomain
            ? "PHPhotosError \(error.code)"
            : "\(error.domain) \(error.code)"
        return message.isEmpty ? code : "\(message) (\(code))"
    }

    /// Pure resource planner shared by `save` and tests. Darkroom export always calls this with
    /// `rawIsPrimary: false` (and omits RAW unless archived), guaranteeing the graded rendered
    /// image is the primary `.photo` resource. Apple ProRAW Max capture keeps its explicit
    /// DNG-primary paired-resource behavior.
    static func savePlan(encodedData: Data?, rawDNGData: Data?, rawIsPrimary: Bool) -> PhotoKitSavePlan? {
        let encoded = encodedData.flatMap { $0.isEmpty ? nil : $0 }
        let raw = rawDNGData.flatMap { $0.isEmpty ? nil : $0 }
        guard encoded != nil || raw != nil else { return nil }
        // Photos requires a valid uniform type identifier for the primary `.photo` resource;
        // detect it from the encoded bytes (HEIC / JPEG / PNG) so ImageIO output is never rejected
        // as unidentified data.
        let encodedUTI = encoded.flatMap { encodedUniformTypeIdentifier(for: $0) }
        var resources: [PhotoKitResourceSpec] = []
        // A RAW-only payload (no encoded companion) always becomes the primary `.photo` resource so
        // the plan never contains an alternate without a primary.
        if (rawIsPrimary || encoded == nil), let raw {
            resources.append(PhotoKitResourceSpec(kind: .photo, data: raw, uniformTypeIdentifier: UTType.dng.identifier))
            if let encoded {
                resources.append(PhotoKitResourceSpec(kind: .alternatePhoto, data: encoded, uniformTypeIdentifier: encodedUTI))
            }
        } else {
            if let encoded {
                resources.append(PhotoKitResourceSpec(kind: .photo, data: encoded, uniformTypeIdentifier: encodedUTI))
            }
            if let raw {
                resources.append(PhotoKitResourceSpec(kind: .alternatePhoto, data: raw, uniformTypeIdentifier: UTType.dng.identifier))
            }
        }
        return PhotoKitSavePlan(resources: resources)
    }

    /// Detects the Photos uniform type identifier of encoded image bytes from their magic numbers:
    /// ISO-BMFF `ftyp` HEIC/HEIF brands → `UTType.heic`, JPEG (`FF D8 FF`) → `UTType.jpeg`, PNG
    /// signature → `UTType.png`. Returns `nil` for unrecognized bytes.
    nonisolated static func encodedUniformTypeIdentifier(for data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return UTType.jpeg.identifier
        }
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            let heicBrands: Set<String> = ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"]
            if heicBrands.contains(brand) {
                return UTType.heic.identifier
            }
        }
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return UTType.png.identifier
        }
        return nil
    }

    private static func requestAddAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: Encoding with custom EXIF

    /// Encodes display-encoded sRGB pixels into 10-bit HEIC (16-bit source) with automatic
    /// fallback to 8-bit HEIC and finally high-quality JPEG, always embedding custom EXIF.
    static func encodeImageWithMetadata(
        displayRGB: [Float],
        width: Int,
        height: Int,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag
    ) throws -> Data {
        let properties = try metadataProperties(metadata: metadata, filmTag: filmTag)
        if let deepImage = makeDeepSRGBImage(fromRGB: displayRGB, width: width, height: height),
           let heic = encode(
               deepImage,
               typeIdentifier: UTType.heic.identifier as CFString,
               properties: properties,
               quality: 0.95
           ) {
            return heic
        }
        let flatImage = try makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        if let heic = encode(
            flatImage,
            typeIdentifier: UTType.heic.identifier as CFString,
            properties: properties,
            quality: 0.95
        ) {
            return heic
        }
        if let jpeg = encode(
            flatImage,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: 0.95
        ) {
            return jpeg
        }
        throw PhotoKitSaveError.encodingFailed
    }

    /// Encodes an existing `CGImage` into HEIC with JPEG fallback and custom EXIF metadata.
    static func encodeImageWithMetadata(
        _ image: CGImage,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag
    ) throws -> Data {
        let properties = try metadataProperties(metadata: metadata, filmTag: filmTag)
        if let heic = encode(
            image,
            typeIdentifier: UTType.heic.identifier as CFString,
            properties: properties,
            quality: 0.95
        ) {
            return heic
        }
        if let jpeg = encode(
            image,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: 0.95
        ) {
            return jpeg
        }
        throw PhotoKitSaveError.encodingFailed
    }

    /// Color-managed conversion of an sRGB-rendered `CGImage` into a Display P3 `CGImage`
    /// (preserving exact frame dimensions) so primary Photos exports carry a Display P3 profile.
    nonisolated static func makeDisplayP3Image(from image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: CGImage creation from Film V2 display pixels

    /// Converts display-encoded sRGB floats `[0, 1]` into an 8-bit opaque sRGB `CGImage`.
    ///
    /// Uses the canonical RGBA-8888 layout (`byteOrder32Big | noneSkipLast`: R, G, B, pad in
    /// memory) and sanitizes every sample first — NaN becomes 0, +Inf saturates to 1, −Inf and
    /// negatives become 0 — so HDR spikes or non-finite values can never wrap around into
    /// horizontal glitch stripes or neon chroma noise.
    static func makeSRGBImage(fromRGB rgb: [Float], width: Int, height: Int) throws -> CGImage {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw PhotoKitSaveError.encodingFailed
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw PhotoKitSaveError.encodingFailed
        }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            bytes[target] = Self.quantize8(rgb[source])
            bytes[target + 1] = Self.quantize8(rgb[source + 1])
            bytes[target + 2] = Self.quantize8(rgb[source + 2])
            bytes[target + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else {
            throw PhotoKitSaveError.encodingFailed
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw PhotoKitSaveError.encodingFailed
        }
        return image
    }

    /// Converts display-encoded sRGB floats into a 16-bit-per-component sRGB `CGImage` used for
    /// the 10-bit HEIC encode attempt.
    ///
    /// Primary layout: IEEE-754 half-float RGBA (`premultipliedLast | floatComponents | byteOrder16Little`,
    /// 64 bits per pixel, `bytesPerRow = width × 8`, opaque alpha 1.0), which preserves the full
    /// display-encoded `[0, 1]` range without 8-bit quantization. If CoreGraphics rejects the float
    /// image, falls back to a 16-bit unsigned integer RGBA image with the same stride.
    static func makeDeepSRGBImage(fromRGB rgb: [Float], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        if let floatImage = makeHalfFloatSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: colorSpace) {
            return floatImage
        }
        return make16BitIntegerSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: colorSpace)
    }

    /// 16-bit IEEE half-float RGBA sRGB `CGImage` (display-encoded values sanitized to `[0, 1]`).
    static func makeHalfFloatSRGBImage(
        fromRGB rgb: [Float],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        var words = [UInt16](repeating: Float16(1.0).bitPattern, count: width * height * 4)
        let one = Float16(1.0).bitPattern
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            words[target] = Float16(Self.sanitizedDisplayValue(rgb[source])).bitPattern
            words[target + 1] = Float16(Self.sanitizedDisplayValue(rgb[source + 1])).bitPattern
            words[target + 2] = Float16(Self.sanitizedDisplayValue(rgb[source + 2])).bitPattern
            words[target + 3] = one
        }
        let data = words.withUnsafeBytes { raw -> Data in
            guard let base = raw.baseAddress else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        // RGBA16Float with an opaque alpha (premultiplied == straight for alpha 1.0). The alpha-skip
        // RGBX64 layout is avoided because ImageIO's HEIC encoder misreads skip-alpha 16-bit data.
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// 16-bit unsigned integer RGBA sRGB `CGImage` fallback for the deep HEIC encode attempt.
    static func make16BitIntegerSRGBImage(
        fromRGB rgb: [Float],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        var words = [UInt16](repeating: 65535, count: width * height * 4)
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            words[target] = Self.quantize16(rgb[source])
            words[target + 1] = Self.quantize16(rgb[source + 1])
            words[target + 2] = Self.quantize16(rgb[source + 2])
            words[target + 3] = 65535
        }
        let data = words.withUnsafeBytes { raw -> Data in
            guard let base = raw.baseAddress else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        // RGBA64 (alpha included, opaque) — the common 16-bit layout ImageIO encodes correctly.
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: EXIF metadata

    /// Builds the ImageIO property dictionary with custom CineGlass cinema EXIF.
    static func metadataProperties(
        metadata: CaptureMetadata,
        filmTag: FilmExifTag
    ) throws -> [CFString: Any] {
        let comment = try filmTag.jsonString()
        let dateText = exifDateString(metadata.timestamp)
        let exif: [CFString: Any] = [
            kCGImagePropertyExifLensModel: metadata.lensEngraving,
            kCGImagePropertyExifFocalLenIn35mmFilm: Int(metadata.exifFocalLength35mm.rounded()),
            kCGImagePropertyExifFNumber: metadata.aperture,
            kCGImagePropertyExifExposureTime: metadata.shutterSeconds,
            kCGImagePropertyExifISOSpeedRatings: [Int(metadata.iso.rounded())],
            kCGImagePropertyExifUserComment: comment,
            kCGImagePropertyExifDateTimeOriginal: dateText,
            kCGImagePropertyExifDateTimeDigitized: dateText
        ]
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFSoftware: "CineGlass",
            kCGImagePropertyTIFFMake: "CineGlass",
            kCGImagePropertyTIFFModel: metadata.lensEngraving
        ]
        return [
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: tiff,
            kCGImagePropertyOrientation: 1
        ]
    }

    // MARK: Private helpers

    private static func encode(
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
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    /// Clamps any display-encoded sample to a finite `[0, 1]` value: NaN → 0, +Inf → 1, −Inf → 0.
    static func sanitizedDisplayValue(_ value: Float) -> Float {
        guard value.isFinite else {
            return value > 0 ? 1.0 : 0.0
        }
        return min(max(value, 0.0), 1.0)
    }

    static func quantize8(_ value: Float) -> UInt8 {
        let clamped = sanitizedDisplayValue(value)
        return UInt8(clamping: Int((clamped * 255.0).rounded()))
    }

    static func quantize16(_ value: Float) -> UInt16 {
        let clamped = sanitizedDisplayValue(value)
        return UInt16(clamping: Int((clamped * 65535.0).rounded()))
    }

    private static func exifDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: date)
    }
}
