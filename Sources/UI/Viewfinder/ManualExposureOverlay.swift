import SwiftUI

/// Floating manual exposure & focus overlay expanded by the `A/M` toggle (Slice 9D).
///
/// Positioned by `ViewfinderLayoutMetrics.manualOverlayRect` directly above the shutter deck, so
/// the `FramingGeometry` viewfinder frame never moves. Provides manual ISO, Shutter Speed, EV
/// bias, White Balance and Manual Focus with per-parameter reset; every value is clamped to the
/// active physical lens's hardware range (`ManualExposureLimits`) before `setExposureModeCustom`.
struct ManualExposureOverlay: View {
    let appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    isoRow
                    shutterRow
                    evRow
                    whiteBalanceRow
                    focusRow
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cineGlassDeck()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Manual exposure and focus overlay")
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("MANUAL")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
            Text("ISO \(ParameterScale.formatISO(appState.displayedISO)) · \(ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds))")
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            Button {
                appState.setManualModeEnabled(false)
            } label: {
                Text("AUTO")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .padding(.horizontal, 8)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Return to Auto exposure and focus")
        }
        .frame(minHeight: 44)
    }

    private var isoRow: some View {
        ManualParameterRow(
            label: "ISO",
            readout: ParameterScale.formatISO(appState.displayedISO),
            scale: appState.scale(for: .iso),
            stepIndex: appState.currentStepIndex(for: .iso),
            isManual: appState.controlState.isExposureManual,
            resetLabel: "Reset ISO to Auto",
            onStepChange: { appState.applyStep($0, for: .iso) },
            onReset: { appState.resetParameterToAuto(.iso) }
        )
    }

    private var shutterRow: some View {
        ManualParameterRow(
            label: "S",
            readout: ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds),
            scale: appState.scale(for: .shutter),
            stepIndex: appState.currentStepIndex(for: .shutter),
            isManual: appState.controlState.isExposureManual,
            resetLabel: "Reset shutter to Auto",
            onStepChange: { appState.applyStep($0, for: .shutter) },
            onReset: { appState.resetParameterToAuto(.shutter) }
        )
    }

    private var evRow: some View {
        ManualParameterRow(
            label: "EV",
            readout: ParameterScale.formatExposureBias(appState.controlState.exposureBiasEV),
            scale: ParameterScale.exposureBias,
            stepIndex: appState.currentStepIndex(for: .exposureBias),
            isManual: abs(appState.controlState.exposureBiasEV) > 1e-6,
            resetLabel: "Reset exposure compensation",
            onStepChange: { appState.applyStep($0, for: .exposureBias) },
            onReset: { appState.resetExposureBias() }
        )
    }

    private var whiteBalanceRow: some View {
        ManualParameterRow(
            label: "WB",
            readout: ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin),
            scale: appState.scale(for: .whiteBalance),
            stepIndex: appState.currentStepIndex(for: .whiteBalance),
            isManual: appState.controlState.whiteBalanceMode == .manual,
            resetLabel: "Reset white balance to Auto",
            onStepChange: { appState.applyStep($0, for: .whiteBalance) },
            onReset: { appState.resetParameterToAuto(.whiteBalance) }
        )
    }

    private var focusRow: some View {
        ManualParameterRow(
            label: "FOCUS",
            readout: appState.readout(for: .manualFocus),
            scale: ParameterScale.manualFocus,
            stepIndex: appState.currentStepIndex(for: .manualFocus),
            isManual: appState.controlState.focusMode == .manual,
            resetLabel: "Reset focus to Autofocus",
            onStepChange: { appState.applyStep($0, for: .manualFocus) },
            onReset: { appState.resetFocusToAuto() }
        )
    }
}
