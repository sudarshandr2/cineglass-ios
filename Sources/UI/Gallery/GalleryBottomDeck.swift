import SwiftUI

/// Integrated bottom settings deck for Gallery Photo Mode: clean typographic tabs on `chassis`
/// over a calm `recessedWell` panel with zero outer stroke. The panel body scrolls vertically
/// when content exceeds the available height (landscape / accessibility text sizes) so nothing
/// is ever clipped.
struct GalleryBottomDeck: View {
    @Bindable var darkroom: DarkroomState

    var body: some View {
        VStack(spacing: 0) {
            GalleryDeckTabBar(selection: $darkroom.activeTab)
            panelContent
                .padding(.horizontal, ThemeTokens.Layout.screenPadding)
                .padding(.top, ThemeTokens.Spacing.xs)
                .padding(.bottom, ThemeTokens.Spacing.sm)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(
                    UnevenRoundedRectangle(
                        topLeadingRadius: ThemeTokens.Radius.drawer,
                        bottomLeadingRadius: 0,
                        bottomTrailingRadius: 0,
                        topTrailingRadius: ThemeTokens.Radius.drawer,
                        style: .continuous
                    )
                    .fill(ThemeTokens.recessedWell)
                )
        }
        .background(ThemeTokens.chassis)
    }

    private var panelContent: some View {
        ScrollView(.vertical, showsIndicators: false) {
            activePanel
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private var activePanel: some View {
        switch darkroom.activeTab {
        case .looks:
            PresetsPanel(darkroom: darkroom)
        case .film:
            FilmLabDarkroomPanel(darkroom: darkroom)
        case .lens:
            LensEditorPanel(darkroom: darkroom)
        case .depth:
            DepthDeckPanel(darkroom: darkroom)
        case .tone:
            ToneDeckPanel(darkroom: darkroom)
        }
    }
}
