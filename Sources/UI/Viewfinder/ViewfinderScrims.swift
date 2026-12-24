import SwiftUI

/// Subtle top and bottom gradient scrims behind the HUD so Optical White, Tungsten Amber, and
/// Secondary Ink stay at ≥ 4.5:1 even when the lens is pointed at a bright sky.
struct ViewfinderScrims: View {
    var body: some View {
        VStack(spacing: 0) {
            ThemeTokens.topScrim
                .frame(height: ThemeTokens.Layout.topScrimHeight)
            Spacer(minLength: 0)
            ThemeTokens.bottomScrim
                .frame(height: ThemeTokens.Layout.bottomScrimHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
