import Foundation
import ImageIO

/// Pixel dimensions and EXIF focal length extracted from an imported photo.
struct PhotoImportInfo: Sendable, Equatable {
    let pixelWidth: Int
    let pixelHeight: Int
    /// EXIF 35mm-equivalent focal length when the photo carries one.
    let focalLength35mm: Double?

    init(pixelWidth: Int, pixelHeight: Int, focalLength35mm: Double?) {
        self.pixelWidth = max(pixelWidth, 0)
        self.pixelHeight = max(pixelHeight, 0)
        self.focalLength35mm = focalLength35mm
    }
}

/// Off-MainActor ImageIO metadata reader for Darkroom `PhotosPicker` imports (ProRAW DNG, HEIF, JPEG).
///
/// Returns orientation-corrected pixel dimensions (matching `RawDemosaic`'s upright decode) and the
/// EXIF 35mm-equivalent focal length that Depth Pro 2 uses for its metric conversion.
actor PhotoImportInspector {
    static let shared = PhotoImportInspector()

    func inspect(_ data: Data) -> PhotoImportInfo? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        var height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if (5...8).contains(orientation) {
            swap(&width, &height)
        }
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        var focalLength35mm: Double?
        if let value = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue,
           value.isFinite, value > 0 {
            focalLength35mm = value
        }
        return PhotoImportInfo(
            pixelWidth: width,
            pixelHeight: height,
            focalLength35mm: focalLength35mm
        )
    }
}
