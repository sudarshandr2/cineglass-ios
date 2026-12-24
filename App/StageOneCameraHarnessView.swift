import AVFoundation
import SwiftUI

/// Minimal Stage 1 hardware test harness. Stage 2 replaces this with the full HIG viewfinder.
struct StageOneCameraHarnessView: View {
    @State private var appState = AppState()

    var body: some View {
        ZStack {
            ThemeTokens.obsidian
                .ignoresSafeArea()

            if appState.isCameraAvailable {
                PreviewViewRepresentable(
                    session: appState.camera.preview.session,
                    geometry: appState.geometry,
                    currentZoomFactor: appState.telemetry.zoomFactor,
                    onTapToFocus: { point in appState.focus(at: point) },
                    onPinchFocalLength: { focal in appState.setManualFocalLength(focal) }
                )
                .ignoresSafeArea()
            } else {
                simulatorFallback
            }

            VStack(spacing: 0) {
                StageOneTelemetryBar(appState: appState)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                Spacer(minLength: 0)

                StageOneControlStrip(appState: appState)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            await appState.start()
        }
    }

    private var simulatorFallback: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.metering.unknown")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)

            Text("Simulator · No Physical Camera")
                .font(.headline)
                .foregroundStyle(ThemeTokens.opticalWhite)

            Text(simulationLine)
                .font(ThemeTokens.monoDigits(.footnote))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.75))
                .multilineTextAlignment(.center)

            Text(cropLine)
                .font(ThemeTokens.monoDigits(.caption))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.62))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
    }

    private var simulationLine: String {
        let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
        let target = appState.mapping.targetFocalLength35mm.formatted(.number.precision(.fractionLength(0)))
        let zoom = appState.mapping.hardwareZoomFactor.formatted(.number.precision(.fractionLength(3)))
        return "\(lensName) → \(target)mm · zoom ×\(zoom)"
    }

    private var cropLine: String {
        let achieved = appState.mapping.achievedHardwareFocalMM.formatted(.number.precision(.fractionLength(1)))
        let crop = appState.mapping.digitalCropFactor.formatted(.number.precision(.fractionLength(3)))
        return "achieved \(achieved)mm · crop ×\(crop)"
    }
}

#Preview {
    StageOneCameraHarnessView()
}
