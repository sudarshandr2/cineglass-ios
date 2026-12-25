import SwiftUI

/// Live Runtime Status & Controls Card at the top of `ModelDownloadSheet`.
///
/// * Live status badge (`Loaded in RAM` / `Unloaded` / `Loading…` / `Inferring…` / `Failed`).
/// * Active tier + resolution + backend (`S · 640×360 · GPU`).
/// * Last load time, last inference time, and Apple-table resident memory estimate.
/// * **Run Speed Self-Test** — one synthetic frame through the installed model, reporting
///   `Load: X ms · Inference: Y ms · Depth range: Z m` (or the exact error).
/// * **Unload from RAM** — drops the resident `MLModel` immediately without deleting weights.
struct DepthRuntimeCard: View {
    let installer: ModelInstallerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                Text("LIVE ENGINE RUNTIME")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                statusBadge
            }

            Text(installer.runtimePlanSummary)
                .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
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
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(
            cornerRadius: 24,
            tone: .canvas,
            isActive: installer.depthRuntime.loadState.isResident
        )
    }

    // MARK: - Live status

    private var statusBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusTint)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(installer.runtimeBadgeTitle)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(statusTint)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(statusTint.opacity(0.14), in: Capsule())
        .overlay {
            Capsule().strokeBorder(statusTint.opacity(0.55), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Engine runtime status")
        .accessibilityValue(installer.runtimeBadgeTitle)
    }

    private var statusTint: Color {
        switch installer.depthRuntime.loadState {
        case .loaded:
            ThemeTokens.success
        case .loading, .inferring:
            ThemeTokens.tungstenAmber
        case .failed:
            ThemeTokens.danger
        case .unloaded:
            ThemeTokens.secondaryInk
        }
    }

    // MARK: - Telemetry metrics

    private var metricsRow: some View {
        HStack(spacing: 6) {
            metricTile(title: "LOAD", value: installer.depthRuntime.lastLoadTimeText)
            metricTile(title: "INFERENCE", value: installer.depthRuntime.lastInferenceTimeText)
            metricTile(title: "RAM", value: installer.depthRuntime.residentMemoryText)
        }
    }

    private func metricTile(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    // MARK: - Self-test result / error

    private func resultBanner(text: String, isError: Bool) -> some View {
        let tint = isError ? ThemeTokens.danger : ThemeTokens.tungstenAmber
        return Text(text)
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(isError ? ThemeTokens.opticalWhite : ThemeTokens.tungstenAmber)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(tint.opacity(0.55), lineWidth: 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isError ? "Self-test failed" : "Self-test result")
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
                        .accessibilityHidden(true)
                }
                Text("RUN SPEED SELF-TEST")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(ThemeTokens.tungstenAmber.opacity(0.14), in: Capsule())
            .overlay {
                Capsule().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.72), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isRunningSelfTest || installer.isBusy)
        .opacity(installer.isRunningSelfTest || installer.isBusy ? 0.58 : 1)
        .accessibilityLabel("Run Depth Pro 2 speed self-test")
        .accessibilityHint("Runs one synthetic frame through the installed model on the CoreML worker queue and reports load time, inference time, and depth range.")
    }

    private var unloadButton: some View {
        let canUnload = installer.canUnloadModelFromRAM && !installer.isRunningSelfTest
        return Button {
            Task { await installer.unloadModelFromRAM() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "memorychip")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
                Text("UNLOAD FROM RAM")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .foregroundStyle(canUnload ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.5))
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(Color.white.opacity(canUnload ? 0.08 : 0.04), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(canUnload ? 0.28 : 0.12), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!canUnload)
        .accessibilityLabel("Unload Depth Pro 2 from RAM")
        .accessibilityValue(canUnload ? "Resident model loaded" : "No model in RAM")
        .accessibilityHint("Drops the cached CoreML model from memory without deleting downloaded weights.")
    }
}
