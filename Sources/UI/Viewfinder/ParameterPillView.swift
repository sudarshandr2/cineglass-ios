import SwiftUI

/// One thumb-deck parameter pill.
///
/// Tap opens / closes its `ManualScrubberPopover`. A long press on a Tungsten Amber (manually
/// overridden) pill resets that parameter straight back to Lens Auto. Built with an exclusive
/// tap-vs-long-press composite gesture so a long press never also fires the tap, plus explicit
/// VoiceOver button traits and adjustable actions.
struct ParameterPillView: View {
    let parameter: ActiveParameterPopover
    let valueText: String
    let isManual: Bool
    let isPresented: Bool
    let onTap: () -> Void
    let onLongPressReset: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var isPressed = false

    private var canReset: Bool {
        isManual || parameter == .filmStock
    }

    private var resetActionTitle: String {
        parameter == .filmStock ? "Reset to Default Stock" : "Reset to Auto"
    }

    private var accessibilityValueText: String {
        if parameter == .filmStock {
            return "\(valueText), stock selector"
        }
        return "\(valueText), \(isManual ? "manual override" : "auto")"
    }

    private var accessibilityHintText: String {
        isManual
            ? "Double tap to adjust. Long press to reset to auto."
            : "Double tap to adjust."
    }

    var body: some View {
        if canReset {
            interactivePill
                .accessibilityAction(named: Text(resetActionTitle)) {
                    onLongPressReset()
                }
        } else {
            interactivePill
        }
    }

    private var interactivePill: some View {
        HStack(spacing: 5) {
            if isManual {
                Text("M")
                    .font(ThemeTokens.monoDigits(.caption, weight: .heavy))
                    .foregroundStyle(ThemeTokens.obsidian)
                    .frame(minWidth: 16, minHeight: 17)
                    .background(
                        ThemeTokens.tungstenAmber,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }
            Text(valueText)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(isManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                .contentTransition(.numericText())
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .cineGlassPill(isActive: isManual)
        .overlay {
            if isPresented && !isManual {
                Capsule().strokeBorder(ThemeTokens.opticalWhite.opacity(0.55), lineWidth: 1.5)
            }
        }
        .scaleEffect(isPressed && !reduceMotion ? 0.95 : 1)
        .opacity(isPressed ? 0.86 : 1)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.12) : Animation.spring(duration: 0.22, bounce: 0.16),
            value: isPressed
        )
        .animation(.easeOut(duration: 0.18), value: isManual)
        .contentShape(Capsule())
        .gesture(primaryGesture)
        .simultaneousGesture(pressTrackingGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parameter.title)
        .accessibilityValue(accessibilityValueText)
        .accessibilityHint(accessibilityHintText)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            onTap()
        }
    }

    /// Tap and long press are mutually exclusive: whichever succeeds first cancels the other.
    private var primaryGesture: some Gesture {
        ExclusiveGesture(
            TapGesture(),
            LongPressGesture(minimumDuration: 0.45, maximumDistance: 16)
        )
        .onEnded { value in
            switch value {
            case .first:
                onTap()
            case .second:
                if isManual {
                    onLongPressReset()
                }
            @unknown default:
                break
            }
        }
    }

    /// Tracks touch-down for instant press feedback without stealing the tap / long press.
    ///
    /// A near-instant `LongPressGesture` (rather than a zero-distance `DragGesture`) is used so
    /// the surrounding horizontal `ScrollView` keeps native pan recognition while scrolling the
    /// pill strip.
    private var pressTrackingGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.01, maximumDistance: 16)
            .updating($isPressed) { _, pressed, _ in
                pressed = true
            }
    }
}
