import SwiftUI

/// Quick Film Lab floating glass popover opened by the golden Film Reel button: Film Stock chips,
/// R/G/B Printer Lights (`0...50`, neutral `25/25/25`), Halation, and Grain. Every change flows
/// straight into `AppState.filmLab` and is applied to the next capture's `LabTimingOverrides`.
struct FilmLabPopover: View {
    @Bindable var appState: AppState
    let maxHeight: CGFloat

    private static let redTint = Color(red: 1.0, green: 0.44, blue: 0.40)
    private static let greenTint = Color(red: 0.48, green: 0.86, blue: 0.56)
    private static let blueTint = Color(red: 0.48, green: 0.70, blue: 1.0)

    var body: some View {
        let scrollHeight = min(430, max(maxHeight - 90, 140))
        VStack(alignment: .leading, spacing: 10) {
            GlassPanelHeader(
                title: "Film Lab",
                subtitle: appState.selectedFilmStockDisplayName,
                trailingText: appState.filmLab.isCustomized ? "CUSTOM" : nil,
                onClose: { appState.dismissPanel() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    stockRow
                    printerLightsSection
                    effectSlider(
                        title: "HALATION",
                        value: $appState.halationScale,
                        accessibilityLabel: "Halation scale",
                        readout: "×" + appState.halationScale.formatted(.number.precision(.fractionLength(2)).grouping(.never))
                    )
                    effectSlider(
                        title: "GRAIN",
                        value: $appState.grainScale,
                        accessibilityLabel: "Grain scale",
                        readout: "×" + appState.grainScale.formatted(.number.precision(.fractionLength(2)).grouping(.never))
                    )
                    grainToggle
                    ScrubberResetButton(
                        title: "Reset Film Lab to Stock Automatic",
                        isEnabled: appState.filmLab.isCustomized
                    ) {
                        appState.resetFilmLab()
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: scrollHeight)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    // MARK: - Stock

    private var stockRow: some View {
        Group {
            if appState.filmCatalog.isEmpty {
                Text("No film stocks bundled.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                    .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget, alignment: .leading)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(appState.filmCatalog) { profile in
                            stockChip(profile)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Film stock")
    }

    private func stockChip(_ profile: FilmStockProfile) -> some View {
        let isSelected = appState.selectedFilmStockProfile?.id == profile.id
        return Button {
            appState.selectFilmStock(id: profile.id)
        } label: {
            Text(profile.resolvedShortCode)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                .padding(.horizontal, 12)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.08)),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(profile.displayName)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Printer lights

    private var printerLightsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("PRINTER LIGHTS · R/G/B")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button {
                    appState.printerLightsAreManual = true
                    appState.resetPrinterLights()
                } label: {
                    Text("NEUTRAL")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(appState.printerLightsAreManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.6))
                        .padding(.horizontal, 6)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Reset printer lights to neutral 25 25 25")
                Toggle("Manual printer lights", isOn: $appState.printerLightsAreManual)
                    .labelsHidden()
                    .tint(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 44, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Manual printer lights")
            }
            printerChannel(
                title: "R",
                value: $appState.printerLightRed,
                tint: Self.redTint,
                accessibilityLabel: "Red printer light"
            )
            printerChannel(
                title: "G",
                value: $appState.printerLightGreen,
                tint: Self.greenTint,
                accessibilityLabel: "Green printer light"
            )
            printerChannel(
                title: "B",
                value: $appState.printerLightBlue,
                tint: Self.blueTint,
                accessibilityLabel: "Blue printer light"
            )
        }
    }

    private func printerChannel(
        title: String,
        value: Binding<Double>,
        tint: Color,
        accessibilityLabel: String
    ) -> some View {
        let isManual = appState.printerLightsAreManual
        return HStack(spacing: 8) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 14, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: value, in: FilmLabSettings.printerLightRange, step: 1)
                .tint(tint)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .disabled(!isManual)
                .opacity(isManual ? 1 : 0.45)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(isManual ? "\(Int(value.wrappedValue.rounded()))" : "Automatic")
            Text("\(Int(value.wrappedValue.rounded()))")
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(isManual ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.6))
                .frame(minWidth: 26, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Halation & grain

    private func effectSlider(
        title: String,
        value: Binding<Double>,
        accessibilityLabel: String,
        readout: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(width: 62, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityHidden(true)
            Slider(value: value, in: FilmLabSettings.effectScaleRange, step: 0.05)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(readout)
            Text(readout)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(minWidth: 46, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var grainToggle: some View {
        Toggle(isOn: $appState.grainEnabled) {
            Text("Physical film grain")
                .font(.footnote.weight(.medium))
                .foregroundStyle(ThemeTokens.opticalWhite)
        }
        .tint(ThemeTokens.tungstenAmber)
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .accessibilityLabel("Physical film grain")
        .accessibilityValue(appState.grainEnabled ? "On" : "Off")
    }
}
