import SwiftUI
import UIKit

/// Non-Simulator camera failure state (for example denied camera permission or a startup
/// configuration failure) with a clear, non-crashing explanation, a direct **Retry Camera**
/// button below the title when startup fails, and an explicit path to Settings for permissions.
struct CameraUnavailableView: View {
    let error: CameraError
    var onRetry: (() -> Void)?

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

                if let onRetry {
                    Button(action: onRetry) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.footnote.weight(.bold))
                                .accessibilityHidden(true)
                            Text("Retry Camera")
                                .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        }
                        .foregroundStyle(ThemeTokens.obsidian)
                        .padding(.horizontal, 20)
                        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(CineGlassPressStyle())
                    .accessibilityLabel("Retry Camera")
                    .accessibilityHint("Re-checks camera permission and restarts the capture session, automatically falling back to the safe photo preset and Main Wide camera.")
                }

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
