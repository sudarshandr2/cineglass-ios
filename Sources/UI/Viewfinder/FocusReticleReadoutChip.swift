import SwiftUI

/// Micro-readout chip under the focus reticle: lock glyph + approximate distance + live EV100.
struct FocusReticleReadoutChip: View {
    let distanceMeters: Double?
    let ev100: Double
    let isLocked: Bool

    private var readoutText: String {
        let distance: String
        if let distanceMeters {
            distance = "~" + distanceMeters.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + "m"
        } else {
            distance = "—"
        }
        let ev = ev100.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return "\(distance) · EV \(ev)"
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isLocked ? "lock.fill" : "viewfinder")
                .font(.system(.caption, design: .default, weight: .bold))
            Text(readoutText)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .contentTransition(.numericText())
        }
        .foregroundStyle(isLocked ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(maxWidth: 240)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(ThemeTokens.obsidian.opacity(0.82), in: Capsule())
        .overlay {
            Capsule().strokeBorder(
                isLocked ? ThemeTokens.tungstenAmber.opacity(0.75) : ThemeTokens.opticalWhite.opacity(0.22),
                lineWidth: 1
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .animation(.easeOut(duration: 0.16), value: isLocked)
    }
}
