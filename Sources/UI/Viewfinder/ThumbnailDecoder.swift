import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Off-MainActor ImageIO thumbnail downsampler for captured HEIF / JPEG bytes.
///
/// Actor-isolated so a multi-megabyte, 12 MP capture is decoded on the cooperative pool instead
/// of blocking the `MainActor` viewfinder. Only the tiny JPEG `Data` crosses back.
actor ThumbnailDecoder {
    static let shared = ThumbnailDecoder()

    /// Downsamples `data` to a thumbnail no larger than `maxPixelSize` on its long edge and
    /// returns JPEG bytes, or `nil` when the source bytes are empty or undecodable.
    func makeThumbnailJPEGData(from data: Data, maxPixelSize: CGFloat) -> Data? {
        guard !data.isEmpty,
              maxPixelSize > 0,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.82
        ]
        CGImageDestinationAddImage(destination, thumbnail, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
