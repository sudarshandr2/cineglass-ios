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
    /// Original filename passed to `PHAssetResourceCreationOptions`; its extension always
    /// matches `uniformTypeIdentifier` (`.heic` / `.jpg` / `.png` / `.dng`).
    let originalFilename: String

    /// The same bytes repackaged as a standalone `.photo` resource (used by the automatic unpaired
    /// fallback and when saving RAW DNG bytes as their own Photos asset).
    func asStandalonePhoto() -> PhotoKitResourceSpec {
        PhotoKitResourceSpec(
            kind: .photo,
            data: data,
            uniformTypeIdentifier: uniformTypeIdentifier,
            originalFilename: originalFilename
        )
    }
}

/// Pixel dimensions parsed from an encoded image container (ImageIO metadata), used to gate
/// `.photo` + `.alternatePhoto` RAW pairing because mismatched dimensions / aspect ratio is the
/// documented cause of `PHPhotosErrorDomain` error 3300 (`invalidResource`).
struct PhotoKitPixelDimensions: Sendable, Equatable {
    let width: Int
    let height: Int
}

/// Pure resource plan for one Photos save.
///
/// * `primary` is always a `.photo` resource (the rendered graded image, or the untouched RAW DNG
///   when the caller explicitly passes `rawIsPrimary: true` such as Apple ProRAW Max capture).
/// * `alternate` is populated ONLY when the resource pair is strictly PhotoKit-valid (both
///   containers validated, distinct formats, identical pixel dimensions). Cropped renders paired
///   with full-sensor DNGs are therefore never sent as `.alternatePhoto`.
/// * `standaloneSecondary` carries remaining image/RAW bytes that are saved as their own `.photo`
///   asset so nothing captured is ever lost when pairing is not attempted or rejected.
struct PhotoKitSavePlan: Sendable, Equatable {
    let primary: PhotoKitResourceSpec?
    let alternate: PhotoKitResourceSpec?
    let standaloneSecondary: PhotoKitResourceSpec?

    /// Resources attached to ONE `PHAssetCreationRequest` (primary + strictly valid alternate).
    var resources: [PhotoKitResourceSpec] {
        [primary, alternate].compactMap { $0 }
    }

    var isPaired: Bool {
        primary != nil && alternate != nil
    }

    var primaryPhotoData: Data? {
        primary?.data
    }

    var alternateResources: [PhotoKitResourceSpec] {
        alternate.map { [$0] } ?? []
    }

    /// The RAW DNG / companion resource saved as its own standalone `.photo` asset.
    var secondaryResource: PhotoKitResourceSpec? {
        (alternate ?? standaloneSecondary)?.asStandalonePhoto()
    }

    /// Ordered resources for an unpaired save — each entry is saved as its own `PHAsset` (never
    /// combined into one request): the rendered primary `.photo` first (never lost), then the RAW
    /// DNG / companion as its own standalone `.photo` asset.
    var unpairedFallbackResources: [PhotoKitResourceSpec] {
        guard let primary else { return [] }
        let secondary = (alternate ?? standaloneSecondary)?.asStandalonePhoto()
        return [primary.asStandalonePhoto()] + (secondary.map { [$0] } ?? [])
    }
}

/// HEVC-coded HEIF brands that map to `UTType.heic`, generic HEIF brands that map to
/// `UTType.heif` (never mislabeled as JPEG), and AVIF brands that are always rejected.
private let photoKitHEICBrands: Set<String> = [
    "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"
]
private let photoKitGenericHEIFBrands: Set<String> = ["mif1", "msf1"]
private let photoKitAVIFBrands: Set<String> = ["avif", "avis"]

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

    /// Saves a rendered / processed image and, when present, its untouched RAW DNG.
    ///
    /// * The rendered `.photo` asset is saved as a valid standalone `PHAsset` by default. RAW
    ///   bytes are attached as `.alternatePhoto` ONLY when the pair is strictly PhotoKit-valid
    ///   (validated containers, distinct formats, identical pixel dimensions) — a cropped render
    ///   paired with a full-sensor DNG is rejected by PhotoKit with `PHPhotosErrorDomain` 3300.
    /// * If a paired request is still rejected (e.g. error 3300), the rendered `.photo` is saved
    ///   unpaired first and the RAW DNG / companion is saved as its own `.photo` asset, so a
    ///   rendered photo is NEVER lost.
    /// * `rawIsPrimary == true` (Apple ProRAW Max capture): the untouched full-resolution DNG is
    ///   the primary `.photo` resource and the companion HEIF is only ever an alternate/standalone.
    /// * Bytes are passed in-memory (`addResource(with:data:options:)`); no temporary file URL is
    ///   ever handed to PhotoKit, so nothing can be moved or deleted prematurely.
    /// * Only `.addOnly` authorization is requested; no custom album / `PHAssetCollectionChangeRequest`
    ///   is attempted (album modification requires `.readWrite` and is skipped gracefully).
    func save(encodedData: Data?, rawDNGData: Data?, rawIsPrimary: Bool) async throws {
        guard let plan = Self.savePlan(encodedData: encodedData, rawDNGData: rawDNGData, rawIsPrimary: rawIsPrimary),
              let primary = plan.primary,
              !primary.data.isEmpty,
              let primaryUTI = primary.uniformTypeIdentifier,
              !primaryUTI.isEmpty else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed PhotoKitSaveError.encodingFailed — no valid HEIC/JPEG/PNG/DNG container in plan",
                flushImmediately: true
            )
            throw PhotoKitSaveError.encodingFailed
        }
        // Explicit add-only authorization check: request once when undetermined, otherwise honour
        // the current status and surface an actionable reason instead of an opaque failure.
        let status = await Self.requestAddAuthorization()
        let authLabel = Self.authorizationLabel(status)
        let dims = Self.imagePixelDimensions(for: primary.data)
        let dimsText = dims.map { "\($0.width)x\($0.height)" } ?? "unknown"
        let dngIdentifier = UTType.dng.identifier
        let rawBytes: Int = {
            if let secondary = plan.secondaryResource, secondary.uniformTypeIdentifier == dngIdentifier {
                return secondary.data.count
            }
            if primary.uniformTypeIdentifier == dngIdentifier {
                return primary.data.count
            }
            return 0
        }()
        AppSessionLogger.shared.log(
            .capture,
            "save:request auth=\(authLabel) photoBytes=\(primary.data.count) uti=\(primaryUTI) dims=\(dimsText) rawBytes=\(rawBytes) paired=\(plan.isPaired) album=false",
            flushImmediately: true
        )
        guard status == .authorized || status == .limited else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:denied auth=\(authLabel)",
                flushImmediately: true
            )
            throw PhotoKitSaveError.permissionDenied
        }

        let started = ContinuousClock.now
        if plan.isPaired, let alternate = plan.alternate {
            do {
                let assetID = try await Self.performCreation(resources: [primary, alternate])
                AppSessionLogger.shared.log(
                    .capture,
                    "save:ok assetId=\(assetID ?? "unknown") elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=none",
                    flushImmediately: true
                )
                return
            } catch {
                let nsError = error as NSError
                AppSessionLogger.shared.log(
                    .capture,
                    level: .warning,
                    "save:paired-failed \(Self.detailedErrorDescription(nsError)) — retrying rendered primary as standalone",
                    flushImmediately: true
                )
            }
            // Automatic unpaired fallback: rendered/primary `.photo` first, then the RAW DNG /
            // companion as its own standalone `.photo` asset.
            do {
                let assetID = try await Self.performCreation(resources: [primary.asStandalonePhoto()])
                let secondaryStatus = await Self.saveSecondaryIfPresent(plan.secondaryResource)
                AppSessionLogger.shared.log(
                    .capture,
                    "save:ok assetId=\(assetID ?? "unknown") elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=unpaired secondary=\(secondaryStatus)",
                    flushImmediately: true
                )
                return
            } catch {
                let nsError = error as NSError
                AppSessionLogger.shared.log(
                    .capture,
                    level: .error,
                    "save:failed \(Self.detailedErrorDescription(nsError))",
                    flushImmediately: true
                )
                throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(nsError))
            }
        }

        do {
            let assetID = try await Self.performCreation(resources: [primary])
            let secondaryStatus = await Self.saveSecondaryIfPresent(plan.secondaryResource)
            AppSessionLogger.shared.log(
                .capture,
                "save:ok assetId=\(assetID ?? "unknown") elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=none secondary=\(secondaryStatus)",
                flushImmediately: true
            )
        } catch {
            let nsError = error as NSError
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed \(Self.detailedErrorDescription(nsError))",
                flushImmediately: true
            )
            throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(nsError))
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

    /// Full diagnostic text for a Photos save failure: domain, code, localized description and
    /// every `userInfo` key, including nested underlying errors.
    nonisolated static func detailedErrorDescription(_ error: NSError) -> String {
        Self.errorSegments(error, depth: 0).joined(separator: " | ")
    }

    nonisolated private static func errorSegments(_ error: NSError, depth: Int) -> [String] {
        guard depth <= 2 else { return [] }
        let keys = error.userInfo.keys.sorted().joined(separator: ",")
        let label = depth == 0 ? "error" : "underlying\(depth - 1)"
        var segments = [
            "\(label)=domain:\(error.domain) code:\(error.code) desc:\(error.localizedDescription) userInfoKeys:[\(keys)]"
        ]
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            segments.append(contentsOf: Self.errorSegments(underlying, depth: depth + 1))
        }
        if let multiple = error.userInfo["NSMultipleUnderlyingErrorsKey"] as? [NSError] {
            for (index, nested) in multiple.enumerated() where index < 3 {
                segments.append(contentsOf: Self.errorSegments(nested, depth: depth + 1))
            }
        }
        return segments
    }

    /// Pure resource planner shared by `save` and tests.
    ///
    /// Encoded bytes are accepted only when they start with a valid HEIC/HEIF (`ftyp`), JPEG
    /// (`FF D8 FF`) or PNG container header, and RAW bytes only with a valid TIFF/DNG header.
    /// Any such bytes are assigned a UTI and filename extension that match the detected format.
    /// `.alternatePhoto` pairing is planned only when both resources are valid and have identical
    /// ImageIO pixel dimensions; otherwise the rendered image stays a standalone `.photo` and the
    /// RAW/companion becomes `standaloneSecondary` (saved as its own `.photo` asset).
    static func savePlan(
        encodedData: Data?,
        rawDNGData: Data?,
        rawIsPrimary: Bool,
        timestamp: Date = Date()
    ) -> PhotoKitSavePlan? {
        let encoded = encodedData.flatMap { $0.isEmpty ? nil : $0 }
        let raw = rawDNGData.flatMap { $0.isEmpty ? nil : $0 }
        let encodedUTI = encoded.flatMap { encodedUniformTypeIdentifier(for: $0) }
        let rawUTI = raw.flatMap { isValidDNGContainer($0) ? UTType.dng.identifier : nil }
        guard encodedUTI != nil || rawUTI != nil else { return nil }

        let stem = filenameStem(timestamp: timestamp)
        let encodedSpec: PhotoKitResourceSpec? = {
            guard let encoded, let encodedUTI else { return nil }
            return PhotoKitResourceSpec(
                kind: .photo,
                data: encoded,
                uniformTypeIdentifier: encodedUTI,
                originalFilename: originalFilename(stem: stem, uniformTypeIdentifier: encodedUTI)
            )
        }()
        let rawSpec: PhotoKitResourceSpec? = {
            guard let raw, let rawUTI else { return nil }
            return PhotoKitResourceSpec(
                kind: .photo,
                data: raw,
                uniformTypeIdentifier: rawUTI,
                originalFilename: originalFilename(stem: stem + "-RAW", uniformTypeIdentifier: rawUTI)
            )
        }()

        let primary: PhotoKitResourceSpec
        let candidateAlternate: PhotoKitResourceSpec?
        if rawIsPrimary, let rawSpec {
            primary = rawSpec
            candidateAlternate = encodedSpec
        } else if let encodedSpec {
            primary = encodedSpec
            candidateAlternate = rawSpec
        } else if let rawSpec {
            primary = rawSpec
            candidateAlternate = nil
        } else {
            return nil
        }

        if let candidateAlternate,
           isPhotoKitPairedSaveValid(
               primaryUTI: primary.uniformTypeIdentifier,
               primaryDimensions: imagePixelDimensions(for: primary.data),
               alternateUTI: candidateAlternate.uniformTypeIdentifier,
               alternateDimensions: imagePixelDimensions(for: candidateAlternate.data)
           ) {
            let alternate = PhotoKitResourceSpec(
                kind: .alternatePhoto,
                data: candidateAlternate.data,
                uniformTypeIdentifier: candidateAlternate.uniformTypeIdentifier,
                originalFilename: candidateAlternate.originalFilename
            )
            return PhotoKitSavePlan(primary: primary, alternate: alternate, standaloneSecondary: nil)
        }
        return PhotoKitSavePlan(
            primary: primary,
            alternate: nil,
            standaloneSecondary: candidateAlternate?.asStandalonePhoto()
        )
    }

    /// Strict gate for attaching a second image/RAW resource to the same `PHAsset` as
    /// `.alternatePhoto`: both UTIs must be known distinct image/DNG formats and their pixel
    /// dimensions must be identical (mismatched dimensions/aspect ratio triggers
    /// `PHPhotosErrorDomain` 3300). Unknown dimensions are never paired.
    nonisolated static func isPhotoKitPairedSaveValid(
        primaryUTI: String?,
        primaryDimensions: PhotoKitPixelDimensions?,
        alternateUTI: String?,
        alternateDimensions: PhotoKitPixelDimensions?
    ) -> Bool {
        guard let primaryUTI, let alternateUTI,
              let primaryDimensions, let alternateDimensions else {
            return false
        }
        guard primaryDimensions.width > 0, primaryDimensions.height > 0 else { return false }
        let supportedUTIs: Set<String> = [
            UTType.heic.identifier,
            UTType.heif.identifier,
            UTType.jpeg.identifier,
            UTType.png.identifier,
            UTType.dng.identifier
        ]
        guard supportedUTIs.contains(primaryUTI), supportedUTIs.contains(alternateUTI) else { return false }
        guard primaryUTI != alternateUTI else { return false }
        return primaryDimensions == alternateDimensions
    }

    /// Detects the Photos uniform type identifier of encoded image bytes from their magic numbers:
    /// ISO-BMFF `ftyp` HEIC brands → `UTType.heic`, generic HEIF brands (major or compatible) →
    /// `UTType.heif`, JPEG (`FF D8 FF`) → `UTType.jpeg`, PNG signature → `UTType.png`. Returns `nil`
    /// for unrecognized or truncated containers (e.g. AVIF, random bytes) so mislabeled data is
    /// never handed to PhotoKit.
    nonisolated static func encodedUniformTypeIdentifier(for data: Data) -> String? {
        let bytes = [UInt8](data.prefix(64))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return UTType.jpeg.identifier
        }
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return UTType.png.identifier
        }
        guard bytes.count >= 12,
              bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 else {
            return nil
        }
        let majorBrand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
        if photoKitAVIFBrands.contains(majorBrand) {
            return nil
        }
        if photoKitHEICBrands.contains(majorBrand) {
            return UTType.heic.identifier
        }
        // Inspect compatible brands inside the ftyp box (after size/type/major/minor) before
        // falling back to the generic HEIF brand, so `mif1` + compatible `heic` maps to HEIC.
        // Any AVIF compatible brand rejects the whole file.
        let boxSize = (Int(bytes[0]) << 24) | (Int(bytes[1]) << 16) | (Int(bytes[2]) << 8) | Int(bytes[3])
        let boxEnd = min(max(boxSize, 0), bytes.count)
        var sawGenericHEIFBrand = photoKitGenericHEIFBrands.contains(majorBrand)
        if boxEnd >= 20 {
            var offset = 16
            while offset + 4 <= boxEnd {
                let brand = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii)?.lowercased() ?? ""
                if photoKitAVIFBrands.contains(brand) {
                    return nil
                }
                if photoKitHEICBrands.contains(brand) {
                    return UTType.heic.identifier
                }
                if photoKitGenericHEIFBrands.contains(brand) {
                    sawGenericHEIFBrand = true
                }
                offset += 4
            }
        }
        return sawGenericHEIFBrand ? UTType.heif.identifier : nil
    }

    /// Validates the TIFF container header (`II*\0` little-endian or `MM\0*` big-endian) used by
    /// DNG RAW files before any RAW bytes are handed to PhotoKit.
    nonisolated static func isValidDNGContainer(_ data: Data) -> Bool {
        let header = [UInt8](data.prefix(4))
        guard header.count == 4 else { return false }
        return header == [0x49, 0x49, 0x2A, 0x00] || header == [0x4D, 0x4D, 0x00, 0x2A]
    }

    /// Reads pixel dimensions from an encoded image container with ImageIO. Returns `nil` for
    /// unrecognized / header-only data so pairing is never assumed without real dimensions.
    nonisolated static func imagePixelDimensions(for data: Data) -> PhotoKitPixelDimensions? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else {
            return nil
        }
        let properties = rawProperties as NSDictionary
        let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { return nil }
        return PhotoKitPixelDimensions(width: width, height: height)
    }

    /// Filename extension matching the detected UTI so `originalFilename` and
    /// `uniformTypeIdentifier` can never disagree (`.heic` / `.heif` vs `.jpg`).
    nonisolated static func filenameExtension(forUniformTypeIdentifier uti: String) -> String {
        switch uti {
        case UTType.heic.identifier: "heic"
        case UTType.heif.identifier: "heif"
        case UTType.jpeg.identifier: "jpg"
        case UTType.png.identifier: "png"
        case UTType.dng.identifier: "dng"
        default: "bin"
        }
    }

    nonisolated static func authorizationLabel(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }

    /// Creates one Photos asset from the given resources in a single `performChanges` block and
    /// returns its local identifier (for save telemetry).
    nonisolated private static func performCreation(resources: [PhotoKitResourceSpec]) async throws -> String? {
        let box = AssetCreationIdentifierBox()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            for resource in resources {
                guard let uti = resource.uniformTypeIdentifier, !uti.isEmpty else { continue }
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = uti
                options.originalFilename = resource.originalFilename
                let type: PHAssetResourceType = resource.kind == .alternatePhoto ? .alternatePhoto : .photo
                request.addResource(with: type, data: resource.data, options: options)
            }
            box.set(request.placeholderForCreatedAsset?.localIdentifier)
        }
        return box.get()
    }

    /// Saves the secondary RAW/companion resource as its own `.photo` asset. Best-effort after
    /// the primary rendered photo is already saved: a secondary failure is logged, never thrown.
    /// Returns `ok` / `failed` / `none` for the success telemetry line.
    nonisolated private static func saveSecondaryIfPresent(_ secondary: PhotoKitResourceSpec?) async -> String {
        guard let secondary, !secondary.data.isEmpty else { return "none" }
        do {
            let assetID = try await performCreation(resources: [secondary])
            AppSessionLogger.shared.log(
                .capture,
                "save:secondary-ok assetId=\(assetID ?? "unknown") bytes=\(secondary.data.count) uti=\(secondary.uniformTypeIdentifier ?? "none")"
            )
            return "ok"
        } catch {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:secondary-failed \(detailedErrorDescription(error as NSError))",
                flushImmediately: true
            )
            return "failed"
        }
    }

    nonisolated private static func filenameStem(timestamp: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "CineGlass-\(formatter.string(from: timestamp))"
    }

    nonisolated private static func originalFilename(stem: String, uniformTypeIdentifier: String) -> String {
        "\(stem).\(filenameExtension(forUniformTypeIdentifier: uniformTypeIdentifier))"
    }

    nonisolated private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: ContinuousClock.now).components
        let seconds = Double(components.seconds) * 1_000.0
        let attoseconds = Double(components.attoseconds) / 1_000_000_000_000_000.0
        let value = seconds + attoseconds
        return value.isFinite ? max(0, Int(value.rounded())) : 0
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

/// Lock-protected handoff for the Photos asset local identifier read inside the synchronous
/// `PHPhotoLibrary.performChanges` change block (Swift 6 `@Sendable` closure).
private final class AssetCreationIdentifierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ identifier: String?) {
        lock.lock()
        value = identifier
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
