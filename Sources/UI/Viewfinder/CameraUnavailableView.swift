import SwiftUI
import UIKit

/// Non-Simulator camera failure state (for example denied camera permission) with a clear,
/// non-crashing explanation and an explicit way to open Settings.
struct CameraUnavailableView: View {
    let error: CameraError

    @Environment(\.openURL) private var openURL

    private var isPermissionDenied: Bool {
        if case .permissionDenied = error { return true }
        return false
    }

    var body: some View {
        ZStack {
            ThemeTokens.obsidian

            VStack(spacing: 12) {
                Image(systemName: isPermissionDenied ? "lock.fill" : "camera.metering.unknown")
                    .font(.largeTitle.weight(.light))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)

                Text(isPermissionDenied ? "Camera Access Needed" : "Camera Unavailable")
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.opticalWhite)

                Text(error.errorDescription ?? "The camera could not be started.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if isPermissionDenied {
                    Button("Open Settings", action: openSettings)
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(ThemeTokens.obsidian)
                        .padding(.horizontal, 20)
                        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .buttonStyle(CineGlassPressStyle())
                }
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: 420)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}
