import SwiftUI

/// Three-way Lens / Film Lab / Recipes glass segmented control for the Darkroom dock. The
/// selected segment is a glowing Tungsten Amber capsule with Obsidian text (9.8:1); every segment
/// is at least 44 pt tall.
struct DarkroomTabBar: View {
    @Binding var selection: DarkroomTab
    let hasCustomFilmLab: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DarkroomTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private func tabButton(_ tab: DarkroomTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard !isSelected else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.12)) {
                selection = tab
            }
            HapticsEngine.shared.play(.manualTick)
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
                    Capsule()
                        .fill(ThemeTokens.tungstenAmber)
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.35), radius: 6, y: 2)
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
