import SwiftUI

/// Optical wordmark and Tungsten Amber stage-readiness pill for the Stage 0 launch screen.
struct StageZeroHeader: View {
    let stageTitle: String

    var body: some View {
        VStack(spacing: 16) {
            Text("CINEGLASS")
                .font(.system(.largeTitle, design: .default, weight: .light))
                .fontWidth(.expanded)
                .tracking(10)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(ThemeTokens.opticalWhite)
                .accessibilityLabel("CineGlass")
                .accessibilityAddTraits(.isHeader)

            Text(stageTitle)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .tracking(1.5)
                .foregroundStyle(ThemeTokens.obsidian)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(ThemeTokens.tungstenAmber, in: Capsule())
        }
    }
}

#Preview {
    StageZeroHeader(stageTitle: "STAGE 0 · READY")
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.obsidian)
        .preferredColorScheme(.dark)
}
