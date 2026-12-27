import SwiftUI
import UIKit

/// Stage 9C minimal upfront permission gate shown on launch while Camera / Photos Read-Write
/// access is `.notDetermined`, or when Camera access was denied/restricted (with a Settings link).
/// Matte Obsidian canvas, ≥ 44 pt targets, token contrast, safe-area respecting, zero motion.
struct PermissionGateView: View {
    let gate: CameraPermissionGate
    let onRetry: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            ThemeTokens.obsidian
                .ignoresSafeArea()
            VStack(spacing: ThemeTokens.Spacing.lg) {
                header
                statusCard
                actions
            }
            .padding(.horizontal, ThemeTokens.Spacing.lg)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera and Photos permissions")
    }

    private var header: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            Image(systemName: gate.showsSettingsLink ? "camera.fill" : "lock.shield")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)
            Text("CINE GLASS")
                .font(ThemeTokens.monoDigits(.title3, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .accessibilityAddTraits(.isHeader)
            Text("Camera & Photos access")
                .font(.subheadline)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            Text(messageText)
                .font(.callout)
                .foregroundStyle(ThemeTokens.opticalWhite)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            if let label = gate.currentRequestLabel {
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ThemeTokens.tungstenAmber)
                    Text(label)
                        .font(ThemeTokens.monoDigits(.footnote, weight: .medium))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
            }
            VStack(alignment: .leading, spacing: 4) {
                statusRow(title: "CAMERA", value: gate.cameraStatusLabel)
                statusRow(title: "PHOTOS", value: gate.photosStatusLabel)
            }
            .padding(.top, ThemeTokens.Spacing.xs)
        }
        .padding(ThemeTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private func statusRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.75))
            Spacer(minLength: 8)
            Text(value.uppercased())
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actions: some View {
        if gate.showsSettingsLink {
            VStack(spacing: ThemeTokens.Spacing.sm) {
                Button(action: openSettings) {
                    Text("OPEN SETTINGS")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(ThemeTokens.obsidian)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Open Settings")
                .accessibilityHint("Enable Camera access for CineGlass, then return to the app")
                Button(action: onRetry) {
                    Text("CHECK AGAIN")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(
                            Color.white.opacity(0.08),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Check camera permission again")
            }
        } else if !gate.currentRequestLabel.isNilOrEmpty {
            Text("CineGlass requests Camera first, then Photos, before opening the live viewfinder.")
                .font(.caption)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.center)
        }
    }

    private var messageText: String {
        switch gate.stage {
        case .cameraDenied:
            "Camera access is required to shoot. Enable Camera for CineGlass in Settings, then tap Check Again."
        case .cameraRestricted:
            "Camera access is restricted on this device. Check Screen Time / device restrictions, then try again."
        case .requesting:
            "CineGlass needs Camera access to shoot and Photos access to save your film renders. Both are requested once, upfront."
        case .ready:
            "Ready."
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}
