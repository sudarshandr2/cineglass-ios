import SwiftUI

/// Compact floating refractive-glass pill that renders the live 64-bin luminance waveform as a
/// crisp translucent-white filled `Path`. Collapses to a narrower sparkline at 375 pt widths and
/// fades out gracefully at accessibility text sizes (layout returns a zero-width frame).
struct LiveHistogramPill: View {
    let bins: [Float]
    var isCompact: Bool = false

    var body: some View {
        LiveHistogramWaveform(bins: bins)
            .fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.80), Color.white.opacity(0.24)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                LiveHistogramWaveform(bins: bins)
                    .stroke(Color.white.opacity(0.85), lineWidth: 0.75)
            }
            .padding(.horizontal, isCompact ? 6 : 8)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(tone: .control)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Live luminance histogram")
            .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        let peakBin = LiveHistogramMath.peakBinIndex(bins)
        let percent = Int(((Double(peakBin) + 0.5) / Double(LiveHistogramMath.binCount) * 100).rounded())
        return "Peak near \(percent) percent brightness"
    }
}
