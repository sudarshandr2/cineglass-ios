import SwiftUI

/// FILM instrument tile: 3-segment signature color-key bar + `500T · 2383` (or `None`) opening the
/// bottom Film Strip drawer. The amber dot marks an active film stock; the amber border marks the
/// open drawer.
struct FilmTileButton: View {
    let appState: AppState

    var body: some View {
        let stock = appState.selectedFilmStockProfile
        let spec = stock.map { FilmStockCardSpec.spec(for: $0) } ?? .none
        InstrumentTile(
            title: "FILM",
            value: spec.tileValue,
            colorKeyHexes: spec.tileKeyHexes,
            isActive: stock != nil,
            isPresented: appState.isFilmStripPresented,
            accessibilityLabel: "Film",
            accessibilityValue: stock.map { "\($0.displayName), \(spec.subtitle)" } ?? "None, clean neutral output",
            accessibilityHint: "Opens the film stock drawer.",
            action: { appState.toggleFilmStrip() }
        )
    }
}
