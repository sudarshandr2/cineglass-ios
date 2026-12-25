import SwiftUI

/// Sleek bottom refractive-glass editing dock: Lens / Film Lab / Recipes tab bar above the active
/// tab's panel. The dock is a floating Liquid Glass card with a bounded, smoothly scrollable
/// content area (`ScrollView(.vertical)`, hidden indicators, 20 pt bottom padding and a subtle
/// bottom fade) so Dynamic Type accessibility sizes never overflow, scrolled controls like
/// `NEGATIVE EXPOSURE` are never sliced hard at the card edge, and the photo canvas keeps the
/// majority of the height.
struct DarkroomBottomPanel: View {
    @Bindable var darkroom: DarkroomState

    var body: some View {
        VStack(spacing: 8) {
            DarkroomTabBar(
                selection: $darkroom.activeTab,
                hasCustomFilmLab: darkroom.filmLabHasCustomTiming
            )

            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: false) {
                    Group {
                        switch darkroom.activeTab {
                        case .lens:
                            LensEditorPanel(darkroom: darkroom)
                        case .filmLab:
                            FilmLabSheet(darkroom: darkroom)
                        case .recipes:
                            RecipesPanel(darkroom: darkroom)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    // Generous scroll runway so the last toggle / reset row clears the fade.
                    .padding(.bottom, 20)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollBounceBehavior(.basedOnSize)

                // Subtle bottom fade indicator: softens the scroll edge instead of a hard cut.
                LinearGradient(
                    colors: [Color.black.opacity(0.0), Color.black.opacity(0.34)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cineGlassDeck()
    }
}
