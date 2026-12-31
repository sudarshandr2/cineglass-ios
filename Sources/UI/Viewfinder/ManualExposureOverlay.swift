import SwiftUI

/// Calm `recessedWell` manual exposure tray expanded by the `A/M` toggle in `M` (hidden completely
/// in `A` so the everyday camera stays effortless):
/// * **Header:** `MANUAL` micro label, compact live luminance histogram, optional reset-all key,
///   and an `AUTO` exit key.
/// * **Tabular strip:** `ISO · S · EV · WB · AF` — each tab shows micro label + SF Mono value; the
///   selected tab drives the precision ruler underneath.
/// * **Ruler row:** `PrecisionRulerScrubber` for the selected parameter + 44 pt reset-to-Auto key.
///
/// Every value is clamped to the active physical lens's hardware range (`ManualExposureLimits`)
/// by `AppState` before `setExposureModeCustom`. Anchored in `ViewfinderLayoutMetrics.manualOverlayRect`
/// so the optical frame never moves when the tray expands or collapses.
struct ManualExposureOverlay: View {
    let appState: AppState
    @State private var selectedParameter: ManualTrayParameter = .iso

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            header
            parameterStrip
            rulerRow
        }
        .padding(ThemeTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            ThemeTokens.recessedWell,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.drawer, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 18, x: 0, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Manual exposure tray")
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            Text("MANUAL")
                .font(.system(.caption2, design: .default, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(ThemeTokens.signalAmber)
                .lineLimit(1)
            LiveHistogramPill(bins: appState.liveHistogramBins, isCompact: true)
                .frame(width: 64, height: 24)
            Spacer(minLength: ThemeTokens.Spacing.sm)
            if appState.hasManualOverrides {
                Button {
                    appState.resetAllToAuto()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ThemeTokens.boneWhite)
                        .frame(width: 44, height: 44)
                        .ramsTile(cornerRadius: 10, fill: ThemeTokens.tactileKey)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Reset all manual overrides")
            }
            Button {
                appState.setManualModeEnabled(false)
            } label: {
                Text("AUTO")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .padding(.horizontal, ThemeTokens.Spacing.md)
                    .frame(minWidth: 44, minHeight: 44)
                    .ramsTile(cornerRadius: 10, fill: ThemeTokens.tactileKey)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Return to Auto exposure and focus")
        }
        .frame(minHeight: 44)
    }

    // MARK: - ISO · S · EV · WB · AF tabular strip

    private var parameterStrip: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            ForEach(ManualTrayParameter.allCases) { parameter in
                parameterTab(parameter)
            }
        }
        .frame(height: 48)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Manual parameters")
    }

    private func parameterTab(_ parameter: ManualTrayParameter) -> some View {
        let isSelected = selectedParameter == parameter
        let value = readout(for: parameter)
        return Button {
            selectedParameter = parameter
            appState.haptics.play(.manualTick)
        } label: {
            VStack(spacing: 2) {
                Text(parameter.label)
                    .font(.system(.caption2, design: .default, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                    .lineLimit(1)
                Text(value)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity, minHeight: 48)
            .ramsTile(
                cornerRadius: 10,
                fill: isSelected ? ThemeTokens.tactileKey : Color.clear,
                isActive: false,
                showsHairline: isSelected
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(parameter.accessibilityTitle)
        .accessibilityValue(value)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint("Shows the \(parameter.accessibilityTitle) precision ruler.")
    }

    // MARK: - Precision ruler for the selected parameter

    private var rulerRow: some View {
        let parameter = selectedParameter
        let isManual = isManual(for: parameter)
        return HStack(spacing: ThemeTokens.Spacing.sm) {
            PrecisionRulerScrubber(
                scale: scale(for: parameter),
                stepIndex: stepIndex(for: parameter),
                title: parameter.accessibilityTitle,
                hint: parameter.rulerHint,
                onStepChange: { index in
                    applyStep(index, for: parameter)
                }
            )
            Button {
                reset(parameter)
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isManual ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                    .frame(width: 44, height: 44)
                    .ramsTile(cornerRadius: 10, fill: ThemeTokens.tactileKey)
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!isManual)
            .accessibilityLabel(parameter.resetLabel)
            .accessibilityValue(isManual ? "Manual" : "Auto")
        }
    }

    // MARK: - Parameter plumbing

    private func readout(for parameter: ManualTrayParameter) -> String {
        switch parameter {
        case .iso:
            ParameterScale.formatISO(appState.displayedISO)
        case .shutter:
            ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds)
        case .exposureBias:
            ParameterScale.formatExposureBias(appState.controlState.exposureBiasEV)
        case .whiteBalance:
            ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin)
        case .focus:
            ParameterScale.formatFocusPosition(Double(appState.controlState.focusLensPosition ?? 0.5))
        }
    }

    private func scale(for parameter: ManualTrayParameter) -> ParameterScale {
        switch parameter {
        case .iso: appState.scale(for: .iso)
        case .shutter: appState.scale(for: .shutter)
        case .exposureBias: ParameterScale.exposureBias
        case .whiteBalance: appState.scale(for: .whiteBalance)
        case .focus: ParameterScale.manualFocus
        }
    }

    private func stepIndex(for parameter: ManualTrayParameter) -> Int {
        switch parameter {
        case .iso: appState.currentStepIndex(for: .iso)
        case .shutter: appState.currentStepIndex(for: .shutter)
        case .exposureBias: appState.currentStepIndex(for: .exposureBias)
        case .whiteBalance: appState.currentStepIndex(for: .whiteBalance)
        case .focus: appState.currentStepIndex(for: .manualFocus)
        }
    }

    private func isManual(for parameter: ManualTrayParameter) -> Bool {
        switch parameter {
        case .iso, .shutter:
            appState.controlState.isExposureManual
        case .exposureBias:
            abs(appState.controlState.exposureBiasEV) > 1e-6
        case .whiteBalance:
            appState.controlState.whiteBalanceMode == .manual
        case .focus:
            appState.controlState.focusMode == .manual
        }
    }

    private func applyStep(_ index: Int, for parameter: ManualTrayParameter) {
        switch parameter {
        case .iso: appState.applyStep(index, for: .iso)
        case .shutter: appState.applyStep(index, for: .shutter)
        case .exposureBias: appState.applyStep(index, for: .exposureBias)
        case .whiteBalance: appState.applyStep(index, for: .whiteBalance)
        case .focus: appState.applyStep(index, for: .manualFocus)
        }
    }

    private func reset(_ parameter: ManualTrayParameter) {
        switch parameter {
        case .iso: appState.resetParameterToAuto(.iso)
        case .shutter: appState.resetParameterToAuto(.shutter)
        case .exposureBias: appState.resetExposureBias()
        case .whiteBalance: appState.resetParameterToAuto(.whiteBalance)
        case .focus: appState.resetFocusToAuto()
        }
    }
}

/// The five manual parameters shown in the tray's tabular strip.
private enum ManualTrayParameter: String, CaseIterable, Identifiable {
    case iso
    case shutter
    case exposureBias
    case whiteBalance
    case focus

    var id: String { rawValue }

    var label: String {
        switch self {
        case .iso: "ISO"
        case .shutter: "S"
        case .exposureBias: "EV"
        case .whiteBalance: "WB"
        case .focus: "AF"
        }
    }

    var accessibilityTitle: String {
        switch self {
        case .iso: "ISO"
        case .shutter: "Shutter speed"
        case .exposureBias: "Exposure compensation"
        case .whiteBalance: "White balance"
        case .focus: "Manual focus"
        }
    }

    var resetLabel: String {
        switch self {
        case .iso: "Reset ISO to Auto"
        case .shutter: "Reset shutter to Auto"
        case .exposureBias: "Reset exposure compensation"
        case .whiteBalance: "Reset white balance to Auto"
        case .focus: "Reset focus to Autofocus"
        }
    }

    var rulerHint: String {
        switch self {
        case .iso:
            "Swipe left or right to change ISO. Reset returns to Auto exposure."
        case .shutter:
            "Swipe left or right to change shutter speed. Reset returns to Auto exposure."
        case .exposureBias:
            "Swipe left or right to compensate exposure. Reset returns to zero EV."
        case .whiteBalance:
            "Swipe left or right to change white balance. Reset returns to Auto."
        case .focus:
            "Swipe left or right to rack focus. Reset returns to continuous autofocus."
        }
    }
}
