import SwiftUI

/// Top-bar frame guide ratio menu (`Lens Native`, `4:3`, `3:2`, `1.85:1`, `2.39:1`).
///
/// A secondary framing preference (not a primary capture control): 44 pt tall glass pill placed
/// in the leading status bar, while every capture control stays in the bottom thumb deck.
struct FrameGuideMenuButton: View {
    let appState: AppState

    var body: some View {
        let lensNativeGuide = appState.selectedLens?.aspectRatioGuide ?? "3:2"
        Menu {
            ForEach(FrameGuideMode.allCases) { mode in
                Button {
                    appState.selectFrameGuide(mode)
                } label: {
                    if mode == appState.selectedFrameGuide {
                        Label(mode.menuLabel, systemImage: "checkmark")
                    } else {
                        Text(mode.menuLabel)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "aspectratio")
                    .font(.footnote.weight(.semibold))
                Text(appState.selectedFrameGuide.shortLabel)
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(ThemeTokens.opticalWhite)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .cineGlassPill()
            .contentShape(Capsule())
        }
        .tint(ThemeTokens.opticalWhite)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Frame guide")
        .accessibilityValue(appState.selectedFrameGuide.accessibilityName(lensNativeGuide: lensNativeGuide))
    }
}
