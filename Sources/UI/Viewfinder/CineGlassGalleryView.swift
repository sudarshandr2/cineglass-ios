import Foundation
@preconcurrency import Photos
import SwiftUI
import UIKit

/// Full-screen 3-column Photo Grid Gallery opened from the viewfinder's last-photo thumbnail.
///
/// Shows every Photos library image newest-first via `PHAsset.fetchAssets(with: .image, …)` +
/// `PHCachingImageManager` with a subtle `All Photos | CineGlass` filter (defaults to All Photos).
/// Tiles that match a `DarkroomSessionStore` session (linked by Photos `localIdentifier`) show a
/// subtle editable badge and open that session directly in the Darkroom. Any tile opens a
/// full-screen viewer with **Edit in Darkroom**, **Share**, **Delete**, and **Close**.
struct CineGlassGalleryView: View {
    let sessionStore: DarkroomSessionStore
    let onOpenSession: (UUID) -> Void
    let onEditPhoto: (Data, String) -> Void
    let onClose: () -> Void

    private enum GalleryFilter: String, CaseIterable, Identifiable {
        case all = "All Photos"
        case cineglass = "CineGlass"

        var id: String { rawValue }
    }

    @State private var assets: [PHAsset] = []
    @State private var sessionByAsset: [String: UUID] = [:]
    @State private var filter: GalleryFilter = .all
    @State private var isLoading = true
    @State private var selectedAsset: PHAsset?
    @State private var selectedImage: UIImage?
    @State private var shareItem: GalleryShareItem?
    @State private var isWorking = false
    @State private var errorMessage: String?

    private let columns = Array(
        repeating: GridItem(.flexible(minimum: 40), spacing: 2),
        count: 3
    )

    private var visibleAssets: [PHAsset] {
        switch filter {
        case .all:
            return assets
        case .cineglass:
            return assets.filter { sessionByAsset[$0.localIdentifier] != nil }
        }
    }

    var body: some View {
        ZStack {
            ThemeTokens.obsidian.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                gridContent
            }

            if let selectedAsset {
                detailOverlay(for: selectedAsset)
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await loadLibrary()
        }
        .sheet(item: $shareItem) { item in
            GalleryActivityView(image: item.image)
        }
    }

    // MARK: - Top chrome

    private var topBar: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close gallery")

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                ForEach(GalleryFilter.allCases) { option in
                    let isActive = filter == option
                    Button {
                        filter = option
                    } label: {
                        Text(option.rawValue)
                            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                            .foregroundStyle(isActive ? ThemeTokens.obsidian : ThemeTokens.opticalWhite.opacity(0.82))
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 44)
                            .background(
                                isActive ? ThemeTokens.tungstenAmber : Color.clear,
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.rawValue)
                    .accessibilityAddTraits(isActive ? [.isSelected] : [])
                }
            }
            .padding(3)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }

            Spacer(minLength: 0)

            Text("\(visibleAssets.count)")
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
                .frame(minWidth: 32, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    // MARK: - 3-column square grid

    @ViewBuilder
    private var gridContent: some View {
        if let errorMessage {
            VStack(spacing: 10) {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                    .multilineTextAlignment(.center)
                Button("Close") { onClose() }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .frame(minHeight: 44)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLoading {
            ProgressView()
                .tint(ThemeTokens.tungstenAmber)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visibleAssets.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle")
                    .font(.largeTitle)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.55))
                Text(filter == .cineglass ? "No CineGlass captures yet" : "No photos in your library")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 2) {
                    ForEach(visibleAssets, id: \.localIdentifier) { asset in
                        GalleryThumbnailTile(
                            asset: asset,
                            sessionId: sessionByAsset[asset.localIdentifier],
                            onTap: {
                                openDetail(for: asset)
                            }
                        )
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Full-screen viewer

    private func detailOverlay(for asset: PHAsset) -> some View {
        let sessionId = sessionByAsset[asset.localIdentifier]
        return ZStack {
            Color.black.ignoresSafeArea()

            if let selectedImage {
                Image(uiImage: selectedImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Photo preview")
            } else {
                ProgressView()
                    .tint(ThemeTokens.tungstenAmber)
            }

            VStack {
                HStack {
                    Spacer()
                    Button {
                        closeDetail()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(ThemeTokens.opticalWhite)
                            .frame(width: 44, height: 44)
                            .background(Color.black.opacity(0.55), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(CineGlassPressStyle())
                    .accessibilityLabel("Close photo")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                Spacer()

                HStack(spacing: 8) {
                    detailButton(
                        title: "Edit in Darkroom",
                        systemImage: "slider.horizontal.3",
                        isProminent: true
                    ) {
                        editInDarkroom(asset: asset, sessionId: sessionId)
                    }
                    detailButton(title: "Share", systemImage: "square.and.arrow.up") {
                        share(asset: asset)
                    }
                    detailButton(title: "Delete", systemImage: "trash", isDestructive: true) {
                        delete(asset: asset)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .disabled(isWorking)
                .opacity(isWorking ? 0.6 : 1)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func detailButton(
        title: String,
        systemImage: String,
        isProminent: Bool = false,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .foregroundStyle(
                isProminent
                    ? ThemeTokens.obsidian
                    : (isDestructive ? Color(red: 1.0, green: 0.42, blue: 0.38) : ThemeTokens.opticalWhite)
            )
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(
                isProminent ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.08)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(title)
    }

    // MARK: - Data

    private func loadLibrary() async {
        isLoading = true
        errorMessage = nil
        let sessions = (try? await sessionStore.listSessions()) ?? []
        var map: [String: UUID] = [:]
        for summary in sessions {
            if let assetId = summary.record.photosAssetIdentifier, !assetId.isEmpty {
                map[assetId] = summary.record.id
            }
        }
        sessionByAsset = map
        let fetched = await GalleryPhotoLibrary.shared.fetchImageAssets()
        assets = fetched
        isLoading = false
    }

    private func openDetail(for asset: PHAsset) {
        selectedAsset = asset
        selectedImage = nil
        Task {
            let full = await GalleryPhotoLibrary.shared.requestFullImage(for: asset)
            guard selectedAsset?.localIdentifier == asset.localIdentifier else { return }
            selectedImage = full
        }
    }

    private func closeDetail() {
        selectedAsset = nil
        selectedImage = nil
        errorMessage = nil
    }

    private func editInDarkroom(asset: PHAsset, sessionId: UUID?) {
        if let sessionId {
            onOpenSession(sessionId)
            return
        }
        guard !isWorking else { return }
        isWorking = true
        Task {
            let data = await GalleryPhotoLibrary.shared.requestImageData(for: asset)
            isWorking = false
            if let data {
                onEditPhoto(data, asset.localIdentifier)
            } else {
                errorMessage = "Couldn't load this photo for Darkroom."
            }
        }
    }

    private func share(asset: PHAsset) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let image: UIImage?
            if let selectedImage {
                image = selectedImage
            } else {
                image = await GalleryPhotoLibrary.shared.requestFullImage(for: asset)
            }
            isWorking = false
            if let image {
                shareItem = GalleryShareItem(image: image)
            } else {
                errorMessage = "Couldn't load this photo to share."
            }
        }
    }

    private func delete(asset: PHAsset) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            let success = await GalleryPhotoLibrary.shared.delete(asset)
            isWorking = false
            if success {
                assets.removeAll { $0.localIdentifier == asset.localIdentifier }
                if selectedAsset?.localIdentifier == asset.localIdentifier {
                    closeDetail()
                }
            } else {
                errorMessage = "Couldn't delete this photo. Check Photos permission."
            }
        }
    }
}

// MARK: - Tile

private struct GalleryThumbnailTile: View {
    let asset: PHAsset
    let sessionId: UUID?
    let onTap: () -> Void

    @State private var image: UIImage?

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color.white.opacity(0.06)
                    }
                }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    if sessionId != nil {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 8, weight: .bold))
                            Text("EDIT")
                                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        }
                        .foregroundStyle(ThemeTokens.obsidian)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .padding(5)
                        .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task(id: asset.localIdentifier) {
            image = await GalleryPhotoLibrary.shared.requestThumbnail(for: asset, targetSize: CGSize(width: 240, height: 240))
        }
        .accessibilityLabel(sessionId == nil ? "Photo" : "Editable CineGlass capture")
        .accessibilityHint("Opens the photo viewer")
    }
}

private struct GalleryShareItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct GalleryActivityView: UIViewControllerRepresentable {
    let image: UIImage

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Photos helpers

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

/// Photos library access for the gallery (fetch assets, cached thumbnails, full image data, delete).
@MainActor
private final class GalleryPhotoLibrary {
    static let shared = GalleryPhotoLibrary()

    private let manager = PHCachingImageManager()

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

    func requestThumbnail(for asset: PHAsset, targetSize: CGSize) async -> UIImage? {
        await requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFill, quality: .fastFormat)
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

    func requestImageData(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let box = GalleryContinuationBox<Data?>(continuation)
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            options.deliveryMode = .highQualityFormat
            manager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if data == nil, (info?[PHImageResultIsDegradedKey] as? Bool) == true { return }
                box.resume(data)
            }
        }
    }

    func delete(_ asset: PHAsset) async -> Bool {
        await withCheckedContinuation { continuation in
            let box = GalleryContinuationBox<Bool>(continuation)
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets([asset] as NSArray)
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
            manager.requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: contentMode,
                options: options
            ) { image, info in
                // Never leave the continuation dangling if Photos only delivers a degraded
                // preview (tiles / iCloud edge cases): accept the first non-nil image; otherwise
                // wait for a non-degraded terminal callback.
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
