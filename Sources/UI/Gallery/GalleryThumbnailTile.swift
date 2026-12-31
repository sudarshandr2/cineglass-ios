import CoreGraphics
import Foundation
@preconcurrency import Photos
import SwiftUI
import UIKit

/// Square contact-sheet cell for one `PHAsset`.
///
/// Requests a pixel-scaled thumbnail (`cellSidePoints × displayScale`, never below 300 px), shows
/// a `recessedWell` placeholder while loading, upgrades degraded previews to the crisp final
/// image, and marks CineGlass-editable sessions with a single 8 pt `signalAmber` corner dot in the
/// `All` tab (zero badges in the `CineGlass` tab). Zero cell borders.
struct GalleryThumbnailTile: View {
    let asset: PHAsset
    let isCineGlassSession: Bool
    let showsEditableDot: Bool
    let onTap: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var loader = GalleryThumbnailLoader(manager: GalleryPhotoLibrary.shared.imageManager)

    private struct RequestKey: Hashable {
        let assetIdentifier: String
        let pixelSide: Int
    }

    var body: some View {
        Button(action: onTap) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    GeometryReader { proxy in
                        let side = min(proxy.size.width, proxy.size.height)
                        let targetSize = GalleryThumbnailSpec.targetPixelSize(
                            cellSidePoints: side,
                            displayScale: displayScale
                        )
                        let requestKey = RequestKey(
                            assetIdentifier: asset.localIdentifier,
                            pixelSide: Int(targetSize.width)
                        )
                        ZStack(alignment: .bottomTrailing) {
                            ThemeTokens.recessedWell
                            if let image {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: proxy.size.width, height: proxy.size.height)
                                    .clipped()
                            }
                            if showsEditableDot {
                                editableDot
                                    .padding(6)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .onAppear {
                            requestThumbnail(targetSize: targetSize)
                        }
                        .onChange(of: requestKey) { _, _ in
                            requestThumbnail(targetSize: targetSize)
                        }
                        .onDisappear {
                            loader.cancel()
                        }
                    }
                }
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens the photo viewer.")
    }

    /// Single restrained `signalAmber` corner dot with a 1.5 pt `chassis` rim (crisp over highlights).
    private var editableDot: some View {
        ZStack {
            Circle()
                .fill(ThemeTokens.chassis)
                .frame(width: 11, height: 11)
            Circle()
                .fill(ThemeTokens.signalAmber)
                .frame(width: 8, height: 8)
        }
        .accessibilityHidden(true)
    }

    private var accessibilityLabel: String {
        let dateText = asset.creationDate?.formatted(
            .dateTime.month(.abbreviated).day().hour().minute()
        ) ?? "Photo"
        return isCineGlassSession ? "\(dateText), CineGlass editable photo" : "\(dateText), photo"
    }

    private func requestThumbnail(targetSize: CGSize) {
        GalleryPhotoLibrary.shared.noteVisibleThumbnail(asset: asset, targetSize: targetSize)
        loader.load(asset: asset, targetSize: targetSize) { updated in
            image = updated
        }
    }
}
