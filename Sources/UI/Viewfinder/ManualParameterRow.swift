import SwiftUI

/// One compact precision-detent scrubber row inside the floating A/M manual overlay (Slice 9D):
/// parameter label, SF Mono live readout, discrete slider over the canonical `ParameterScale`
/// detents, and a 44 pt reset-to-Auto button.
struct ManualParameterRow: View {
    let label: String
    let readout: String
    let scale: ParameterScale
    let stepIndex: Int
    let isManual: Bool
    let resetLabel: String
    let onStepChange: (Int) -> Void
    let onReset: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(width: 42, alignment: .leading)
                .accessibilityHidden(true)

            Text(readout)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: 62, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { Double(clampedStepIndex) },
                    set: { newValue in
                        let next = Int(newValue.rounded())
                        guard next != clampedStepIndex else { return }
                        onStepChange(next)
                    }
                ),
                in: 0...Double(max(scale.count - 1, 1)),
                step: 1
            )
            .tint(ThemeTokens.tungstenAmber)
            .frame(maxWidth: .infinity, minHeight: 44)
            .accessibilityLabel(label)
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment:
                    onStepChange(clampedStepIndex + 1)
                case .decrement:
                    onStepChange(clampedStepIndex - 1)
                @unknown default:
                    break
                }
            }

            Button(action: onReset) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(isManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.55))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!isManual)
            .accessibilityLabel(resetLabel)
            .accessibilityValue(isManual ? "Manual" : "Auto")
        }
        .frame(minHeight: 44)
    }

    private var clampedStepIndex: Int {
        scale.clampedIndex(stepIndex)
    }
}
