import CoreGraphics
import Foundation
@preconcurrency import Photos
import UIKit

/// Race-free per-cell `PHImageManager` thumbnail loader.
///
/// Each contact-sheet cell owns one loader: it tracks the active `PHImageRequestID`, cancels
/// stale requests on cell disappear / asset change, ignores late callbacks for a mismatched
/// `localIdentifier`, shows a fast degraded preview immediately and ALWAYS accepts the subsequent
/// non-degraded callback to replace it with the crisp final thumbnail.
@MainActor
final class GalleryThumbnailLoader {
    private let manager: PHCachingImageManager
    private var state = GalleryThumbnailSpec.RequestState()
    private var activeRequestID: PHImageRequestID?
    private var onUpdate: (@MainActor (UIImage) -> Void)?

    init(manager: PHCachingImageManager) {
        self.manager = manager
    }

    /// Starts (or restarts) the thumbnail request for `asset` at `targetSize` (physical pixels).
    func load(
        asset: PHAsset,
        targetSize: CGSize,
        onUpdate: @escaping @MainActor (UIImage) -> Void
    ) {
        cancel()
        self.onUpdate = onUpdate
        let identifier = asset.localIdentifier
        state.reset(assetIdentifier: identifier)
        let requestID = manager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: GalleryPhotoLibrary.thumbnailOptions()
        ) { [weak self] image, info in
            let callback = GalleryThumbnailSpec.Callback(
                assetIdentifier: identifier,
                hasImage: image != nil,
                isDegraded: (info?[PHImageResultIsDegradedKey] as? Bool) ?? false,
                isCancelled: (info?[PHImageCancelledKey] as? Bool) ?? false,
                hasError: info?[PHImageErrorKey] != nil
            )
            // PhotoKit invokes async image result handlers on the main thread.
            MainActor.assumeIsolated {
                self?.handle(callback: callback, image: image)
            }
        }
        // A synchronous opportunistic final callback may already have cleared the request.
        if !state.hasFinalImage {
            activeRequestID = requestID
        }
    }

    /// Cancels the active request and clears the asset binding (cell disappear / asset change).
    func cancel() {
        if let activeRequestID {
            manager.cancelImageRequest(activeRequestID)
        }
        activeRequestID = nil
        state.reset(assetIdentifier: nil)
        onUpdate = nil
    }

    private func handle(callback: GalleryThumbnailSpec.Callback, image: UIImage?) {
        switch state.decision(for: callback) {
        case .ignore:
            break
        case .applyPreview, .applyFinal:
            if let image {
                onUpdate?(image)
            }
            if state.hasFinalImage {
                activeRequestID = nil
            }
        case .finish:
            activeRequestID = nil
        }
    }
}
