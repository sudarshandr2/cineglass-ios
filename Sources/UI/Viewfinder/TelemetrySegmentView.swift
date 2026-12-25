import SwiftUI

/// One tappable segment of the unified refractive-glass telemetry capsule (`ISO 400 | S 1/50 |
/// EV 0.0 | WB 5600K`). Micro-label in Tungsten Amber, SF Mono value in Optical White, amber
/// dot + tinted capsule when the parameter is manually overridden. Tap opens the precision ruler;
/// long-press resets that parameter to Auto (also exposed as a VoiceOver custom action).
struct TelemetrySegmentView: View {
    let label: String
    let value: String
    let isPresented: Bool
    let isManual: Bool
    let accessibilityTitle: String
    let accessibilityValue: String
    let resetActionName: String
    let onTap: () -> Void
    let onReset: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(label)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                if isManual {
                    Circle()
                        .fill(ThemeTokens.tungstenAmber)
                        .frame(width: 4, height: 4)
                        .accessibilityHidden(true)
                }
            }
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: value)
        }
        .padding(.horizontal, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            if isPresented || isManual {
                Capsule().fill(Color.black.opacity(isPresented ? 0.34 : 0.22))
            }
        }
        .contentShape(Rectangle())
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
