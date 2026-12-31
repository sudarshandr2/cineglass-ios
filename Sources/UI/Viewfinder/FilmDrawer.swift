import SwiftUI

/// Bottom matte Film Strip drawer opened by the FILM tile: `None` strictly first, followed by
/// Rams industrial film index cards (74 × 92 pt `tactileKey` cards with a 4 pt signature color-key
/// bar across the top, bold tabular stock code, and quiet subtitle — generous padding so text never
/// touches borders). Active card gets a clean 1.5 pt `signalAmber` border. `Film Studio` opens the
/// full-screen catalog / Film Lab sheet.
struct FilmDrawer: View {
    let appState: AppState
    let onOpenFilmStudio: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cardWidth: CGFloat = 74
    private let cardHeight: CGFloat = 92

    private var stocks: [FilmStockProfile] { appState.filmCatalog }

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
            DrawerHeaderView(
                title: "FILM",
                trailingTitle: "Film Studio",
                trailingAccessibilityLabel: "Open Film Studio",
                onTrailing: onOpenFilmStudio,
                closeLabel: "Close film stock drawer",
                onClose: { appState.dismissFilmStrip() }
            )
            if stocks.isEmpty {
                Text("NO FILM STOCKS")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                strip
            }
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ThemeTokens.recessedWell,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.drawer, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Film stock drawer")
    }

    // MARK: - Strip

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    noneCard
                        .id(CameraNoneSelection.id)
                    ForEach(stocks) { stock in
                        filmCard(stock)
                            .id(stock.id)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onAppear {
                scrollToActive(reader, animated: false)
            }
            .onChange(of: appState.selectedFilmStockProfile?.id ?? CameraNoneSelection.id) { _, _ in
                scrollToActive(reader, animated: true)
            }
        }
    }
    // MARK: - Card views

    private var noneCard: some View {
        let isSelected = appState.selectedFilmStockProfile == nil
        return Button {
            appState.selectFilmStockNone()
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

    private func filmCard(_ stock: FilmStockProfile) -> some View {
        let spec = FilmStockCardSpec.spec(for: stock)
        let isSelected = stock.id == appState.selectedFilmStockProfile?.id
        return Button {
            appState.selectFilmStock(id: stock.id)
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

    private func scrollToActive(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = appState.selectedFilmStockProfile?.id ?? CameraNoneSelection.id
        guard activeID == CameraNoneSelection.id || stocks.contains(where: { $0.id == activeID }) else { return }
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
}

