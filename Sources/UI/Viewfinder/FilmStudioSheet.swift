import SwiftUI

/// Single full-screen Film Studio sheet (Stage 9B-Fix-1C), triggered ONLY by the bottom-right
/// Film Reel button. Replaces the two overlapping mid-screen Film Stock / Film Lab popovers.
///
/// * **Film Catalog (23)** — search bar, brand/process filter pills (`All`, `Kodak`, `Fujifilm`,
///   `Cinema`, `Slide E-6`, `B&W`), `For This Light` EV recommendations, and all 23 `.detail`
///   `FilmCanisterIcon` cards.
/// * **Film Lab** — Printer Lights R/G/B sliders, Halation multiplier, Grain multiplier, Physical
///   Grain toggle, and Reset to Stock Automatic.
struct FilmStudioSheet: View {
    enum Segment: String, CaseIterable, Identifiable {
        case catalog
        case filmLab

        var id: String { rawValue }

        var title: String {
            switch self {
            case .catalog: "Film Catalog (23)"
            case .filmLab: "Film Lab"
            }
        }
    }

    @Bindable var appState: AppState

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var segment: Segment = .catalog
    @State private var query = ""
    @State private var facet: FilmStockFacet = .all

    private let cardColumns = [
        GridItem(.adaptive(minimum: 156), spacing: 10)
    ]

    private static let redTint = Color(red: 1.0, green: 0.44, blue: 0.40)
    private static let greenTint = Color(red: 0.48, green: 0.86, blue: 0.56)
    private static let blueTint = Color(red: 0.48, green: 0.70, blue: 1.0)

    var body: some View {
        ZStack {
            ThemeTokens.obsidian.ignoresSafeArea()

            VStack(spacing: 10) {
                header
                segmentControl

                Group {
                    switch segment {
                    case .catalog:
                        catalogContent
                    case .filmLab:
                        filmLabContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("FILM STUDIO")
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Text(appState.selectedFilmStockDisplayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 4)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: 44, height: 44)
                    .background(Color.white.opacity(0.09), in: Circle())
                    .overlay {
                        Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close Film Studio")
        }
    }

    // MARK: - Segmented switch

    private var segmentControl: some View {
        HStack(spacing: 2) {
            ForEach(Segment.allCases) { item in
                segmentButton(item)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private func segmentButton(_ item: Segment) -> some View {
        let isSelected = segment == item
        return Button {
            guard !isSelected else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.26, bounce: 0.12)) {
                segment = item
            }
            HapticsEngine.shared.play(.manualTick)
        } label: {
            Text(item.title.uppercased())
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(ThemeTokens.tungstenAmber)
                            .shadow(color: ThemeTokens.tungstenAmber.opacity(0.32), radius: 6, y: 2)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Film Catalog

    private var catalogContent: some View {
        VStack(spacing: 8) {
            searchField
            facetRow
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if trimmedQuery.isEmpty, facet == .all {
                        recommendationsSection
                    }
                    noneFilmRow
                    Text("ALL \(appState.filmCatalog.count) STOCKS")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                        .accessibilityAddTraits(.isHeader)
                    let hits = appState.searchFilmStocks(query: query, facet: facet)
                    if hits.isEmpty {
                        Text("No stocks match “\(query)”. Try “portra”, “800t”, “slide” or “tri-x”.")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                            .padding(.vertical, 12)
                    } else {
                        LazyVGrid(columns: cardColumns, spacing: 10) {
                            ForEach(hits, id: \.profile.id) { hit in
                                detailCard(hit.profile, note: nil)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Explicit `Film: None` option — clean neutral output with no LUT, emulsion, grain or halation.
    private var noneFilmRow: some View {
        let isSelected = appState.selectedFilmStockProfile == nil
        return Button {
            appState.selectFilmStockNone()
            appState.haptics.play(.manualTick)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "circle.slash")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(CameraNoneSelection.displayName) — clean neutral")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("No film stock LUT, emulsion, grain or halation")
                        .font(.caption2)
                        .opacity(0.82)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                    .strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Film None, clean neutral output")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)
            TextField("Search stock, code, ISO or look", text: $query)
                .font(.footnote.weight(.medium))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .frame(minHeight: 44)
                .accessibilityLabel("Search film stocks")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(ThemeTokens.secondaryInk)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear film stock search")
            }
        }
        .padding(.horizontal, 12)
        .background(
            Color.white.opacity(0.07),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
    }

    private var facetRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(FilmStockFacet.allCases) { item in
                    let isSelected = facet == item
                    Button {
                        facet = item
                        appState.haptics.play(.manualTick)
                    } label: {
                        Text(item.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(
                                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule().strokeBorder(
                                    isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                                    lineWidth: 1
                                )
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(CineGlassPressStyle())
                    .accessibilityLabel("\(item.title) films")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
        }
        .frame(height: 44)
    }

    @ViewBuilder
    private var recommendationsSection: some View {
        let recommendations = appState.recommendedFilmStocks
        if !recommendations.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("FOR THIS LIGHT · EV \(Int(appState.telemetry.ev100.rounded()))")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(recommendations, id: \.profile.id) { recommendation in
                            recommendationCard(recommendation)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func recommendationCard(_ recommendation: FilmStockRecommendation) -> some View {
        let profile = recommendation.profile
        let isSelected = appState.selectedFilmStockProfile?.id == profile.id
        return Button {
            appState.selectFilmStock(id: profile.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                FilmCanisterIcon(
                    style: FilmCanisterStyle.style(for: profile),
                    size: 62,
                    mode: .detail
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.displayName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.75)
                    Text(recommendation.reason)
                        .font(.caption2)
                        .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.82))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(10)
            .frame(width: 236, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Recommended \(profile.displayName)")
        .accessibilityValue("\(recommendation.reason). \(isSelected ? "Selected" : "Not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func detailCard(_ profile: FilmStockProfile, note: String?) -> some View {
        let style = FilmCanisterStyle.style(for: profile)
        let isSelected = appState.selectedFilmStockProfile?.id == profile.id
        let meta = "\(profile.resolvedShortCode) · \(style.isoLabel) · \(style.processBadge)"
        return Button {
            appState.selectFilmStock(id: profile.id)
            appState.haptics.play(.manualTick)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    FilmCanisterIcon(style: style, size: 78, mode: .detail)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(ThemeTokens.obsidian)
                            .accessibilityHidden(true)
                    }
                }
                Text(profile.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.75)
                Text(note ?? meta)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(note == nil ? 1 : 2)
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.75)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 152, alignment: .topLeading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(profile.displayName)
        .accessibilityValue("\(meta)\(note.map { ". \($0)" } ?? ""). \(isSelected ? "Selected" : "Not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Film Lab

    private var filmLabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                printerLightsCard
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
                Toggle(isOn: $appState.grainEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Physical film grain")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ThemeTokens.opticalWhite)
                        Text("Negative-density √D clumped grain (Film V2 Step 9)")
                            .font(.caption2)
                            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.8))
                    }
                }
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: 48)
                .accessibilityLabel("Physical film grain")
                .accessibilityValue(appState.grainEnabled ? "On" : "Off")

                ScrubberResetButton(
                    title: "Reset Film Lab to Stock Automatic",
                    isEnabled: appState.filmLab.isCustomized
                ) {
                    appState.resetFilmLab()
                }
                .padding(.top, 2)
            }
            .padding(12)
            .background(
                Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
    }

    private var printerLightsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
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
                        .padding(.horizontal, 8)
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
}
