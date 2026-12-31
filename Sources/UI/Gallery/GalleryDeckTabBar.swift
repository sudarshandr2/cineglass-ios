import SwiftUI

/// Clean typographic category tab bar for the Gallery Photo Mode integrated bottom settings deck:
/// `Looks · Film · Lens · Depth · Tone`. The active tab is `boneWhite` with a crisp 2 pt
/// `signalAmber` underline; inactive tabs are `graphite`. Every tab is at least 44 pt tall.
struct GalleryDeckTabBar: View {
    @Binding var selection: DarkroomTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(DarkroomTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .frame(height: ThemeTokens.Layout.minTouchTarget)
        .background(ThemeTokens.chassis)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing controls")
    }

    private func tabButton(_ tab: DarkroomTab) -> some View {
        let isSelected = selection == tab
        return Button {
            guard !isSelected else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                selection = tab
            }
            HapticsEngine.shared.play(.manualTick)
        } label: {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Text(tab.title)
                    .font(.system(.subheadline, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? ThemeTokens.boneWhite : ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Capsule()
                    .fill(isSelected ? ThemeTokens.signalAmber : Color.clear)
                    .frame(height: 2)
                    .padding(.horizontal, ThemeTokens.Spacing.md)
            }
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(tab.title) tab")
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
