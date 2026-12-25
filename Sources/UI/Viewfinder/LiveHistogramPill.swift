import SwiftUI

/// Compact floating refractive-glass micro-pill that renders the live 64-bin luminance waveform
/// as a crisp horizontal sparkline. Collapses at accessibility text sizes (layout returns a
/// zero-width frame). Slim 30 pt strip with a matte hairline border.
struct LiveHistogramPill: View {
    let bins: [Float]
    var isCompact: Bool = false

    var body: some View {
        LiveHistogramWaveform(bins: bins)
            .fill(
                LinearGradient(
                    colors: [Color.white.opacity(0.72), Color.white.opacity(0.20)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                LiveHistogramWaveform(bins: bins)
                    .stroke(Color.white.opacity(0.78), lineWidth: 0.6)
            }
            .padding(.horizontal, isCompact ? 5 : 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: false, tone: .control, hasShadow: false)
            .overlay {
                Capsule()
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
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
