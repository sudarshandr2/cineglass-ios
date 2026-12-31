import SwiftUI

/// Rangefinder brightline crop overlay drawn when the requested focal length exceeds the
/// hardware's optical reach (`digitalCropFactor > 1.0`): matte dimming outside the crop, a
/// razor-thin `boneWhite` brightline, crisp corner ticks, and a compact tabular crop badge.
struct RangefinderCropOverlay: View {
    let frameRect: CGRect
    let cropRect: CGRect
    let cropFactor: Double

    var body: some View {
        ZStack(alignment: .topLeading) {
            FrameMatteShape(outerRect: frameRect, cutoutRect: cropRect)
                .fill(ThemeTokens.opticalCanvas.opacity(0.42), style: FillStyle(eoFill: true))

            Path { path in
                path.addRect(cropRect)
            }
            .stroke(ThemeTokens.opticalCanvas.opacity(0.55), lineWidth: 2.5)

            Path { path in
                path.addRect(cropRect)
            }
            .stroke(ThemeTokens.boneWhite.opacity(0.78), lineWidth: 0.75)

            CornerBracketsShape(cornerLength: 18)
                .stroke(
                    ThemeTokens.boneWhite.opacity(0.95),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .square, lineJoin: .miter)
                )
                .frame(width: cropRect.width, height: cropRect.height)
                .position(x: cropRect.midX, y: cropRect.midY)

            cropBadge
        }
    }

    private var cropBadge: some View {
        let factorText = cropFactor.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return Text("CROP ×\(factorText)")
            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
            .foregroundStyle(ThemeTokens.boneWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, ThemeTokens.Spacing.sm)
            .padding(.vertical, ThemeTokens.Spacing.xs)
            .background(
                ThemeTokens.recessedWell.opacity(0.9),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .position(x: cropRect.midX, y: cropRect.minY + 16)
    }
}
