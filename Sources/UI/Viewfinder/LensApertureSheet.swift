import SwiftUI

/// Floating Lens & Aperture glass sheet opened by tapping the active glowing focal stop (or the
/// Landscape lens button): engraved lens roster, virtual aperture ruler (`open stop … f/16`), and
/// manual focal override (`13 ... 120 mm`).
struct LensApertureSheet: View {
    let appState: AppState
    let maxHeight: CGFloat

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        let scrollHeight = min(400, max(maxHeight - 90, 150))
        VStack(alignment: .leading, spacing: 10) {
            GlassPanelHeader(
                title: "Lens & Aperture",
                subtitle: appState.selectedLens?.displayName ?? "Lens: None · no lens simulation",
                trailingText: ParameterScale.formatAperture(appState.controlState.aperture),
                onClose: { appState.dismissPanel() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    lensGrid
                    apertureSection
                    focalSection
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: scrollHeight)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    // MARK: - Lens roster

    private var lensGrid: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            noneLensChip
            ForEach(appState.focalOrderedLenses) { lens in
                lensChip(lens)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var noneLensChip: some View {
        let isSelected = appState.selectedLens == nil
        return Button {
            appState.selectLensNone()
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(CameraNoneSelection.displayName)
                        .font(.caption.weight(.bold))
                    Spacer(minLength: 0)
                    Text("BYPASS")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.72) : ThemeTokens.tungstenAmber)
                }
                Text("No bokeh · vignette · swirl · CA")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Lens None")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func lensChip(_ lens: LensProfile) -> some View {
        let isSelected = lens.id == appState.selectedLens?.id
        let caption = "\(ParameterScale.formatFocal(lens.equivalentFocalLength35mm)) · \(ParameterScale.formatAperture(lens.defaultAperture))"
        return Button {
            appState.selectLens(lens)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(lens.engravingLabel)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.66)
                    Spacer(minLength: 0)
                    Text(lens.formatTag)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.72) : ThemeTokens.tungstenAmber)
                }
                Text(caption)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(lens.engravingLabel)
        .accessibilityValue("\(caption), \(isSelected ? "selected" : "not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Virtual aperture

    private var apertureSection: some View {
        let apertureScale = ParameterScale.aperture(for: appState.selectedLens)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("VIRTUAL APERTURE")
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
                scale: apertureScale,
                stepIndex: appState.currentStepIndex(for: .lensAperture),
                title: "Virtual aperture",
                hint: "Swipe left or right to stop down the virtual iris. Reset returns to the lens open stop.",
                onStepChange: { index in
                    appState.applyStep(index, for: .lensAperture)
                }
            )
        }
    }

    // MARK: - Manual focal override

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
                title: "Manual focal length",
                hint: "Swipe left or right to override the focal length from 13 to 120 millimeters. Reset returns to lens auto.",
                onStepChange: { index in
                    appState.applyStep(index, for: .scrubber(.focal))
                }
            )
        }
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
