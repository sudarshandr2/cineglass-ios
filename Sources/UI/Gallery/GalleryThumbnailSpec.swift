import CoreGraphics
import Foundation

/// Pure geometry + request-state rules for the Gallery contact-sheet thumbnails.
///
/// `PHImageManager` interprets `targetSize` in **physical pixels** (not points). The old gallery
/// requested a fixed 240 pt square, so on a 3× iPhone 17 Pro Max each ~145 pt cell (≈ 435 px)
/// displayed a 240 px image upscaled — smeared text, screenshots and QR codes. These helpers
/// derive the pixel target from the measured cell side × display scale (with a 300 px floor) and
/// model the degraded-preview → final-image upgrade so the loader never drops the crisp callback.
enum GalleryThumbnailSpec {
    /// Contact-sheet column count (3-column square grid, 2 pt gutters).
    static let columnCount = 3
    static let gridGapPoints: CGFloat = 2
    /// Hard physical-pixel floor so thumbnails are never smeared on 2×/3× displays.
    static let minimumPixelSide: CGFloat = 300

    /// Side length in points of one square cell in a `columns`-column contact sheet.
    static func cellSidePoints(
        containerWidth: CGFloat,
        columns: Int = GalleryThumbnailSpec.columnCount,
        gap: CGFloat = GalleryThumbnailSpec.gridGapPoints
    ) -> CGFloat {
        let safeColumns = max(columns, 1)
        let totalGap = gap * CGFloat(safeColumns - 1)
        return max((containerWidth - totalGap) / CGFloat(safeColumns), 1)
    }

    /// Physical-pixel `PHImageManager` target size (`points × displayScale`), rounded up and
    /// floored at `minimumPixelSide`.
    static func targetPixelSize(
        cellSidePoints: CGFloat,
        displayScale: CGFloat,
        minimumPixelSide: CGFloat = GalleryThumbnailSpec.minimumPixelSide
    ) -> CGSize {
        let scale = displayScale.isFinite && displayScale > 0 ? displayScale : 1
        let side = max(cellSidePoints * scale, minimumPixelSide)
        let rounded = side.rounded(.up)
        return CGSize(width: rounded, height: rounded)
    }

    /// Value-type payload of one `PHImageManager.requestImage` result callback.
    struct Callback: Equatable, Sendable {
        let assetIdentifier: String
        let hasImage: Bool
        let isDegraded: Bool
        let isCancelled: Bool
        let hasError: Bool
    }

    /// Loader action for one callback.
    enum Decision: Equatable, Sendable {
        case ignore
        case applyPreview
        case applyFinal
        case finish
    }

    /// Per-cell request state: tracks the active asset identifier and whether the non-degraded
    /// final image has already arrived.
    struct RequestState: Equatable, Sendable {
        var activeAssetIdentifier: String?
        var hasFinalImage = false

        mutating func reset(assetIdentifier: String?) {
            activeAssetIdentifier = assetIdentifier
            hasFinalImage = false
        }

        mutating func decision(for callback: Callback) -> Decision {
            // Late callbacks for a previous asset (reused cell) are always dropped.
            guard callback.assetIdentifier == activeAssetIdentifier else { return .ignore }
            if callback.isCancelled {
                return callback.isDegraded ? .ignore : .finish
            }
            if callback.hasImage {
                // Once the crisp final image is applied, never regress to a degraded preview.
                guard !hasFinalImage else { return .ignore }
                if callback.isDegraded { return .applyPreview }
                hasFinalImage = true
                return .applyFinal
            }
            if callback.isDegraded && !callback.hasError {
                return .ignore
            }
            return .finish
        }
    }
}
