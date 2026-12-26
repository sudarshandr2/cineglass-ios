import SwiftUI

/// Horizontal scrolling seven-way Darkroom dock tab row:
/// `PRESETS · FILM · LENS · BLUR · CHROMA · SWIRL · SHAPE`.
///
/// The active tab is a clean glowing Tungsten Amber pill with Obsidian text (9.8:1); inactive
/// tabs are crisp glass pills on the dark dock. Every tab is at least 44 pt tall, and the row
/// auto-centers the active tab in the horizontal scroll view.
struct DarkroomTabBar: View {
    @Binding var selection: DarkroomTab
    let hasCustomFilmLab: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(DarkroomTab.allCases) { tab in
                        tabButton(tab)
                            .id(tab.id)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 1)
            }
            .onAppear {
                reader.scrollTo(selection.id, anchor: .center)
            }
            .onChange(of: selection) { _, newValue in
                withAnimation(
                    reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.26, bounce: 0.10)
                ) {
                    reader.scrollTo(newValue.id, anchor: .center)
                }
            }
        }
        .frame(height: 46)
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
            HStack(spacing: 4) {
                Text(tab.title.uppercased())
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                if tab == .film, hasCustomFilmLab {
                    Circle()
                        .fill(isSelected ? ThemeTokens.obsidian : ThemeTokens.tungstenAmber)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background {
                if isSelected {
                    Capsule()
                        .fill(ThemeTokens.tungstenAmber)
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.35), radius: 6, y: 2)
                } else {
                    Capsule().fill(Color.white.opacity(0.06))
                }
            }
            .overlay {
                if !isSelected {
                    Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(tab.title) tab")
        .accessibilityValue(
            tab == .film && hasCustomFilmLab
                ? (isSelected ? "Selected, custom timing" : "Custom timing")
                : (isSelected ? "Selected" : "")
        )
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
