import SwiftUI
import UIKit

/// Full-bleed rounded-square last-photo thumbnail (48 × 48 pt default) with a subtle 1 px
/// `white 10%` inner rim — no bulky pill chrome, no glass. Shows a downsampled thumbnail of the
/// last capture or a photo-stack glyph when there is no capture yet. Opens the Photo Grid Gallery.
struct CaptureThumbnailButton: View {
    let thumbnailData: Data?
    /// Lightweight identity of the last capture (timestamp) so `.task(id:)` never compares
    /// multi-megabyte HEIF `Data` on unrelated view updates.
    let thumbnailToken: Date?
    let summaryText: String?
    /// Stage 9C background capture queue: unfinished capture jobs (0 = idle) shown as a subtle
    /// pending-count badge on the thumbnail.
    var pendingCount: Int = 0
    /// Current background job progress in `0...1` drawn as a thin `signalAmber` ring.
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
                    // belongs to the Live Depth control.
                    Image(systemName: "photo.on.rectangle")
                        .font(.system(size: diameter * 0.36, weight: .medium))
                        .foregroundStyle(ThemeTokens.boneWhite)
                        .frame(width: diameter, height: diameter)
                }
            }
            .frame(width: diameter, height: diameter)
            .background(
                ThemeTokens.tactileKey,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if pendingCount > 0 {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .trim(from: 0, to: max(0.04, min(progress, 1)))
                        .stroke(ThemeTokens.signalAmber, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .padding(-2)
                        .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.2), value: progress)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Text("\(pendingCount)")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.chassis)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(ThemeTokens.signalAmber, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .offset(x: 4, y: -4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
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
