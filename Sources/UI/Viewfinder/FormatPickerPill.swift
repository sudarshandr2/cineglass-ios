import SwiftUI

/// Slice 9D / 9D-Fix-5 consolidated Top-Bar Mode + Resolution picker.
///
/// One clean top-bar pill (`FILM · 12MP` / `NORMAL · 12MP`) owns the two user-facing camera
/// modes (Film / Normal) plus a decoupled RESOLUTION section (12 / 24 / 48MP filtered to the
/// active capture mode + lens). Opening or interacting with it never alters
/// `ViewfinderLayoutMetrics`, so the `FramingGeometry` viewfinder viewport stays pixel-stable.
struct FormatPickerPill: View {
    let appState: AppState
    let isCompact: Bool

    var body: some View {
        Menu {
            modeSection
            resolutionSection
        } label: {
            label
        }
        .accessibilityLabel("Camera mode and resolution")
        .accessibilityValue("\(appState.cameraMode.displayName) mode, \(appState.effectiveCaptureResolutionLabel)")
        .accessibilityHint("Chooses Film or Normal mode and 12, 24 or 48 megapixels.")
    }

    private var isHighlighted: Bool {
        appState.cameraMode != .film || appState.effectiveCaptureResolution != .mp12
    }

    private var label: some View {
        HStack(spacing: 3) {
            Image(systemName: "camera.filters")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(isHighlighted ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.80))
                .accessibilityHidden(true)
            Text("\(appState.cameraMode.shortLabel) · \(appState.effectiveCaptureResolutionLabel)")
                .font(ThemeTokens.monoDigits(isCompact ? .caption2 : .footnote, weight: .semibold))
                .foregroundStyle(isHighlighted ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
            Spacer(minLength: 1)
            Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassPill(isActive: false, tone: .control, hasShadow: false)
        .overlay {
            Capsule()
                .strokeBorder(
                    isHighlighted ? ThemeTokens.tungstenAmber.opacity(0.55) : Color.white.opacity(0.16),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .contentShape(Capsule())
    }

    @ViewBuilder
    private var modeSection: some View {
        Section("MODE") {
            ForEach(CameraMode.allCases) { mode in
                Button {
                    appState.setCameraMode(mode)
                } label: {
                    Text("\(appState.cameraMode == mode ? "✓ " : "")\(mode.displayName) — \(mode.subtitle)")
                }
            }
        }
    }

    @ViewBuilder
    private var resolutionSection: some View {
        let available = appState.availableResolutionsForCaptureMode
        Section("RESOLUTION") {
            if available.isEmpty {
                Text("No resolution available for this format on this lens")
            } else {
                ForEach(available) { resolution in
                    Button {
                        appState.setCaptureResolution(resolution)
                    } label: {
                        Text("\(appState.effectiveCaptureResolution == resolution ? "✓ " : "")\(resolution.label)")
                    }
                }
            }
        }
    }
}
