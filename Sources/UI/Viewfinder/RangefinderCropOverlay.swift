import SwiftUI

/// Rangefinder brightline crop overlay drawn when the requested focal length exceeds the
/// hardware's optical reach (`digitalCropFactor > 1.0`). Dims the area that will be cropped
/// away and draws a Leica-style brightline frame with a live crop-factor badge.
///
/// Like the main frame guides, every hairline is a dual stroke (dark Obsidian under-stroke +
/// Optical White over-stroke) so the brightline stays ≥ 3:1 even against a white sky.
struct RangefinderCropOverlay: View {
    let frameRect: CGRect
    let cropRect: CGRect
    let cropFactor: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            FrameMatteShape(outerRect: frameRect, cutoutRect: cropRect)
                .fill(ThemeTokens.obsidian.opacity(0.34), style: FillStyle(eoFill: true))

            Path { path in
                path.addRect(cropRect)
            }
            .stroke(ThemeTokens.obsidian.opacity(0.55), lineWidth: 3)

            Path { path in
                path.addRect(cropRect)
            }
            .stroke(ThemeTokens.opticalWhite.opacity(0.34), lineWidth: 1)

            CornerBracketsShape(cornerLength: 22)
                .stroke(
                    ThemeTokens.obsidian.opacity(0.65),
                    style: StrokeStyle(lineWidth: 5, lineCap: .square, lineJoin: .miter)
                )
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)

            CornerBracketsShape(cornerLength: 22)
                .stroke(
                    ThemeTokens.opticalWhite.opacity(0.95),
                    style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter)
                )
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)

            cropBadge
        }
    }

    private var cropBadge: some View {
        let factorText = cropFactor.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return Text("RANGEFINDER CROP ×\(factorText)")
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(ThemeTokens.obsidian.opacity(0.86), in: Capsule())
            .overlay {
                Capsule().strokeBorder(ThemeTokens.opticalWhite.opacity(0.24), lineWidth: 1)
            }
            .position(x: cropRect.midX, y: cropRect.minY + 16)
    }
}
