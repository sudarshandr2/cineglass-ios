import SwiftUI

/// Circular refractive-glass `ISO` / `WB` readout pill used in the Landscape right rail. Tap opens
/// its floating precision ruler; long-press resets the parameter to Auto. Shows the amber active
/// ring when manually overridden.
struct RailCircularPill: View {
    let label: String
    let value: String
    let isPresented: Bool
    let isManual: Bool
    let accessibilityTitle: String
    let accessibilityValue: String
    let resetActionName: String
    let onTap: () -> Void
    let onReset: () -> Void

    var body: some View {
        VStack(spacing: -1) {
            Text(label)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .lineLimit(1)
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isPresented || isManual {
                Circle().fill(Color.black.opacity(isPresented ? 0.34 : 0.22))
            }
        }
        .cineGlassPill(isActive: isManual || isPresented, tone: .control)
        .contentShape(Circle())
        .onTapGesture(perform: onTap)
        .onLongPressGesture(minimumDuration: 0.45, perform: onReset)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(isManual ? "\(accessibilityValue), manual" : accessibilityValue)
        .accessibilityHint("Double tap to adjust. Long press to reset to Auto.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onTap() }
        .accessibilityAction(named: Text(resetActionName)) { onReset() }
    }
}
