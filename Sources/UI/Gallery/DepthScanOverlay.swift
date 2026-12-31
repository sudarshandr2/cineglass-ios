import SwiftUI

/// Dot-matrix depth scan overlay shown across the Gallery Photo Mode stage while Depth Pro 2
/// inference is actively running. A sleek sweeping halftone dot-matrix band with a hairline
/// `signalAmber` scan line travels down the photo — zero floating pills or borders on the
/// photograph. Reduce Motion keeps a static centered band with no sweeping animation.
struct DepthScanOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            let phase = time.truncatingRemainder(dividingBy: 2.2) / 2.2
            let sweep = reduceMotion ? 0.5 : CGFloat(0.14 + 0.72 * phase)
            Canvas { context, size in
                drawMatrix(in: &context, size: size, sweep: sweep)
            }
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reading the depth")
    }

    // MARK: - Halftone dot matrix + scan band

    private func drawMatrix(in context: inout GraphicsContext, size: CGSize, sweep: CGFloat) {
        guard size.width > 8, size.height > 8 else { return }
        let step = max(6, min(size.width, size.height) / 24.0)
        let columns = max(Int(size.width / step), 1)
        let rows = max(Int(size.height / step), 1)
        let amber = ThemeTokens.signalAmber
        let white = ThemeTokens.boneWhite

        for row in 0..<rows {
            let y = (CGFloat(row) + 0.5) * step
            let normalizedY = y / size.height
            let distance = abs(normalizedY - sweep)
            let falloff = max(0, 1 - distance / 0.11)
            let band = falloff * falloff
            for column in 0..<columns {
                let x = (CGFloat(column) + 0.5) * step
                let radius = step * (0.14 + 0.13 * band)
                let dot = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                if band > 0.18 {
                    context.fill(
                        Path(ellipseIn: dot),
                        with: .color(amber.opacity(0.26 + 0.64 * band))
                    )
                } else {
                    context.fill(
                        Path(ellipseIn: dot),
                        with: .color(white.opacity(0.07 + 0.10 * band))
                    )
                }
            }
        }

        // Soft amber sweep glow band around the scan line.
        let bandHeight = size.height * 0.18
        let bandRect = CGRect(
            x: 0,
            y: max(sweep * size.height - bandHeight / 2, 0),
            width: size.width,
            height: bandHeight
        )
        context.fill(
            Path(bandRect),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: amber.opacity(0.0), location: 0.0),
                    .init(color: amber.opacity(0.20), location: 0.5),
                    .init(color: amber.opacity(0.0), location: 1.0)
                ]),
                startPoint: CGPoint(x: 0, y: bandRect.minY),
                endPoint: CGPoint(x: 0, y: bandRect.maxY)
            )
        )

        // Crisp sweeping scan line.
        let lineRect = CGRect(
            x: 0,
            y: min(max(sweep * size.height - 1, 0), size.height - 2),
            width: size.width,
            height: 1.5
        )
        context.fill(Path(lineRect), with: .color(amber.opacity(0.84)))
    }
}
