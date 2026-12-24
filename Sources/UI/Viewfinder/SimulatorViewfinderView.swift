import SwiftUI

/// Clean Matte Obsidian Simulator fallback preview shown when no physical back camera exists.
/// Displays the active lens mapping and zoom telemetry, and supports tap-to-focus so the reticle
/// interaction can be exercised without hardware.
struct SimulatorViewfinderView: View {
    let appState: AppState
    let size: CGSize

    var body: some View {
        ZStack {
            ThemeTokens.obsidian
            RadialGradient(
                colors: [
                    Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 34.0 / 255.0),
                    ThemeTokens.obsidian
                ],
                center: .center,
                startRadius: 12,
                endRadius: max(size.width, size.height) * 0.62
            )

            opticalRings

            VStack(spacing: 8) {
                Image(systemName: "camera.aperture")
                    .font(.largeTitle.weight(.ultraLight))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)

                Text("SIMULATOR · NO CAMERA")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(ThemeTokens.secondaryInk)

                Text(primaryTelemetry)
                    .font(ThemeTokens.monoDigits(.subheadline, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .contentTransition(.numericText())
                    .multilineTextAlignment(.center)

                Text(secondaryTelemetry)
                    .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            guard size.width > 0, size.height > 0 else { return }
            let normalized = CGPoint(x: location.x / size.width, y: location.y / size.height)
            appState.focus(at: normalized, viewPoint: location)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Simulated viewfinder. \(primaryTelemetry). \(secondaryTelemetry)")
        .accessibilityHint("Tap to preview the focus reticle.")
    }

    private var opticalRings: some View {
        let base = min(size.width, size.height)
        return ZStack {
            Circle()
                .stroke(ThemeTokens.opticalWhite.opacity(0.06), lineWidth: 1)
                .frame(width: base * 0.74, height: base * 0.74)
            Circle()
                .stroke(ThemeTokens.opticalWhite.opacity(0.045), lineWidth: 1)
                .frame(width: base * 0.52, height: base * 0.52)
            Circle()
                .stroke(ThemeTokens.tungstenAmber.opacity(0.12), lineWidth: 1)
                .frame(width: base * 0.30, height: base * 0.30)
        }
        .accessibilityHidden(true)
    }

    /// e.g. `"HC 80mm F2.8 → 51mm · ×4.250"`.
    private var primaryTelemetry: String {
        let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
        let target = appState.mapping.targetFocalLength35mm
            .formatted(.number.precision(.fractionLength(0)).grouping(.never))
        let zoom = appState.mapping.hardwareZoomFactor
            .formatted(.number.precision(.fractionLength(3)).grouping(.never))
        return "\(lensName) → \(target)mm · ×\(zoom)"
    }

    /// e.g. `"achieved 51.0mm · crop ×1.000"`.
    private var secondaryTelemetry: String {
        let achieved = appState.mapping.achievedHardwareFocalMM
            .formatted(.number.precision(.fractionLength(1)).grouping(.never))
        let crop = appState.mapping.digitalCropFactor
            .formatted(.number.precision(.fractionLength(3)).grouping(.never))
        return "achieved \(achieved)mm · crop ×\(crop)"
    }
}
