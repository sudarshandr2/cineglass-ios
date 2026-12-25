import SwiftUI

/// Cinematic Simulator fallback preview shown when no physical back camera exists: a static dusk
/// gradient with a warm sun glow, soft bokeh, a dark foreground and subtle optical rings — enough
/// luminance contrast for the refractive glass pills to read realistically. Supports tap-to-focus
/// so the reticle interaction can be exercised without hardware.
struct SimulatorViewfinderView: View {
    let appState: AppState
    let size: CGSize

    var body: some View {
        ZStack {
            LinearGradient(
                stops: [
                    .init(color: Color(red: 0.04, green: 0.07, blue: 0.12), location: 0.00),
                    .init(color: Color(red: 0.09, green: 0.16, blue: 0.24), location: 0.34),
                    .init(color: Color(red: 0.38, green: 0.27, blue: 0.19), location: 0.58),
                    .init(color: Color(red: 0.10, green: 0.08, blue: 0.08), location: 0.63),
                    .init(color: ThemeTokens.obsidian, location: 1.00)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height
                let base = min(width, height)
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.80, blue: 0.48).opacity(0.88),
                                    Color(red: 1.0, green: 0.56, blue: 0.26).opacity(0.26),
                                    .clear
                                ],
                                center: .center,
                                startRadius: 2,
                                endRadius: base * 0.34
                            )
                        )
                        .frame(width: base * 0.68, height: base * 0.68)
                        .position(x: width * 0.66, y: height * 0.49)

                    Circle()
                        .fill(ThemeTokens.tungstenAmber.opacity(0.15))
                        .frame(width: base * 0.22, height: base * 0.22)
                        .blur(radius: 10)
                        .position(x: width * 0.22, y: height * 0.41)

                    Circle()
                        .fill(Color(red: 0.45, green: 0.36, blue: 0.95).opacity(0.14))
                        .frame(width: base * 0.30, height: base * 0.30)
                        .blur(radius: 14)
                        .position(x: width * 0.80, y: height * 0.35)

                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.78)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(width: width, height: height * 0.42)
                    .position(x: width / 2, y: height * 0.79)

                    Circle()
                        .stroke(ThemeTokens.opticalWhite.opacity(0.07), lineWidth: 1)
                        .frame(width: base * 0.78, height: base * 0.78)
                        .position(x: width / 2, y: height * 0.46)
                    Circle()
                        .stroke(ThemeTokens.opticalWhite.opacity(0.05), lineWidth: 1)
                        .frame(width: base * 0.56, height: base * 0.56)
                        .position(x: width / 2, y: height * 0.46)
                    Circle()
                        .stroke(ThemeTokens.tungstenAmber.opacity(0.16), lineWidth: 1)
                        .frame(width: base * 0.34, height: base * 0.34)
                        .position(x: width / 2, y: height * 0.46)
                }
            }

            VStack(spacing: 5) {
                Image(systemName: "camera.aperture")
                    .font(.title.weight(.ultraLight))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
                Text("SIMULATOR · NO CAMERA")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .tracking(1.4)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                Text(primaryTelemetry)
                    .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 40)
            .position(x: size.width / 2, y: size.height * 0.42)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            guard size.width > 0, size.height > 0 else { return }
            let normalized = CGPoint(x: location.x / size.width, y: location.y / size.height)
            appState.focus(at: normalized, viewPoint: location)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Simulated viewfinder. \(primaryTelemetry).")
        .accessibilityHint("Tap to preview the focus reticle.")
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
}
