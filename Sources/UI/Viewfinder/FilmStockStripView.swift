import SwiftUI

/// Compact horizontal `ScrollViewReader` strip of all 23 vector Film Canisters (Stage 9B-Fix-1C).
///
/// Toggled by the top Film Stock pill and docked cleanly beneath the top deck so the live view
/// stays open and unobstructed while swiping and previewing real-time 3D LUT film looks. Tapping
/// any canister selects the stock immediately (live LUT re-bakes) and auto-centers it under the
/// stationary Tungsten Amber highlight. Auto-dismisses when any other overlay opens.
struct FilmStockStripView: View {
    let appState: AppState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cellWidth: CGFloat = 64
    private let cellHeight: CGFloat = 78

    private var stocks: [FilmStockProfile] { appState.filmCatalog }

    var body: some View {
        Group {
            if stocks.isEmpty {
                Text("NO FILM STOCKS")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                strip
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassCard(cornerRadius: ThemeTokens.Radius.glassCard, tone: .floating)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Film stock strip")
    }

    // MARK: - Strip

    private var strip: some View {
        GeometryReader { proxy in
            let sideInset = max((proxy.size.width - cellWidth) / 2, 0)
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("film-strip-leading")
                        noneFilmCell
                            .id(CameraNoneSelection.id)
                        ForEach(stocks) { stock in
                            canisterCell(stock)
                                .id(stock.id)
                        }
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("film-strip-trailing")
                    }
                    .frame(height: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .center) {
                    RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                        .strokeBorder(ThemeTokens.tungstenAmber.opacity(0.95), lineWidth: 1.5)
                        .frame(width: cellWidth + 4, height: min(cellHeight, proxy.size.height) + 2)
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.36), radius: 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onAppear {
                    scrollToActive(reader, animated: false)
                }
                .onChange(of: appState.selectedFilmStockProfile?.id ?? CameraNoneSelection.id) { _, _ in
                    scrollToActive(reader, animated: true)
                }
            }
        }
    }

    /// Explicit `Film: None` bypass cell — disables film LUT / emulsion / grain / halation.
    private var noneFilmCell: some View {
        let isSelected = appState.selectedFilmStockProfile == nil
        return Button {
            appState.selectFilmStockNone()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "circle.slash")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .frame(height: 44)
                Text(CameraNoneSelection.displayName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
            }
            .frame(width: cellWidth, height: cellHeight)
            .background(
                Color.white.opacity(isSelected ? 0.10 : 0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Film None, clean neutral output")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func canisterCell(_ stock: FilmStockProfile) -> some View {
        let style = FilmCanisterStyle.style(for: stock)
        let isSelected = style.stockID == appState.selectedFilmStockProfile?.id
        return Button {
            appState.selectFilmStock(id: stock.id)
        } label: {
            VStack(spacing: 2) {
                FilmCanisterIcon(style: style, size: 44, mode: .compact)
                Text(stock.resolvedShortCode)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
            }
            .frame(width: cellWidth, height: cellHeight)
            .background(
                Color.white.opacity(isSelected ? 0.10 : 0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(stock.displayName)
        .accessibilityValue(
            "\(style.isoLabel), \(style.processBadge). \(isSelected ? "Selected" : "Not selected")"
        )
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
