import SwiftUI

/// Minimal read-only Stage 1 telemetry bar: lens engraving, focal mode, zoom, EV100, RAW/DEPTH badges.
struct StageOneTelemetryBar: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text(appState.selectedLens?.engravingLabel ?? "NO LENS")
                    .font(ThemeTokens.monoDigits(.subheadline, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)

                Spacer(minLength: 8)

                Text(focalModeText)
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(appState.controlState.isFocalLengthManual ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        appState.controlState.isFocalLengthManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.14),
                        in: Capsule()
                    )
            }

            HStack(alignment: .top, spacing: 14) {
                TelemetryStat(label: "ZOOM", value: zoomText)
                TelemetryStat(label: "EV100", value: appState.telemetry.ev100.formatted(.number.precision(.fractionLength(2))))
                TelemetryStat(label: "ISO", value: appState.telemetry.iso.formatted(.number.precision(.fractionLength(0))))
                TelemetryStat(label: "SHUTTER", value: shutterText)
            }

            HStack(spacing: 8) {
                SupportBadge(title: "RAW", isSupported: appState.telemetry.rawAvailable)
                SupportBadge(title: "DEPTH", isSupported: appState.telemetry.depthAvailable)
                if let error = appState.cameraError {
                    Text(error.errorDescription ?? "Camera error")
                        .font(ThemeTokens.monoDigits(.caption2))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .lineLimit(2)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(ThemeTokens.obsidian.opacity(0.78))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ThemeTokens.opticalWhite.opacity(0.12), lineWidth: 1)
        }
    }

    private var focalModeText: String {
        let focal = appState.controlState.targetFocalLength35mm.formatted(.number.precision(.fractionLength(0)))
        return appState.controlState.isFocalLengthManual ? "MAN · \(focal)mm" : "AUTO · \(focal)mm"
    }

    private var zoomText: String {
        appState.telemetry.zoomFactor.formatted(.number.precision(.fractionLength(3))) + "×"
    }

    private var shutterText: String {
        let seconds = appState.telemetry.shutterSeconds
        guard seconds > 0 else { return "—" }
        if seconds >= 1 {
            return seconds.formatted(.number.precision(.fractionLength(1))) + "s"
        }
        return "1/\(Int((1.0 / seconds).rounded()))"
    }
}

private struct TelemetryStat: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.65))
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

private struct SupportBadge: View {
    let title: String
    let isSupported: Bool

    var body: some View {
        Text("\(title) \(isSupported ? "ON" : "OFF")")
            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
            .foregroundStyle(isSupported ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.6))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .overlay {
                Capsule()
                    .strokeBorder(
                        (isSupported ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.3)),
                        lineWidth: 1
                    )
            }
    }
}
