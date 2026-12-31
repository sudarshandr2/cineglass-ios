import SwiftUI

/// Bottom matte Lens & Aperture drawer opened by the LENS tile: `None` strictly first, clean lens
/// index cards (tabular focal length + aperture + concise name — no barrel cartoons), the
/// horizontal aperture ruler with vertical tick marks and SF Mono readout, the manual focal
/// override ruler, and the pipeline mode selector. Zero prose paragraphs, zero glass.
struct LensDrawer: View {
    let appState: AppState

    private let columns = [
        GridItem(.flexible(), spacing: ThemeTokens.Spacing.sm),
        GridItem(.flexible(), spacing: ThemeTokens.Spacing.sm)
    ]

    private let microLabelFont: Font = .system(.caption2, design: .default, weight: .semibold)

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
            DrawerHeaderView(
                title: "LENS & APERTURE",
                readout: ParameterScale.formatAperture(appState.controlState.aperture),
                closeLabel: "Close lens and aperture drawer",
                onClose: { appState.dismissPanel() }
            )
            ScrollView {
                VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
                    noneLensCard
                    lensGrid
                    apertureSection
                    focalSection
                    pipelineSection
                }
                .padding(.bottom, ThemeTokens.Spacing.xs)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ThemeTokens.recessedWell,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.drawer, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lens and aperture drawer")
    }

    // MARK: - Lens roster

    private var noneLensCard: some View {
        let isSelected = appState.selectedLens == nil
        return Button {
            appState.selectLensNone()
        } label: {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text(CameraNoneSelection.displayName)
                    .font(.system(.subheadline, design: .default, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                Text("BYPASS")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Circle()
                    .fill(ThemeTokens.signalAmber)
                    .frame(width: 6, height: 6)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lens None")
        .accessibilityValue(isSelected ? "Selected, no lens simulation" : "Not selected, no lens simulation")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var lensGrid: some View {
        LazyVGrid(columns: columns, spacing: ThemeTokens.Spacing.sm) {
            ForEach(appState.focalOrderedLenses) { lens in
                lensCard(lens)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func lensCard(_ lens: LensProfile) -> some View {
        let isSelected = lens.id == appState.selectedLens?.id
        let focal = ParameterScale.formatFocal(lens.equivalentFocalLength35mm)
        let aperture = ParameterScale.formatAperture(lens.defaultAperture)
        let primary = LensBarrelStyle.cinemaCardPrimaryLabel(for: lens) ?? "\(focal) · \(aperture)"
        let subtitle = LensBarrelStyle.cinemaCardSubtitle(for: lens) ?? lens.displayName
        return Button {
            appState.selectLens(lens)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(primary)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(subtitle)
                    .font(.system(.caption2, design: .default, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lens.displayName)
        .accessibilityValue("\(primary), \(subtitle)\(isSelected ? ", selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Virtual aperture

    private var apertureSection: some View {
        let scale = ParameterScale.aperture(for: appState.selectedLens)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("APERTURE")
                    .font(microLabelFont)
                    .tracking(0.8)
                    .foregroundStyle(ThemeTokens.graphite)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if appState.controlState.isApertureManual {
                    resetButton(label: "Reset aperture to lens open stop") {
                        appState.resetApertureToAuto()
                    }
                }
            }
            PrecisionRulerScrubber(
                scale: scale,
                stepIndex: appState.currentStepIndex(for: .aperture),
                title: "Aperture",
                hint: "Swipe left or right to change the virtual aperture. Reset returns to the lens open stop.",
                onStepChange: { index in
                    appState.applyStep(index, for: .aperture)
                }
            )
        }
    }

    // MARK: - Manual focal override

    private var focalSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("FOCAL LENGTH")
                    .font(microLabelFont)
                    .tracking(0.8)
                    .foregroundStyle(ThemeTokens.graphite)
                    .accessibilityAddTraits(.isHeader)
                Text(ParameterScale.formatFocal(appState.controlState.targetFocalLength35mm))
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if appState.controlState.isFocalLengthManual {
                    resetButton(label: "Reset focal length to lens auto") {
                        appState.resetAutoFocal()
                    }
                }
            }
            PrecisionRulerScrubber(
                scale: .focal,
                stepIndex: appState.currentStepIndex(for: .focal),
                title: "Focal length",
                hint: "Swipe left or right to override the focal length from 13 to 120 millimeters. Reset returns to lens auto.",
                onStepChange: { index in
                    appState.applyStep(index, for: .focal)
                }
            )
        }
    }

    // MARK: - Pipeline mode

    private var pipelineSection: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            Text("PIPELINE")
                .font(microLabelFont)
                .tracking(0.8)
                .foregroundStyle(ThemeTokens.graphite)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: ThemeTokens.Spacing.sm) {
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
                .font(.system(.caption2, design: .default, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.62)
                .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(mode.displayName) pipeline")
        .accessibilityValue(mode.accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func resetButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("AUTO")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.signalAmber)
                .padding(.horizontal, ThemeTokens.Spacing.sm)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(label)
    }
}
