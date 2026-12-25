import SwiftUI

/// Sleek bottom refractive-glass editing dock: Lens / Film Lab / Recipes tab bar above the active
/// tab's panel. The dock is a floating Liquid Glass card with a bounded, scrollable content area
/// so Dynamic Type accessibility sizes never overflow and the photo canvas keeps ~65% of height.
struct DarkroomBottomPanel: View {
    @Bindable var darkroom: DarkroomState

    var body: some View {
        VStack(spacing: 8) {
            DarkroomTabBar(
                selection: $darkroom.activeTab,
                hasCustomFilmLab: darkroom.filmLabHasCustomTiming
            )

            ScrollView {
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
                .padding(.bottom, 6)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cineGlassDeck()
    }
}
