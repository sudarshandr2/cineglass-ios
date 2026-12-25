import SwiftUI

/// Quick Optics floating glass drawer opened by the sliders button: virtual aperture ruler
/// (`f/0.95 ... f/16` depending on the mounted lens), manual focal length ruler (`13 ... 120 mm`),
/// and the capture pipeline mode (`Cinema Full` / `Optical Only` / `Film Only`).
struct OpticsDrawer: View {
    let appState: AppState
    let maxHeight: CGFloat

    var body: some View {
        let scrollHeight = min(300, max(maxHeight - 90, 130))
        VStack(alignment: .leading, spacing: 10) {
            GlassPanelHeader(
                title: "Optics",
                subtitle: "\(appState.selectedLens?.engravingLabel ?? "No lens") · \(appState.pipelineMode.displayName)",
                onClose: { appState.dismissPanel() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    apertureSection
                    focalSection
                    pipelineSection
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: scrollHeight)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    private var apertureSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("APERTURE")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Text(ParameterScale.formatAperture(appState.controlState.aperture))
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if appState.controlState.isApertureManual {
                    inlineResetButton(title: "AUTO", accessibilityLabel: "Reset aperture to lens open stop") {
                        appState.resetApertureToAuto()
                    }
                }
            }
            PrecisionRulerScrubber(
                scale: ParameterScale.aperture(for: appState.selectedLens),
                stepIndex: appState.currentStepIndex(for: .optics),
                title: "Aperture",
                hint: "Swipe left or right to change the virtual aperture. Reset returns to the lens open stop.",
                onStepChange: { index in
                    appState.applyStep(index, for: .lensAperture)
                }
            )
        }
    }

    private var focalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("FOCAL LENGTH")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Text(ParameterScale.formatFocal(appState.controlState.targetFocalLength35mm))
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if appState.controlState.isFocalLengthManual {
                    inlineResetButton(title: "AUTO", accessibilityLabel: "Reset focal length to lens auto") {
                        appState.resetAutoFocal()
                    }
                }
            }
            PrecisionRulerScrubber(
                scale: .focal,
                stepIndex: appState.currentStepIndex(for: .scrubber(.focal)),
                title: "Focal length",
                hint: "Swipe left or right to override focal length from 13 to 120 millimeters.",
                onStepChange: { index in
                    appState.applyStep(index, for: .scrubber(.focal))
                }
            )
        }
    }

    private var pipelineSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("PIPELINE MODE")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                ForEach(PipelineMode.allCases, id: \.self) { mode in
                    pipelineButton(mode)
                }
            }
        }
    }

    private func pipelineButton(_ mode: PipelineMode) -> some View {
        let isSelected = appState.pipelineMode == mode
        return Button {
            appState.setPipelineMode(mode)
        } label: {
            Text(mode.displayName)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(mode.displayName) pipeline")
        .accessibilityValue(mode.accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func inlineResetButton(
        title: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .padding(.horizontal, 10)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}
