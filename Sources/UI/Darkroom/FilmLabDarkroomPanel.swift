import SwiftUI

/// Darkroom `FILM` tab (Stage 9B-Fix-1C): horizontal swipeable 23-stock `FilmCanisterIcon` cards
/// with a compact horizontal sub-tab bar underneath (`STOCK · GRAIN · HALATION · LIGHTS · RESET`)
/// and a crisp amber active-underline indicator. Every slider binds directly to existing
/// `DarkroomState` Film Lab parameters — zero dead controls.
struct FilmLabDarkroomPanel: View {
    enum SubTab: String, CaseIterable, Identifiable {
        case stock
        case grain
        case halation
        case lights
        case reset

        var id: String { rawValue }

        var title: String {
            switch self {
            case .stock: "STOCK"
            case .grain: "GRAIN"
            case .halation: "HALATION"
            case .lights: "LIGHTS"
            case .reset: "RESET"
            }
        }
    }

    @Bindable var darkroom: DarkroomState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var subTab: SubTab = .stock

    private let cellWidth: CGFloat = 62
    private let cardHeight: CGFloat = 76

    private static let redTint = Color(red: 1.0, green: 0.44, blue: 0.40)
    private static let greenTint = Color(red: 0.48, green: 0.86, blue: 0.56)
    private static let blueTint = Color(red: 0.48, green: 0.70, blue: 1.0)

    var body: some View {
        VStack(spacing: 4) {
            stockStrip
            subTabBar
            subTabContent
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    // MARK: - Horizontal 23-stock canister strip

    @ViewBuilder
    private var stockStrip: some View {
        if darkroom.filmCatalog.isEmpty {
            Text("No film stocks bundled.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .leading)
        } else {
            GeometryReader { proxy in
                let sideInset = max((proxy.size.width - cellWidth) / 2, 0)
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            Color.clear
                                .frame(width: sideInset, height: 1)
                                .id("film-lab-strip-leading")
                            noneFilmCard
                                .id(CameraNoneSelection.id)
                            ForEach(darkroom.filmCatalog) { stock in
                                stockCard(stock)
                                    .id(stock.id)
                            }
                            Color.clear
                                .frame(width: sideInset, height: 1)
                                .id("film-lab-strip-trailing")
                        }
                        .frame(height: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onAppear {
                        scrollToSelected(reader, animated: false)
                    }
                    .onChange(of: darkroom.selectedFilmStockId) { _, _ in
                        scrollToSelected(reader, animated: true)
                    }
                }
            }
            .frame(height: cardHeight)
        }
    }

    private func stockCard(_ stock: FilmStockProfile) -> some View {
        let style = FilmCanisterStyle.style(for: stock)
        let isSelected = stock.id == darkroom.selectedFilmStockId
        return Button {
            darkroom.selectFilmStock(id: stock.id)
        } label: {
            VStack(spacing: 1) {
                FilmCanisterIcon(style: style, size: 42, mode: .compact)
                Text(stock.resolvedShortCode)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
            .frame(width: cellWidth, height: cardHeight)
            .background(
                isSelected ? Color.white.opacity(0.10) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.12),
                        lineWidth: isSelected ? 1.5 : 1
                    )
                    .shadow(color: isSelected ? ThemeTokens.tungstenAmber.opacity(0.35) : .clear, radius: 5)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(stock.displayName)
        .accessibilityValue("\(style.isoLabel), \(style.processBadge). \(isSelected ? "Selected" : "Not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Explicit `Film: None` in Darkroom — clean neutral output (no LUT/emulsion/grain/halation).
    private var noneFilmCard: some View {
        let isSelected = darkroom.isFilmNoneSelected
        return Button {
            darkroom.selectFilmStockNone()
        } label: {
            VStack(spacing: 1) {
                Image(systemName: "circle.slash")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(height: 42)
                Text(CameraNoneSelection.displayName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            }
            .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
            .frame(width: cellWidth, height: cardHeight)
            .background(
                isSelected ? Color.white.opacity(0.10) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.12),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Film None, clean neutral output")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func scrollToSelected(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = darkroom.selectedFilmStockId.isEmpty ? CameraNoneSelection.id : darkroom.selectedFilmStockId
        guard activeID == CameraNoneSelection.id || darkroom.filmCatalog.contains(where: { $0.id == activeID }) else { return }
        if animated {
            withAnimation(
                reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.08)
            ) {
                reader.scrollTo(activeID, anchor: .center)
            }
        } else {
            reader.scrollTo(activeID, anchor: .center)
        }
    }

    // MARK: - Compact sub-tab bar with amber underline

    private var subTabBar: some View {
        HStack(spacing: 0) {
            ForEach(SubTab.allCases) { tab in
                let isActive = subTab == tab
                Button {
                    guard !isActive else { return }
                    subTab = tab
                    darkroom.haptics.play(.manualTick)
                } label: {
                    VStack(spacing: 3) {
                        Spacer(minLength: 0)
                        Text(tab.title)
                            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                            .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.78))
                            .lineLimit(1)
                            .minimumScaleFactor(0.62)
                        Capsule()
                            .fill(isActive ? ThemeTokens.tungstenAmber : Color.clear)
                            .frame(height: 2)
                            .shadow(color: isActive ? ThemeTokens.tungstenAmber.opacity(0.5) : .clear, radius: 3)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("\(tab.title.lowercased()) film controls")
                .accessibilityAddTraits(isActive ? [.isSelected] : [])
            }
        }
    }

    // MARK: - Sub-tab content (single compact row)

    @ViewBuilder
    private var subTabContent: some View {
        switch subTab {
        case .stock:
            stockSummary
        case .grain:
            grainRow
        case .halation:
            halationRow
        case .lights:
            lightsRow
        case .reset:
            ScrubberResetButton(
                title: "RESET FILM LAB TO STOCK AUTOMATIC",
                isEnabled: darkroom.filmLabHasCustomTiming
            ) {
                darkroom.resetFilmLab()
            }
        }
    }

    private var stockSummary: some View {
        let stock = darkroom.selectedFilmStock
        let style = FilmCanisterStyle.style(for: stock)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(stock?.displayName ?? "No stock selected")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text("\(stock?.resolvedShortCode ?? "—") · \(style.processBadge) · \(style.isoLabel)")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text("SWIPE · TAP")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.secondaryInk)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private var grainRow: some View {
        HStack(spacing: 8) {
            effectLabel("GRAIN")
            Slider(value: $darkroom.grainScale, in: FilmLabSettings.effectScaleRange, step: 0.05)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: 44)
                .accessibilityLabel("Grain scale")
                .accessibilityValue(scaleReadout(darkroom.grainScale))
            Text(scaleReadout(darkroom.grainScale))
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(minWidth: 38, alignment: .trailing)
                .accessibilityHidden(true)
            Toggle("Physical film grain", isOn: $darkroom.grainEnabled)
                .labelsHidden()
                .tint(ThemeTokens.tungstenAmber)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("Physical film grain")
                .accessibilityValue(darkroom.grainEnabled ? "On" : "Off")
        }
    }

    private var halationRow: some View {
        HStack(spacing: 8) {
            effectLabel("HALATION")
            Slider(value: $darkroom.halationScale, in: FilmLabSettings.effectScaleRange, step: 0.05)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: 44)
                .accessibilityLabel("Halation scale")
                .accessibilityValue(scaleReadout(darkroom.halationScale))
            Text(scaleReadout(darkroom.halationScale))
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(minWidth: 38, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }

    private var lightsRow: some View {
        HStack(spacing: 6) {
            Button {
                darkroom.printerLightsAreManual.toggle()
                darkroom.haptics.play(.manualTick)
            } label: {
                Text(darkroom.printerLightsAreManual ? "MAN" : "AUTO")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(darkroom.printerLightsAreManual ? ThemeTokens.obsidian : ThemeTokens.tungstenAmber)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(
                        darkroom.printerLightsAreManual
                            ? AnyShapeStyle(ThemeTokens.tungstenAmber)
                            : AnyShapeStyle(Color.white.opacity(0.08)),
                        in: Capsule()
                    )
                    .overlay {
                        Capsule().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.8), lineWidth: 1)
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Manual printer lights")
            .accessibilityValue(darkroom.printerLightsAreManual ? "On" : "Automatic")

            lightChannel("R", value: $darkroom.printerLightRed, tint: Self.redTint)
            lightChannel("G", value: $darkroom.printerLightGreen, tint: Self.greenTint)
            lightChannel("B", value: $darkroom.printerLightBlue, tint: Self.blueTint)
        }
    }

    private func lightChannel(
        _ label: String,
        value: Binding<Double>,
        tint: Color
    ) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Slider(value: value, in: FilmLabSettings.printerLightRange, step: 1)
                .tint(tint)
                .frame(minHeight: 44)
                .disabled(!darkroom.printerLightsAreManual)
                .opacity(darkroom.printerLightsAreManual ? 1 : 0.4)
                .accessibilityLabel("\(label) printer light")
                .accessibilityValue(
                    darkroom.printerLightsAreManual
                        ? "\(Int(value.wrappedValue.rounded()))"
                        : "Automatic"
                )
            Text("\(Int(value.wrappedValue.rounded()))")
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(
                    darkroom.printerLightsAreManual
                        ? ThemeTokens.opticalWhite
                        : ThemeTokens.opticalWhite.opacity(0.6)
                )
                .frame(width: 16, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private func effectLabel(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .frame(width: 58, alignment: .leading)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .accessibilityHidden(true)
    }

    private func scaleReadout(_ value: Double) -> String {
        "×" + value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
    }
}
