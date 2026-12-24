import SwiftUI

/// Read-only focal status pill: `51mm AUTO` in Optical White, or `62mm MAN` in Tungsten Amber
/// with an amber border when focal length has been manually overridden.
struct FocalStatusBadge: View {
    let focalLength35mm: Double
    let isManual: Bool

    private var focalText: String {
        let value = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(value)mm"
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(focalText)
                .contentTransition(.numericText())
            Text(isManual ? "MAN" : "AUTO")
        }
        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
        .foregroundStyle(isManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minHeight: 34)
        .cineGlassPill(isActive: isManual)
        .fixedSize(horizontal: true, vertical: false)
        .animation(.easeOut(duration: 0.18), value: isManual)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focal length")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        let value = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(value) millimeters, \(isManual ? "manual override" : "auto")"
    }
}
