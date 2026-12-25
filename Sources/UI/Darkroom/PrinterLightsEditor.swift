import SwiftUI

/// R / G / B printer lights on the `0...50` cinema scale (neutral `25/25/25`) with a one-tap
/// neutral reset. Sliders are active only while manual printer lights are enabled.
struct PrinterLightsEditor: View {
    @Bindable var darkroom: DarkroomState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("PRINTER LIGHTS · R/G/B")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                resetButton
                Toggle("Manual printer lights", isOn: $darkroom.printerLightsAreManual)
                    .labelsHidden()
                    .tint(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 44, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Manual printer lights")
            }

            channelSlider(
                title: "R",
                value: $darkroom.printerLightRed,
                tint: Color(red: 1.0, green: 0.44, blue: 0.40),
                label: "Red printer light"
            )
            channelSlider(
                title: "G",
                value: $darkroom.printerLightGreen,
                tint: Color(red: 0.48, green: 0.86, blue: 0.56),
                label: "Green printer light"
            )
            channelSlider(
                title: "B",
                value: $darkroom.printerLightBlue,
                tint: Color(red: 0.48, green: 0.70, blue: 1.0),
                label: "Blue printer light"
            )
        }
    }

    private var resetButton: some View {
        Button {
            darkroom.printerLightsAreManual = true
            darkroom.resetPrinterLights()
            darkroom.haptics.play(.resetAuto)
        } label: {
            Text(summaryText)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(darkroom.printerLightsAreManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        darkroom.printerLightsAreManual ? ThemeTokens.tungstenAmber.opacity(0.78) : Color.white.opacity(0.16),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Printer lights")
        .accessibilityValue(darkroom.printerLightsAreManual
            ? "\(summaryText). Activate to reset to neutral 25 25 25"
            : "Automatic. Activate for manual neutral 25 25 25")
        .accessibilityHint("Resets R, G and B printer lights to neutral 25")
    }

    private var summaryText: String {
        guard darkroom.printerLightsAreManual else { return "AUTO" }
        return "\(Int(darkroom.printerLightRed.rounded())) · \(Int(darkroom.printerLightGreen.rounded())) · \(Int(darkroom.printerLightBlue.rounded()))"
    }

    private func channelSlider(
        title: String,
        value: Binding<Double>,
        tint: Color,
        label: String
    ) -> some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 14, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: value, in: 0...50, step: 1)
                .tint(tint)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .disabled(!darkroom.printerLightsAreManual)
                .opacity(darkroom.printerLightsAreManual ? 1 : 0.42)
                .accessibilityLabel(label)
                .accessibilityValue(darkroom.printerLightsAreManual
                    ? "\(Int(value.wrappedValue.rounded()))"
                    : "Automatic")
            Text("\(Int(value.wrappedValue.rounded()))")
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(darkroom.printerLightsAreManual ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.62))
                .frame(minWidth: 26, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}
