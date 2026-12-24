import SwiftUI

/// Minimal Stage 1 bottom controls: 6-lens picker, manual focal slider, shutter test button, result line.
struct StageOneControlStrip: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 12) {
            lensPicker
            focalControls
            captureButton
            captureResult
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(ThemeTokens.obsidian.opacity(0.82))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(ThemeTokens.opticalWhite.opacity(0.12), lineWidth: 1)
        }
    }

    private var lensPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(appState.lenses) { lens in
                    Button {
                        appState.selectLens(lens)
                    } label: {
                        Text(lens.engravingLabel)
                            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                            .foregroundStyle(isSelected(lens) ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(
                                isSelected(lens) ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.10),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(
                        "\(lens.displayName), \(lens.equivalentFocalLength35mm.formatted(.number.precision(.fractionLength(0)))) millimeter equivalent"
                    )
                }
            }
        }
    }

    private var focalControls: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("MANUAL FOCAL · \(appState.controlState.targetFocalLength35mm.formatted(.number.precision(.fractionLength(0))))mm")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.65))
                Slider(value: $appState.manualFocalLength35mm, in: 13...120, step: 1)
                    .tint(ThemeTokens.tungstenAmber)
                    .accessibilityLabel("Manual focal length")
                    .accessibilityValue(
                        "\(appState.controlState.targetFocalLength35mm.formatted(.number.precision(.fractionLength(0)))) millimeters"
                    )
            }

            Button("Reset Auto") {
                appState.resetAutoFocal()
            }
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(ThemeTokens.opticalWhite.opacity(0.10), in: Capsule())
            .buttonStyle(.plain)
            .disabled(appState.selectedLens == nil)
        }
    }

    private var captureButton: some View {
        Button {
            appState.capture()
        } label: {
            HStack(spacing: 8) {
                if appState.isCapturing {
                    ProgressView()
                        .tint(ThemeTokens.obsidian)
                }
                Text(appState.isCapturing ? "CAPTURING…" : "TEST SHUTTER · CAPTURE")
                    .font(ThemeTokens.monoDigits(.subheadline, weight: .bold))
                    .foregroundStyle(ThemeTokens.obsidian)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(ThemeTokens.tungstenAmber, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(appState.isCapturing)
        .opacity(appState.isCameraAvailable ? 1 : 0.55)
        .accessibilityLabel("Test shutter, capture photo")
    }

    @ViewBuilder
    private var captureResult: some View {
        if let capture = appState.lastCapture {
            Text(capture.summaryText)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityLabel("Last capture: \(capture.summaryText)")
        } else if let captureError = appState.captureError {
            Text(captureError)
                .font(ThemeTokens.monoDigits(.caption))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
        } else {
            Text("Tap the shutter to capture RAW DNG + HEIF + depth.")
                .font(ThemeTokens.monoDigits(.caption2))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.62))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func isSelected(_ lens: LensProfile) -> Bool {
        appState.selectedLens?.id == lens.id
    }
}
