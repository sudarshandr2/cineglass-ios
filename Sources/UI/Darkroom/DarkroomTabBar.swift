import SwiftUI

/// Three-way Lens / Film Lab / Recipes tab selector for the Darkroom bottom deck.
/// Selected tab is Tungsten Amber with Obsidian text (9.8:1); each segment is ≥ 44 pt tall.
struct DarkroomTabBar: View {
    @Binding var selection: DarkroomTab
    let hasCustomFilmLab: Bool

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            ForEach(DarkroomTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(3)
        .background(ThemeTokens.subtleFill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    private func tabButton(_ tab: DarkroomTab) -> some View {
        let isSelected = selection == tab
        return Button {
            selection = tab
            if !isSelected {
                HapticsEngine.shared.play(.manualTick)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: tab.systemImage)
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text(tab.title.uppercased())
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if tab == .filmLab, hasCustomFilmLab {
                    Circle()
                        .fill(isSelected ? ThemeTokens.obsidian : ThemeTokens.tungstenAmber)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background {
                if isSelected {
                    Capsule().fill(ThemeTokens.tungstenAmber)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(tab.title) tab")
        .accessibilityValue(tab == .filmLab && hasCustomFilmLab ? "Selected, custom timing" : (isSelected ? "Selected" : ""))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
