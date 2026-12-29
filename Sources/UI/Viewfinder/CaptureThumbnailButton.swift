import SwiftUI
import UIKit

/// Rounded-square Last Capture thumbnail (48 × 48 pt default) with a crisp refractive glass
/// border. Shows a downsampled thumbnail of the last captured HEIF or the aperture glyph when
/// there is no capture yet. Opens the Photo Grid Gallery.
struct CaptureThumbnailButton: View {
    let thumbnailData: Data?
    /// Lightweight identity of the last capture (timestamp) so `.task(id:)` never compares
    /// multi-megabyte HEIF `Data` on unrelated view updates.
    let thumbnailToken: Date?
    let summaryText: String?
    /// Stage 9C background capture queue: unfinished capture jobs (0 = idle) shown as a subtle
    /// pending-count badge on the thumbnail.
    var pendingCount: Int = 0
    /// Current background job progress in `0...1` drawn as a thin Tungsten Amber ring.
    var progress: Double = 0
    var diameter: CGFloat = ThemeTokens.Layout.glassButton
    let action: () -> Void

    @State private var thumbnailImage: UIImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            .overlay {
                if pendingCount > 0 {
                    // Subtle progress ring + count badge (Stage 9C background capture queue).
                    Circle()
                        .trim(from: 0, to: max(0.04, min(progress, 1)))
                        .stroke(ThemeTokens.tungstenAmber, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(-2)
                        .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.2), value: progress)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Text("\(pendingCount)")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.obsidian)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(ThemeTokens.obsidian.opacity(0.65), lineWidth: 1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .offset(x: 4, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .cineGlassSurface(outline: .rounded(cornerRadius: cornerRadius), tone: .control)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .task(id: thumbnailToken) {
            await loadThumbnail()
        }
        .accessibilityLabel(
            summaryText == nil
                ? "Open Photo Grid Gallery, no captures yet"
                : "Last capture, open Photo Grid Gallery"
        )
        .accessibilityValue(accessibilityValueText)
    }

    private var accessibilityValueText: String {
        let base = summaryText ?? ""
        guard pendingCount > 0 else { return base }
        let percent = Int((max(0, min(progress, 1)) * 100).rounded())
        return base.isEmpty ? "\(pendingCount) rendering · \(percent)%" : "\(base) · \(pendingCount) rendering · \(percent)%"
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
