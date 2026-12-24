import SwiftUI

/// Stage 0 proof-of-life launch screen: Matte Obsidian canvas, optical wordmark,
/// Tungsten Amber readiness pill, and a live device telemetry card.
struct StageZeroLaunchView: View {
    private let bootstrap: CineGlassBootstrapInfo

    init(bootstrap: CineGlassBootstrapInfo = .current) {
        self.bootstrap = bootstrap
    }

    var body: some View {
        ZStack {
            ThemeTokens.obsidian
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 28) {
                    StageZeroHeader(stageTitle: bootstrap.stageTitle)

                    DeviceTelemetryCard(telemetry: bootstrap.telemetry)

                    Text("v\(bootstrap.marketingVersion) (\(bootstrap.buildNumber)) · \(bootstrap.bundleIdentifier)")
                        .font(ThemeTokens.monoDigits(.caption2))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.62))
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center)
            .scrollBounceBehavior(.basedOnSize)
        }
        .preferredColorScheme(.dark)
    }
}

#Preview("Stage 0 Launch") {
    StageZeroLaunchView()
}
