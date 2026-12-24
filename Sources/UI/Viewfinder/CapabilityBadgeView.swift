import SwiftUI

/// Small capability pill for the top HUD (`RAW`, `DEPTH`). Supported capabilities show a filled
/// Tungsten Amber status dot and Optical White label; unsupported ones dim to Secondary Ink with
/// a hollow dot so state is never conveyed by color alone.
struct CapabilityBadgeView: View {
    let title: String
    let isAvailable: Bool

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isAvailable ? ThemeTokens.tungstenAmber : Color.clear)
                .frame(width: 6, height: 6)
                .overlay {
                    if !isAvailable {
                        Circle().strokeBorder(ThemeTokens.secondaryInk, lineWidth: 1)
                    }
                }
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(isAvailable ? ThemeTokens.opticalWhite : ThemeTokens.secondaryInk)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ThemeTokens.subtleFill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(
                ThemeTokens.opticalWhite.opacity(isAvailable ? 0.24 : 0.12),
                lineWidth: 1
            )
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(isAvailable ? "available" : "unavailable")")
    }
}
