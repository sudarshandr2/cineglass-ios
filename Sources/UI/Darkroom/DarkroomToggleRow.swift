import SwiftUI

/// Labeled switch row (≥ 44 pt tall) used by the Film Lab panel and Model Installer.
struct DarkroomToggleRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.80))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(ThemeTokens.tungstenAmber)
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .accessibilityLabel(title)
    }
}
