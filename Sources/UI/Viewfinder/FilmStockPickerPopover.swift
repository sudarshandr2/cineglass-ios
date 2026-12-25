import SwiftUI

/// Floating refractive-glass Film Stock selector opened from the top-center film stock pill.
///
/// Stage 9B: searches the complete 23-stock calibrated catalog with the weighted smart engine
/// (exact code/prefix > Damerau-Levenshtein typo tolerance > semantic tags / brand / process /
/// ISO), facet chips (All / Kodak / Fujifilm / Cinema / Slide E-6 / B&W) and scene-aware
/// recommendations for the live `(EV100, Kelvin)` scene. Tapping a row selects it and dismisses
/// the popover.
struct FilmStockPickerPopover: View {
    let appState: AppState
    let maxHeight: CGFloat

    @State private var query = ""
    @State private var facet: FilmStockFacet = .all

    var body: some View {
        let scrollHeight = min(300, max(maxHeight - 150, 130))
        VStack(alignment: .leading, spacing: 9) {
            GlassPanelHeader(
                title: "Film Stock · 23",
                subtitle: appState.selectedFilmStockProfile?.displayName ?? appState.selectedFilmStock.displayName,
                onClose: { appState.dismissPanel() }
            )
            searchField
            facetRow
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 7) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, facet == .all {
                        recommendationsSection
                    }
                    let hits = appState.searchFilmStocks(query: query, facet: facet)
                    if hits.isEmpty {
                        Text("No stocks match “\(query)”. Try “portra”, “800t”, “slide” or “tri-x”.")
                            .font(.caption)
                            .foregroundStyle(ThemeTokens.secondaryInk)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(hits, id: \.profile.id) { hit in
                            stockRow(hit.profile, score: hit.score)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: scrollHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    // MARK: - Search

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
                            .padding(.horizontal, 11)
                            .frame(minHeight: 44)
                            .background(
                                isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.07),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule().strokeBorder(
                                    isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                                    lineWidth: 1
                                )
                            }
                    }
                    .buttonStyle(CineGlassPressStyle())
                    .accessibilityLabel("\(item.title) films")
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
        }
        .frame(height: 44)
    }

    // MARK: - Recommendations

    @ViewBuilder
    private var recommendationsSection: some View {
        let recommendations = appState.recommendedFilmStocks
        if !recommendations.isEmpty {
            Text("FOR THIS LIGHT · EV \(Int(appState.telemetry.ev100.rounded()))")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .padding(.top, 2)
            ForEach(recommendations, id: \.profile.id) { recommendation in
                stockRow(recommendation.profile, score: nil, note: recommendation.reason, showsStar: true)
            }
            Text("ALL 23 STOCKS")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.secondaryInk)
                .padding(.top, 4)
        }
    }

    // MARK: - Rows

    private func stockRow(
        _ profile: FilmStockProfile,
        score: Int?,
        note: String? = nil,
        showsStar: Bool = false
    ) -> some View {
        let isSelected = appState.selectedFilmStockProfile?.id == profile.id
        let metaLine = "\(profile.resolvedShortCode) · ISO \(Int(profile.resolvedISO.rounded())) · \(profile.resolvedProcessType.displayName)"
        return Button {
            appState.selectFilmStock(id: profile.id)
        } label: {
            HStack(spacing: 10) {
                FilmCanisterIcon(size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        if showsStar {
                            Image(systemName: "sparkles")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.tungstenAmber)
                                .accessibilityHidden(true)
                        }
                        Text(profile.displayName)
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }
                    Text(note ?? metaLine)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .opacity(0.84)
                        .lineLimit(note == nil ? 1 : 2)
                }
                Spacer(minLength: 4)
                if let score, score > 0 {
                    Text("\(score)")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .opacity(0.75)
                        .accessibilityHidden(true)
                }
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(
                isSelected
                    ? AnyShapeStyle(ThemeTokens.tungstenAmber)
                    : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(profile.displayName)
        .accessibilityValue("\(metaLine)\(note.map { ". \($0)" } ?? ""). \(isSelected ? "Selected" : "Not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
