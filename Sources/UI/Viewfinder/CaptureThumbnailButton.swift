import SwiftUI
import UIKit

/// Left action-bar button: shows a downsampled thumbnail of the last captured HEIF, or the
/// darkroom aperture glyph when there is no capture yet. Opens the Capture Inspector sheet.
struct CaptureThumbnailButton: View {
    let thumbnailData: Data?
    /// Lightweight identity of the last capture (timestamp) so `.task(id:)` never compares
    /// multi-megabyte HEIF `Data` on unrelated view updates.
    let thumbnailToken: Date?
    let summaryText: String?
    let action: () -> Void

    @State private var thumbnailImage: UIImage?

    var body: some View {
        Button(action: action) {
            ZStack {
                if let thumbnailImage {
                    Image(uiImage: thumbnailImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(.rect(cornerRadius: ThemeTokens.Radius.thumbnail))
                } else {
                    Image(systemName: "camera.aperture")
                        .font(.title3)
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .frame(width: 40, height: 40)
                }
            }
            .padding(5)
            .frame(width: 50, height: 50)
            .cineGlassPill()
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .task(id: thumbnailToken) {
            await loadThumbnail()
        }
        .accessibilityLabel(
            summaryText == nil
                ? "Capture inspector, no captures yet"
                : "Last capture, open capture inspector"
        )
        .accessibilityValue(summaryText ?? "")
    }

    private func loadThumbnail() async {
        guard let thumbnailData else {
            thumbnailImage = nil
            return
        }
        guard let jpegData = await ThumbnailDecoder.shared.makeThumbnailJPEGData(
            from: thumbnailData,
            maxPixelSize: 160
        ) else {
            thumbnailImage = nil
            return
        }
        thumbnailImage = UIImage(data: jpegData)
    }
}
