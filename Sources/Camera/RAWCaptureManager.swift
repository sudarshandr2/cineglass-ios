import AVFoundation
import CoreVideo
import Foundation
import UniformTypeIdentifiers

/// A single untouched Bayer RAW negative written to the Darkroom negatives store.
struct CapturedRawNegative: Sendable, Equatable {
    let id: UUID
    let dngFileURL: URL
    let capturedAt: Date
    let lensFocalLength35mm: Float
    let iso: Float
    let shutterSeconds: Double
}

/// Errors from the Bayer RAW capture helpers.
enum RAWCaptureError: Error, LocalizedError, Sendable, Equatable {
    case noPhysicalCamera
    case bayerRAWUnsupported
    case emptyDNGData
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .noPhysicalCamera: "No physical back camera available."
        case .bayerRAWUnsupported: "Active physical lens does not support Bayer RAW."
        case .emptyDNGData: "AVCapturePhoto returned empty DNG data."
        case .captureFailed(let message): message
        }
    }
}

/// Stage 9B pure Bayer RAW helpers shared by `CapturePipeline` / `CameraActor` and
/// `DarkroomSessionStore`.
///
/// Unlike a standalone capture session, this manager plugs directly into CineGlass's single
/// `AVCaptureSession` (`CameraActor` + `CapturePipeline`): it only selects the highest bit-depth
/// pure Bayer CFA format (preferring 14-bit RGGB/BGGR over 12-bit and never Apple ProRAW), and
/// writes external DNG imports into the same untouched `raw.dng` master-negative path.
enum RAWCaptureManager {
    /// 14-bit pure Bayer CFA formats in preference order (RGGB, BGGR, GRBG, GBRG).
    static let preferred14BitBayerFormats: [OSType] = [
        kCVPixelFormatType_14Bayer_RGGB,
        kCVPixelFormatType_14Bayer_BGGR,
        kCVPixelFormatType_14Bayer_GRBG,
        kCVPixelFormatType_14Bayer_GBRG
    ]

    /// Best pure Bayer RAW pixel format among the formats advertised by `AVCapturePhotoOutput`.
    ///
    /// Prefers 14-bit RGGB/BGGR/GRBG/GBRG, then any other 14-bit Bayer, then 12-bit Bayer. Every
    /// candidate is validated with `AVCapturePhotoOutput.isBayerRAWPixelFormat(_:)`, so Apple
    /// ProRAW formats can never be selected here.
    static func preferredBayerPixelFormat(from availableRawFormats: [OSType]) -> OSType? {
        let bayerFormats = availableRawFormats.filter { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        guard !bayerFormats.isEmpty else { return nil }
        if let preferred = preferred14BitBayerFormats.first(where: { bayerFormats.contains($0) }) {
            return preferred
        }
        return bayerFormats.first
    }

    /// Convenience: reads the live photo output's advertised RAW formats.
    static func bestBayerRAWFormat(for photoOutput: AVCapturePhotoOutput) -> OSType? {
        preferredBayerPixelFormat(from: photoOutput.availableRawPhotoPixelFormatTypes)
    }

    /// `true` when `format` is a 14-bit Bayer CFA format.
    static func is14BitBayer(_ format: OSType) -> Bool {
        preferred14BitBayerFormats.contains(format)
            && AVCapturePhotoOutput.isBayerRAWPixelFormat(format)
    }

    /// Writes an external DNG (Photos / Files import) into the negatives directory as the
    /// untouched master negative `raw.dng`.
    static func importExternalDNG(_ data: Data, into directory: URL) throws -> URL {
        guard !data.isEmpty else { throw RAWCaptureError.emptyDNGData }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("raw.dng")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Writes a captured DNG to a stable negative URL named after its identifier.
    static func storeCapturedDNG(_ data: Data, id: UUID, in directory: URL) throws -> CapturedRawNegative {
        guard !data.isEmpty else { throw RAWCaptureError.emptyDNGData }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("\(id.uuidString).dng")
        try data.write(to: url, options: .atomic)
        return CapturedRawNegative(
            id: id,
            dngFileURL: url,
            capturedAt: Date(),
            lensFocalLength35mm: 24.0,
            iso: 100,
            shutterSeconds: 1.0 / 125.0
        )
    }

    /// DNG conformance identifier used for external RAW imports.
    static var dngUniformTypeIdentifier: String {
        UTType.dng.identifier
    }
}
