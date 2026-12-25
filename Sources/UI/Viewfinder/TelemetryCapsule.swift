import SwiftUI

/// Unified refractive-glass exposure telemetry capsule: `ISO 400 | S 1/50 | EV 0.0 | WB 5600K`
/// separated by subtle 1 pt vertical dividers. Each segment opens its own floating Liquid Glass
/// precision ruler and resets to Auto on long-press.
struct TelemetryCapsule: View {
    let appState: AppState

    var body: some View {
        HStack(spacing: 0) {
            isoSegment
            divider
            shutterSegment
            divider
            evSegment
            divider
            whiteBalanceSegment
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassPill(tone: .control)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Exposure telemetry")
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.16))
            .frame(width: 1, height: 22)
            .accessibilityHidden(true)
    }

    private var isoText: String { ParameterScale.formatISO(appState.displayedISO) }
    private var shutterText: String { ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds) }
    private var evText: String { ParameterScale.formatExposureBias(appState.controlState.exposureBiasEV) }
    private var wbText: String { ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin) }

    private var isoManual: Bool { appState.controlState.isExposureManual }
    private var evManual: Bool { abs(appState.controlState.exposureBiasEV) > 1e-6 }
    private var wbManual: Bool { appState.controlState.whiteBalanceMode == .manual }

    private var isoSegment: some View {
        TelemetrySegmentView(
            label: "ISO",
            value: isoText,
            isPresented: appState.activePanel == .scrubber(.iso),
            isManual: isoManual,
            accessibilityTitle: "ISO",
            accessibilityValue: isoText,
            resetActionName: "Reset ISO to Auto",
            onTap: { appState.togglePanel(.scrubber(.iso)) },
            onReset: { appState.resetParameterToAuto(.iso) }
        )
    }

    private var shutterSegment: some View {
        TelemetrySegmentView(
            label: "S",
            value: shutterText,
            isPresented: appState.activePanel == .scrubber(.shutter),
            isManual: isoManual,
            accessibilityTitle: "Shutter speed",
            accessibilityValue: "\(shutterText) second",
            resetActionName: "Reset shutter to Auto",
            onTap: { appState.togglePanel(.scrubber(.shutter)) },
            onReset: { appState.resetParameterToAuto(.shutter) }
        )
    }

    private var evSegment: some View {
        TelemetrySegmentView(
            label: "EV",
            value: evText,
            isPresented: appState.activePanel == .exposureBias,
            isManual: evManual,
            accessibilityTitle: "Exposure compensation",
            accessibilityValue: "\(evText) EV",
            resetActionName: "Reset exposure compensation",
            onTap: { appState.togglePanel(.exposureBias) },
            onReset: { appState.resetExposureBias() }
        )
    }

    private var whiteBalanceSegment: some View {
        TelemetrySegmentView(
            label: "WB",
            value: wbText,
            isPresented: appState.activePanel == .scrubber(.whiteBalance),
            isManual: wbManual,
            accessibilityTitle: "White balance",
            accessibilityValue: wbText,
            resetActionName: "Reset white balance to Auto",
            onTap: { appState.togglePanel(.scrubber(.whiteBalance)) },
            onReset: { appState.resetParameterToAuto(.whiteBalance) }
        )
    }
}
