import SwiftUI

/// Compact matte sub-pill selector used inside the Film / Depth / Tone decks
/// (`Stock | Grain | Halation | Lights`, `Blur | Focus | Depth`, `Chroma | Swirl | Tone`).
/// Selected pill is `tactileKey` with `signalAmber` text; inactive pills are quiet `graphite`
/// text with no fill. Every pill keeps a full 44 pt hit height.
struct GallerySubTabBar: View {
    let titles: [String]
    let selectedIndex: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            ForEach(titles.indices, id: \.self) { index in
                pill(index: index)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func pill(index: Int) -> some View {
        let isSelected = index == selectedIndex
        let title = titles[index]
        return Button {
            guard !isSelected else { return }
            onSelect(index)
            HapticsEngine.shared.play(.manualTick)
        } label: {
            Text(title.uppercased())
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .padding(.horizontal, ThemeTokens.Spacing.md)
                .padding(.vertical, 7)
                .background(isSelected ? ThemeTokens.tactileKey : Color.clear, in: Capsule())
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(title) controls")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
