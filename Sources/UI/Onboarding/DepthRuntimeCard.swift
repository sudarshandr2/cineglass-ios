import SwiftUI

/// Compact power-user engine block inside the Settings `Advanced` disclosure group.
///
/// * Read-only plan summary line (`tier · active bucket · backend`) for debugging.
/// * Quiet runtime state badge plus load / inference / memory metrics.
/// * **Speed Test** — one synthetic frame through the installed model.
/// * **Unload** — drops the resident model from memory without deleting weights.
struct DepthRuntimeCard: View {
    let installer: ModelInstallerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("Engine")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                statusBadge
            }

            Text(installer.runtimePlanSummary)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.secondaryInk)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .accessibilityLabel("Active engine plan")
                .accessibilityValue(installer.runtimePlanSummary)

            metricsRow

            if let summary = installer.selfTestSummary {
                resultBanner(text: summary, isError: false)
            } else if let error = installer.selfTestErrorMessage {
                resultBanner(text: error, isError: true)
            } else if case .failed(let message) = installer.depthRuntime.loadState {
                resultBanner(text: message, isError: true)
            }

            HStack(spacing: 8) {
                selfTestButton
                unloadButton
            }
        }
        .padding(16)
        .settingsCard()
    }

    // MARK: - Live status

    private var statusBadge: some View {
        Text(statusTitle)
            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(ModelDownloadSheet.Palette.elevated, in: Capsule())
            .overlay {
                Capsule().strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Engine status")
            .accessibilityValue(statusTitle)
    }

    private var statusTitle: String {
        switch installer.depthRuntime.loadState {
        case .unloaded: "Idle"
        case .loading: "Loading…"
        case .loaded: "Ready"
        case .inferring: "Working…"
        case .failed: "Failed"
        }
    }

    // MARK: - Telemetry metrics

    private var metricsRow: some View {
        HStack(spacing: 6) {
            metricTile(title: "LOAD", value: installer.depthRuntime.lastLoadTimeText)
            metricTile(title: "INFERENCE", value: installer.depthRuntime.lastInferenceTimeText)
            metricTile(title: "MEMORY", value: installer.depthRuntime.residentMemoryText)
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ModelDownloadSheet.Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    // MARK: - Self-test result / error

    private func resultBanner(text: String, isError: Bool) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(isError ? ThemeTokens.danger : ThemeTokens.opticalWhite.opacity(0.86))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ModelDownloadSheet.Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isError ? "Speed test failed" : "Speed test result")
            .accessibilityValue(text)
    }

    // MARK: - Actions

    private var selfTestButton: some View {
        Button {
            Task { await installer.runSpeedSelfTest() }
        } label: {
            HStack(spacing: 6) {
                if installer.isRunningSelfTest {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(ThemeTokens.tungstenAmber)
                } else {
                    Image(systemName: "speedometer")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityHidden(true)
                }
                Text("Speed Test")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(ModelDownloadSheet.Palette.elevated, in: Capsule())
            .overlay {
                Capsule().strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isRunningSelfTest || installer.isBusy)
        .opacity(installer.isRunningSelfTest || installer.isBusy ? 0.55 : 1)
        .accessibilityLabel("Run speed test")
        .accessibilityHint("Runs one test frame through the installed model and reports load time, inference time and depth range.")
    }

    private var unloadButton: some View {
        let canUnload = installer.canUnloadModelFromRAM && !installer.isRunningSelfTest
        return Button {
            Task { await installer.unloadModelFromRAM() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "memorychip")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .accessibilityHidden(true)
                Text("Unload")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(canUnload ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(ModelDownloadSheet.Palette.elevated, in: Capsule())
            .overlay {
                Capsule().strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!canUnload)
        .accessibilityLabel("Unload model from memory")
        .accessibilityValue(canUnload ? "Resident model loaded" : "No model in memory")
        .accessibilityHint("Drops the cached model from memory without deleting downloaded weights.")
    }
}
