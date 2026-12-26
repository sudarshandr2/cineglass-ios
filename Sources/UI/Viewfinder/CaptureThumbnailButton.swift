import SwiftUI
import UIKit

/// Rounded-square Last Capture thumbnail (48 × 48 pt default) with a crisp refractive glass
/// border. Shows a downsampled thumbnail of the last captured HEIF or the aperture glyph when
/// there is no capture yet. Opens the Darkroom editor.
struct CaptureThumbnailButton: View {
    let thumbnailData: Data?
    /// Lightweight identity of the last capture (timestamp) so `.task(id:)` never compares
    /// multi-megabyte HEIF `Data` on unrelated view updates.
    let thumbnailToken: Date?
    let summaryText: String?
    var diameter: CGFloat = ThemeTokens.Layout.glassButton
    let action: () -> Void

    @State private var thumbnailImage: UIImage?

    private var cornerRadius: CGFloat { ThemeTokens.Radius.thumbnail }

    var body: some View {
        Button(action: action) {
            ZStack {
                if let thumbnailImage {
                    Image(uiImage: thumbnailImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: diameter, height: diameter)
                        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                } else {
                    // Empty placeholder uses a photo-stack glyph — never the aperture glyph, which
                    // belongs to the Lens & Aperture control (right rail in Landscape).
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: diameter * 0.38, weight: .medium))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .frame(width: diameter, height: diameter)
                }
            }
            .frame(width: diameter, height: diameter)
            .cineGlassSurface(outline: .rounded(cornerRadius: cornerRadius), tone: .control)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .task(id: thumbnailToken) {
            await loadThumbnail()
        }
        .accessibilityLabel(
            summaryText == nil
                ? "Open Darkroom, no captures yet"
                : "Last capture, open Darkroom editor"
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
