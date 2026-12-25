import SwiftUI

/// Darkroom bottom editing deck: Lens / Film Lab / Recipes tab bar above the active tab's panel
/// inside a bounded, scrollable card so Dynamic Type accessibility sizes never overflow.
struct DarkroomBottomPanel: View {
    @Bindable var darkroom: DarkroomState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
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
                .padding(.bottom, ThemeTokens.Spacing.xs)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: panelMaxHeight)
            .scrollDismissesKeyboard(.interactively)
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.top, ThemeTokens.Spacing.sm)
        .padding(.bottom, ThemeTokens.Spacing.xs)
        .background {
            ThemeTokens.obsidianElevated
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(ThemeTokens.hairline)
                        .frame(height: 1)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var panelMaxHeight: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 340 : 300
    }
}
