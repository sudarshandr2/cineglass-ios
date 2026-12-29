import SwiftUI
import UIKit

/// One saved session row in the Darkroom library: rendered preview thumbnail, lens / aperture /
/// film stock / pipeline summary, byte size + capture date, open and delete actions.
struct DarkroomSessionRow: View {
    let summary: DarkroomSessionSummary
    let lensEngraving: String
    let stockBadge: String
    let onOpen: () -> Void
    let onDelete: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            Button(action: onOpen) {
                HStack(spacing: ThemeTokens.Spacing.md) {
                    thumbnailView
                    textBlock
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 76)
                .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Open session, \(lensEngraving)")
            .accessibilityValue(accessibilityValue)
            .accessibilityHint("Loads the captured RAW, cached depth map, and saved edits into the Darkroom")

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.danger)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Delete session, \(lensEngraving)")
            .accessibilityHint("Removes the stored RAW, depth cache, preview, and edits from this device")
        }
        .padding(.leading, ThemeTokens.Spacing.sm)
        .padding(.trailing, ThemeTokens.Spacing.xxs)
        .padding(.vertical, ThemeTokens.Spacing.xs)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
        .task(id: summary.previewURL) {
            await loadThumbnail()
        }
    }

    private var thumbnailView: some View {
        ZStack {
            ThemeTokens.obsidian
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 60, height: 60)
                    .clipShape(.rect(cornerRadius: ThemeTokens.Radius.chip))
            } else {
                Image(systemName: "photo")
                    .font(.body.weight(.light))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
            }
        }
        .frame(width: 60, height: 60)
        .clipShape(.rect(cornerRadius: ThemeTokens.Radius.chip))
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var textBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(lensEngraving)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(lookSummary)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text(metaSummary)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private var lookSummary: String {
        let record = summary.record
        let aperture = ParameterScale.formatAperture(record.aperture)
        let rawStock = stockBadge.isEmpty ? record.filmStockId : stockBadge
        let stock = CameraNoneSelection.isNone(rawStock) ? CameraNoneSelection.displayName : rawStock
        let modePrefix = record.cameraMode.map { "\($0.shortLabel) · " }
            ?? record.captureMode.map { "\(CameraMode(legacyProcessingMode: $0).shortLabel) · " }
            ?? ""
        return "\(modePrefix)\(aperture) · \(stock) · \(record.pipelineMode.displayName)"
    }

    private var metaSummary: String {
        let size = summary.totalBytes.formatted(.byteCount(style: .file))
        let date = summary.record.createdAt.formatted(date: .abbreviated, time: .shortened)
        let depth = summary.hasDepth ? "DEPTH ✓" : "NO DEPTH"
        return "\(size) · \(depth) · \(date)"
    }

    private var accessibilityValue: String {
        "\(lookSummary). \(metaSummary)"
    }

    private func loadThumbnail() async {
        guard let url = summary.previewURL, let data = try? Data(contentsOf: url) else {
            thumbnail = nil
            return
        }
        if let jpeg = await ThumbnailDecoder.shared.makeThumbnailJPEGData(from: data, maxPixelSize: 200) {
            thumbnail = UIImage(data: jpeg)
        } else {
            thumbnail = UIImage(data: data)
        }
    }
}
