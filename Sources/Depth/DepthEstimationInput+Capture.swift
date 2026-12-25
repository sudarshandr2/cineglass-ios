import Foundation

extension DepthEstimationInput {
    /// Convenience initializer bridging a Stage 1 `CaptureMetadata` into the pure protocol input.
    init(
        width: Int,
        height: Int,
        rgbLinear: [Float]? = nil,
        metadata: CaptureMetadata?,
        depthArchive: DepthMapArchive? = nil
    ) {
        self.init(
            width: width,
            height: height,
            rgbLinear: rgbLinear,
            exifFocalLength35mm: metadata?.exifFocalLength35mm,
            depthArchive: depthArchive
        )
    }
}
