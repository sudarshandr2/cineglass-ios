import SwiftUI

/// Gallery Photo Mode `Film` tab: horizontal 23-stock `FilmStockCardSpec` industrial index cards
/// (`None` strictly first, 4 pt color-key bar, bold tabular stock code, quiet subtitle, generous
/// padding, 1.5 pt `signalAmber` active border) above clean sub-pills
/// (`Stock | Grain | Halation | Lights`) and precision ruler sliders bound directly to
/// `DarkroomState` Film Lab parameters — zero dead controls, zero glass chrome.
struct FilmLabDarkroomPanel: View {
    enum SubTab: String, CaseIterable, Identifiable {
        case stock
        case grain
        case halation
        case lights

        var id: String { rawValue }

        var title: String {
            switch self {
            case .stock: "Stock"
            case .grain: "Grain"
            case .halation: "Halation"
            case .lights: "Lights"
            }
        }
    }

    private enum LightChannel: String, CaseIterable, Identifiable {
        case red = "R"
        case green = "G"
        case blue = "B"

        var id: String { rawValue }
    }

    @Bindable var darkroom: DarkroomState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var subTab: SubTab = .stock
    @State private var activeLightChannel: LightChannel = .red

    private let cardWidth: CGFloat = 74
    private let cardHeight: CGFloat = 88

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            stockStrip
            GallerySubTabBar(
                titles: SubTab.allCases.map(\.title),
                selectedIndex: SubTab.allCases.firstIndex(of: subTab) ?? 0
            ) { index in
                let tab = SubTab.allCases[index]
                guard tab != subTab else { return }
                subTab = tab
            }
            subTabContent
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
        }
    }

    // MARK: - Horizontal 23-stock industrial index cards

    @ViewBuilder
    private var stockStrip: some View {
        if darkroom.filmCatalog.isEmpty {
            Text("No film stocks bundled.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.graphite)
                .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .leading)
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ThemeTokens.Spacing.sm) {
                        noneFilmCard
                            .id(CameraNoneSelection.id)
                        ForEach(darkroom.filmCatalog) { stock in
                            stockCard(stock)
                                .id(stock.id)
                        }
                    }
                    .padding(.vertical, 1)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    scrollToSelected(reader, animated: false)
                }
                .onChange(of: darkroom.selectedFilmStockId) { _, _ in
                    scrollToSelected(reader, animated: true)
                }
            }
            .frame(height: cardHeight + 2)
        }
    }

    private func stockCard(_ stock: FilmStockProfile) -> some View {
        let spec = FilmStockCardSpec.spec(for: stock)
        let isSelected = stock.id == darkroom.selectedFilmStockId
        return Button {
            darkroom.selectFilmStock(id: stock.id)
        } label: {
            FilmIndexCard(
                spec: spec,
                isSelected: isSelected,
                width: cardWidth,
                height: cardHeight
            )
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stock.displayName)
        .accessibilityValue("\(spec.code), \(spec.subtitle)\(isSelected ? ", selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Explicit `Film: None` — clean neutral output (no LUT/emulsion/grain/halation).
    private var noneFilmCard: some View {
        let isSelected = darkroom.isFilmNoneSelected
        return Button {
            darkroom.selectFilmStockNone()
        } label: {
            FilmIndexCard(
                spec: .none,
                isSelected: isSelected,
                width: cardWidth,
                height: cardHeight
            )
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Film None, clean neutral output")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func scrollToSelected(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = darkroom.selectedFilmStockId.isEmpty ? CameraNoneSelection.id : darkroom.selectedFilmStockId
        let isValid = activeID == CameraNoneSelection.id || darkroom.filmCatalog.contains(where: { $0.id == activeID })
        GalleryDeckScroll.scrollToSelected(
            reader,
            activeID: activeID,
            isValid: isValid,
            animated: animated,
            reduceMotion: reduceMotion
        )
    }

    // MARK: - Sub-tab content

    @ViewBuilder
    private var subTabContent: some View {
        switch subTab {
        case .stock:
            stockSummary
        case .grain:
            grainControl
        case .halation:
            halationControl
        case .lights:
            lightsControl
        }
    }

    private var stockSummary: some View {
        let stock = darkroom.selectedFilmStock
        let style = FilmCanisterStyle.style(for: stock)
        return HStack(spacing: ThemeTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stock?.displayName ?? "No stock selected")
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text("\(stock?.resolvedShortCode ?? "—") · \(style.processBadge) · \(style.isoLabel)")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 4)
            if darkroom.filmLabHasCustomTiming {
                Button {
                    darkroom.resetFilmLab()
                } label: {
                    Text("RESET LAB")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.signalAmber)
                        .padding(.horizontal, ThemeTokens.Spacing.sm)
                        .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                        .background(ThemeTokens.tactileKey, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Reset Film Lab to stock automatic")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }

    private var grainControl: some View {
        VStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("GRAIN")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                Spacer(minLength: 4)
                Text(scaleReadout(darkroom.grainScale))
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .contentTransition(.numericText())
                Toggle("Physical film grain", isOn: $darkroom.grainEnabled)
                    .labelsHidden()
                    .tint(ThemeTokens.signalAmber)
                    .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Physical film grain")
                    .accessibilityValue(darkroom.grainEnabled ? "On" : "Off")
            }
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            effectRuler(
                title: "Grain scale",
                hint: "Swipe left or right to scale physical film grain from zero to twice the stock profile.",
                value: darkroom.grainScale,
                scale: .filmEffectScale,
                onChange: { darkroom.grainScale = $0 }
            )
        }
    }

    private var halationControl: some View {
        VStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("HALATION")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                Spacer(minLength: 4)
                Text(scaleReadout(darkroom.halationScale))
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .contentTransition(.numericText())
            }
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            effectRuler(
                title: "Halation scale",
                hint: "Swipe left or right to scale red halation from zero to twice the stock profile.",
                value: darkroom.halationScale,
                scale: .filmEffectScale,
                onChange: { darkroom.halationScale = $0 }
            )
        }
    }

    private func effectRuler(
        title: String,
        hint: String,
        value: Double,
        scale: ParameterScale,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        PrecisionRulerScrubber(
            scale: scale,
            stepIndex: scale.index(nearestTo: value),
            title: title,
            hint: hint,
            onStepChange: { index in
                let next = scale.values[index]
                if abs(value - next) > 1e-6 {
                    onChange(next)
                    darkroom.haptics.play(.manualTick)
                }
            }
        )
    }

    // MARK: - Printer lights

    private var lightsControl: some View {
        let channel = activeLightChannel
        let value = lightValue(for: channel)
        return VStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.xs) {
                GalleryTogglePill(
                    title: darkroom.printerLightsAreManual ? "MAN" : "AUTO",
                    isActive: darkroom.printerLightsAreManual
                ) {
                    darkroom.printerLightsAreManual.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                .accessibilityLabel("Manual printer lights")
                .accessibilityValue(darkroom.printerLightsAreManual ? "On" : "Automatic")
                Spacer(minLength: 4)
                ForEach(LightChannel.allCases) { item in
                    lightChannelButton(item)
                }
            }
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            PrecisionRulerScrubber(
                scale: .printerLight,
                stepIndex: ParameterScale.printerLight.index(nearestTo: value),
                title: "\(channel.rawValue) printer light",
                hint: "Turn on manual printer lights, then swipe left or right to trim the \(channel.rawValue) channel from 0 to 50.",
                onStepChange: { index in
                    let next = ParameterScale.printerLight.values[index]
                    if abs(lightValue(for: channel) - next) > 1e-6 {
                        setLightValue(next, for: channel)
                        darkroom.haptics.play(.manualTick)
                    }
                }
            )
            .disabled(!darkroom.printerLightsAreManual)
            .opacity(darkroom.printerLightsAreManual ? 1 : 0.4)
        }
    }

    private func lightChannelButton(_ channel: LightChannel) -> some View {
        let isSelected = channel == activeLightChannel
        let value = Int(lightValue(for: channel).rounded())
        return Button {
            activeLightChannel = channel
            darkroom.haptics.play(.manualTick)
        } label: {
            Text("\(channel.rawValue) \(value)")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(channelTint(channel, isSelected: isSelected))
                .lineLimit(1)
                .padding(.horizontal, ThemeTokens.Spacing.sm)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(isSelected ? ThemeTokens.tactileKey : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(channel.rawValue) printer light channel, value \(value)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func channelTint(_ channel: LightChannel, isSelected: Bool) -> Color {
        guard isSelected else { return ThemeTokens.graphite }
        return darkroom.printerLightsAreManual ? ThemeTokens.signalAmber : ThemeTokens.boneWhite
    }

    private func lightValue(for channel: LightChannel) -> Double {
        switch channel {
        case .red: return darkroom.printerLightRed
        case .green: return darkroom.printerLightGreen
        case .blue: return darkroom.printerLightBlue
        }
    }

    private func setLightValue(_ value: Double, for channel: LightChannel) {
        switch channel {
        case .red: darkroom.printerLightRed = value
        case .green: darkroom.printerLightGreen = value
        case .blue: darkroom.printerLightBlue = value
        }
    }

    private func scaleReadout(_ value: Double) -> String {
        "×" + value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
    }
}
