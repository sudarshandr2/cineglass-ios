import SwiftUI

/// Fast-launch placeholder shown for the few hundred milliseconds while `CameraActor` starts the
/// capture session. Keeps the Obsidian canvas calm with a single optical mark.
struct ViewfinderWarmupView: View {
    var body: some View {
        ZStack {
            ThemeTokens.obsidian
            VStack(spacing: 10) {
                Image(systemName: "camera.aperture")
                    .font(.largeTitle.weight(.ultraLight))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                Text("PREPARING OPTICS")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(ThemeTokens.secondaryInk)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Starting viewfinder")
    }
}
