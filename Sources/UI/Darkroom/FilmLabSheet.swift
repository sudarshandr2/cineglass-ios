import SwiftUI

/// Film Lab tab (PLAN.md §1.2 / §5): film stock roster, manual Negative Exposure (`-3…+3 EV`),
/// R/G/B Printer Lights (`0…50`, neutral `25` reset), Print Contrast, Halation, Grain scale/toggle,
/// and Negative / Print Fade toggles. Rendered inline in the Darkroom's bottom deck.
struct FilmLabSheet: View {
    @Bindable var darkroom: DarkroomState

    private let stockColumns = [
        GridItem(.adaptive(minimum: 148), spacing: ThemeTokens.Spacing.sm)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
            filmStockRoster
            negativeExposureControl
            PrinterLightsEditor(darkroom: darkroom)
            printContrastControl
            halationAndGrainControls
            fadeControls
            resetRow
        }
    }

    // MARK: - Film stock roster

    private var filmStockRoster: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("FILM STOCK · 23 STOCK CATALOG")
            LazyVGrid(columns: stockColumns, spacing: ThemeTokens.Spacing.sm) {
                ForEach(darkroom.filmCatalog) { stock in
                    filmStockChip(stock)
                }
            }
        }
    }

    private func filmStockChip(_ stock: FilmStockProfile) -> some View {
        let isSelected = stock.id == darkroom.selectedFilmStockId
        return Button {
            darkroom.selectFilmStock(id: stock.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(stock.displayName)
                    .font(.footnote.weight(.bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.8)
                Text(stock.shortBadge)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(stock.displayName)
        .accessibilityValue("\(stock.shortBadge). \(isSelected ? "Selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Negative exposure

    private var negativeExposureControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                sectionTitle("NEGATIVE EXPOSURE")
                Spacer(minLength: 4)
                Text(exposureReadout)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(darkroom.negativeExposureIsManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Toggle("Manual negative exposure", isOn: $darkroom.negativeExposureIsManual)
                    .labelsHidden()
                    .tint(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 44, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Manual negative exposure")
            }
            Slider(
                value: $darkroom.negativeExposureEV,
                in: FilmLabSettings.minimumNegativeEV...FilmLabSettings.maximumNegativeEV,
                step: 0.1
            )
            .tint(ThemeTokens.tungstenAmber)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .disabled(!darkroom.negativeExposureIsManual)
            .opacity(darkroom.negativeExposureIsManual ? 1 : 0.42)
            .accessibilityLabel("Negative exposure in stops")
            .accessibilityValue(exposureReadout)
            HStack {
                Text("−3.0 EV")
                Spacer(minLength: 4)
                Text("+3.0 EV")
            }
            .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
            .accessibilityHidden(true)
        }
    }

    private var exposureReadout: String {
        guard darkroom.negativeExposureIsManual else { return "AUTO · 7-class key" }
        let value = darkroom.negativeExposureEV
        let sign = value > 0 ? "+" : ""
        let text = value.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return "\(sign)\(text) EV"
    }

    // MARK: - Print contrast

    private var printContrastControl: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                sectionTitle("PRINT CONTRAST")
                Spacer(minLength: 4)
                Text(darkroom.printContrastIsManual
                    ? darkroom.printContrast.formatted(.number.precision(.fractionLength(2)).grouping(.never))
                    : "STOCK DEFAULT")
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(darkroom.printContrastIsManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Toggle("Manual print contrast", isOn: $darkroom.printContrastIsManual)
                    .labelsHidden()
                    .tint(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 44, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Manual print contrast")
            }
            Slider(
                value: $darkroom.printContrast,
                in: FilmLabSettings.printContrastRange,
                step: 0.01
            )
            .tint(ThemeTokens.tungstenAmber)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .disabled(!darkroom.printContrastIsManual)
            .opacity(darkroom.printContrastIsManual ? 1 : 0.42)
            .accessibilityLabel("Print contrast")
            .accessibilityValue(darkroom.printContrastIsManual
                ? darkroom.printContrast.formatted(.number.precision(.fractionLength(2)).grouping(.never))
                : "Stock default")
        }
    }

    // MARK: - Halation & grain

    private var halationAndGrainControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("HALATION & GRAIN")
            effectSlider(
                title: "HALATION",
                value: $darkroom.halationScale,
                label: "Halation scale",
                readout: "×\(darkroom.halationScale.formatted(.number.precision(.fractionLength(2)).grouping(.never)))"
            )
            effectSlider(
                title: "GRAIN",
                value: $darkroom.grainScale,
                label: "Grain scale",
                readout: "×\(darkroom.grainScale.formatted(.number.precision(.fractionLength(2)).grouping(.never)))"
            )
            DarkroomToggleRow(
                title: "Physical film grain",
                detail: "Negative-density √D clumped grain (Film V2 Step 9)",
                isOn: $darkroom.grainEnabled
            )
        }
    }

    private func effectSlider(
        title: String,
        value: Binding<Double>,
        label: String,
        readout: String
    ) -> some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(width: 64, alignment: .leading)
                .accessibilityHidden(true)
            Slider(value: value, in: FilmLabSettings.effectScaleRange, step: 0.05)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .accessibilityLabel(label)
                .accessibilityValue(readout)
            Text(readout)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(minWidth: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    // MARK: - Fade

    private var fadeControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("FADE")
            DarkroomToggleRow(
                title: "Negative fade",
                detail: "Aged base + fog lift and shoulder softening (Step 10)",
                isOn: $darkroom.negativeFadeEnabled
            )
            DarkroomToggleRow(
                title: "Print dye fade",
                detail: "Differential cyan-first dye attenuation (Step 12)",
                isOn: $darkroom.printFadeEnabled
            )
        }
    }

    private var resetRow: some View {
        DarkroomActionButton(
            title: "RESET FILM LAB TO STOCK AUTOMATIC",
            systemImage: "arrow.counterclockwise",
            emphasis: .secondary,
            isEnabled: darkroom.filmLabHasCustomTiming
        ) {
            darkroom.resetFilmLab()
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .accessibilityAddTraits(.isHeader)
    }
}
