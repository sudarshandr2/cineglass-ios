import CoreGraphics
import Foundation
@preconcurrency import Photos
import UIKit

/// Continuation guard so a Photos result handler that fires twice (degraded then final) resumes once.
private final class GalleryContinuationBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: sending Value) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}

/// Photos library access for the Gallery: asset fetch, shared `PHCachingImageManager` (thumbnail
/// requests + bounded window preheating), full-resolution image loading, raw image data for
/// Darkroom import, format labels and deletion.
@MainActor
final class GalleryPhotoLibrary {
    static let shared = GalleryPhotoLibrary()

    private struct PreheatEntry {
        let key: String
        let asset: PHAsset
        let targetSize: CGSize
        let options: PHImageRequestOptions
    }

    /// Shared `PHCachingImageManager` (also used by each cell's `GalleryThumbnailLoader`).
    let imageManager = PHCachingImageManager()
    /// Bounded preheat window (~24 cells) so 20,000+ photo libraries scroll smoothly without RAM bloat.
    private let preheatLimit = 24
    private var preheatEntries: [PreheatEntry] = []
    private var preheatKeys: Set<String> = []

    /// Shared thumbnail request options: pixel-scaled `targetSize`, `.exact` resize,
    /// opportunistic degraded preview → final upgrade, iCloud network access.
    static func thumbnailOptions() -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .exact
        options.isNetworkAccessAllowed = true
        options.version = .current
        options.isSynchronous = false
        return options
    }

    func fetchImageAssets() async -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var collected: [PHAsset] = []
        collected.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            collected.append(asset)
        }
        return collected
    }

    /// Registers a visible thumbnail in the bounded `PHCachingImageManager` preheat window.
    func noteVisibleThumbnail(asset: PHAsset, targetSize: CGSize) {
        let key = "\(asset.localIdentifier)|\(Int(targetSize.width))"
        guard !preheatKeys.contains(key) else { return }
        preheatKeys.insert(key)
        let options = Self.thumbnailOptions()
        preheatEntries.append(
            PreheatEntry(key: key, asset: asset, targetSize: targetSize, options: options)
        )
        imageManager.startCachingImages(
            for: [asset],
            targetSize: targetSize,
            contentMode: .aspectFill,
            options: options
        )
        while preheatEntries.count > preheatLimit {
            let evicted = preheatEntries.removeFirst()
            preheatKeys.remove(evicted.key)
            imageManager.stopCachingImages(
                for: [evicted.asset],
                targetSize: evicted.targetSize,
                contentMode: .aspectFill,
                options: evicted.options
            )
        }
    }

    /// Drops every cached thumbnail (gallery dismissal) to release RAM.
    func resetPreheatWindow() {
        preheatEntries.removeAll()
        preheatKeys.removeAll()
        imageManager.stopCachingImagesForAllAssets()
    }

    func requestFullImage(for asset: PHAsset) async -> UIImage? {
        // 2048 px is crisp on every iPhone screen while avoiding a 48 MP decoded-memory spike.
        await requestImage(
            for: asset,
            targetSize: CGSize(width: 2048, height: 2048),
            contentMode: .aspectFit,
            quality: .highQualityFormat,
            networkAccess: true
        )
    }

    /// Downsampled thumbnail used by the Smart Pick scorer (≤ 512 px keeps batch RAM < 30 MB).
    func requestThumbnail(for asset: PHAsset, maxPixel: Int) async -> UIImage? {
        let side = CGFloat(max(min(maxPixel, SmartCullEngine.maximumScoreDimension), 64))
        return await requestImage(
            for: asset,
            targetSize: CGSize(width: side, height: side),
            contentMode: .aspectFit,
            quality: .highQualityFormat,
            networkAccess: true
        )
    }

    func requestImageData(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let box = GalleryContinuationBox<Data?>(continuation)
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .highQualityFormat
            imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if data == nil, (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                box.resume(data)
            }
        }
    }

    /// Compact format label for the lightbox provenance strip (`HEIF`, `JPEG`, `RAW`, …).
    func formatLabel(for asset: PHAsset) -> String? {
        guard let identifier = PHAssetResource.assetResources(for: asset).first?.uniformTypeIdentifier else {
            return nil
        }
        return Self.compactFormatLabel(uniformTypeIdentifier: identifier)
    }

    static func compactFormatLabel(uniformTypeIdentifier: String) -> String? {
        let lower = uniformTypeIdentifier.lowercased()
        if lower.contains("heic") || lower.contains("heif") { return "HEIF" }
        if lower.contains("jpeg") || lower.contains("jpg") { return "JPEG" }
        if lower.contains("png") { return "PNG" }
        if lower.contains("raw") || lower.contains("dng") { return "RAW" }
        if lower.contains("tiff") { return "TIFF" }
        guard let last = lower.split(separator: ".").last, !last.isEmpty else { return nil }
        return String(last).uppercased()
    }

    func delete(_ asset: PHAsset) async -> Bool {
        await delete([asset])
    }

    /// Single batched `PHPhotoLibrary.performChanges` deletion (one system confirmation prompt).
    func delete(_ assets: [PHAsset]) async -> Bool {
        guard !assets.isEmpty else { return true }
        return await withCheckedContinuation { continuation in
            let box = GalleryContinuationBox<Bool>(continuation)
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            } completionHandler: { success, _ in
                box.resume(success)
            }
        }
    }

    private func requestImage(
        for asset: PHAsset,
        targetSize: CGSize,
        contentMode: PHImageContentMode,
        quality: PHImageRequestOptionsDeliveryMode,
        networkAccess: Bool = false
    ) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let box = GalleryContinuationBox<UIImage?>(continuation)
            let options = PHImageRequestOptions()
            options.deliveryMode = quality
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = networkAccess
            options.isSynchronous = false
            imageManager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: contentMode,
                options: options
            ) { image, info in
                if image != nil {
                    box.resume(image)
                    return
                }
                if (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                box.resume(nil)
            }
        }
    }
}
