import SwiftUI

/// Compact live 64-bin luminance waveform sparkline seated inside the Manual tray header.
/// Matte `chassis` recess (no border, no glass), `boneWhite` waveform. VoiceOver reports the peak
/// brightness bin.
struct LiveHistogramPill: View {
    let bins: [Float]
    var isCompact: Bool = false

    var body: some View {
        LiveHistogramWaveform(bins: bins)
            .fill(ThemeTokens.boneWhite.opacity(0.78))
            .overlay {
                LiveHistogramWaveform(bins: bins)
                    .stroke(ThemeTokens.boneWhite.opacity(0.9), lineWidth: 0.5)
            }
            .padding(.horizontal, isCompact ? 4 : 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ThemeTokens.chassis, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
