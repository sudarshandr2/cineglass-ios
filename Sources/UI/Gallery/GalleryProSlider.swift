import SwiftUI

/// Compact Rams precision slider used by the Stage 13A `Mist` and `Tilt-Shift` sub-panels:
/// mono label + amber tabular readout above a 44 pt amber-tinted track, or a compact single-row
/// variant (`compact: true`: label | 44 pt track | readout) so three Mist sliders fit inside the
/// Gallery bottom deck without clipping. Double-tap resets to the neutral value with a detent
/// haptic; VoiceOver exposes a custom `Reset` action.
struct GalleryProSlider: View {
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let resetValue: Double
    let accessibilityLabel: String
    let accessibilityHint: String
    var compact: Bool = false
    var onReset: (() -> Void)? = nil

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group {
            if compact {
                compactLayout
            } else {
                stackedLayout
            }
        }
    }

    private var stackedLayout: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: ThemeTokens.Spacing.sm) {
                titleLabel
                Spacer(minLength: 4)
                valueLabel
            }
            .frame(minHeight: 20)
            sliderControl
        }
    }

    private var compactLayout: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            titleLabel
                .frame(width: 58, alignment: .leading)
            sliderControl
            valueLabel
                .frame(width: 56, alignment: .trailing)
        }
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
    }

    private var titleLabel: some View {
        Text(title)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .foregroundStyle(ThemeTokens.graphite)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityHidden(true)
    }

    private var valueLabel: some View {
        Text(valueText)
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(ThemeTokens.signalAmber)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .contentTransition(.numericText())
            .accessibilityHidden(true)
    }

    private var sliderControl: some View {
        Slider(value: clampedBinding, in: range)
            .tint(ThemeTokens.signalAmber)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(valueText)
            .accessibilityHint(accessibilityHint)
            .accessibilityAction(named: Text("Reset")) {
                reset()
            }
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    reset()
                }
            )
    }

    private var clampedBinding: Binding<Double> {
        Binding(
            get: {
                let safe = value.isFinite ? value : resetValue
                return min(max(safe, range.lowerBound), range.upperBound)
            },
            set: { newValue in
                let safe = newValue.isFinite ? newValue : resetValue
                let clamped = min(max(safe, range.lowerBound), range.upperBound)
                if value != clamped {
                    value = clamped
                }
            }
        )
    }

    private func reset() {
        guard isEnabled else { return }
        if value != resetValue {
            value = resetValue
        }
        onReset?()
        HapticsEngine.shared.play(.manualTick)
    }
}
