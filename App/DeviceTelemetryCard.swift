import SwiftUI

/// Live device telemetry card: Metal GPU, physical RAM, and iOS version in SF Mono tabular digits.
struct DeviceTelemetryCard: View {
    let telemetry: CineGlassBootstrapInfo.Telemetry

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("DEVICE TELEMETRY")
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .tracking(1.5)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
                .accessibilityAddTraits(.isHeader)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    TelemetryLabel(text: "METAL GPU")
                    TelemetryValue(text: telemetry.gpuName)
                        .gridColumnAlignment(.trailing)
                }

                GridRow {
                    TelemetryLabel(text: "PHYSICAL RAM")
                    TelemetryValue(text: telemetry.physicalMemoryText)
                        .gridColumnAlignment(.trailing)
                }

                GridRow {
                    TelemetryLabel(text: "iOS")
                    TelemetryValue(text: telemetry.osVersion)
                        .gridColumnAlignment(.trailing)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(ThemeTokens.opticalWhite.opacity(0.06))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(ThemeTokens.opticalWhite.opacity(0.14), lineWidth: 1)
        }
    }
}

private struct TelemetryLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption, weight: .medium))
            .tracking(1.0)
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
    }
}

private struct TelemetryValue: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.callout, weight: .medium))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .multilineTextAlignment(.trailing)
    }
}

#Preview {
    DeviceTelemetryCard(
        telemetry: CineGlassBootstrapInfo.Telemetry(
            gpuName: "Apple A18 Pro GPU",
            physicalMemoryGB: 8,
            osVersion: "18.5"
        )
    )
    .padding()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ThemeTokens.obsidian)
    .preferredColorScheme(.dark)
}
