import SwiftUI

/// Darkroom top bar: Close, session title (lens engraving · aperture · film stock), Compare
/// toggle, Depth Pro 2 model status button, and Export to Photos. Every control is ≥ 44 × 44 pt.
struct DarkroomTopBar: View {
    let darkroom: DarkroomState
    let onClose: () -> Void
    let onCompare: () -> Void
    let onModelStatus: () -> Void
    let onExport: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: ThemeTokens.Spacing.xs) {
            iconButton(
                systemImage: "xmark",
                label: "Close Darkroom",
                isActive: false,
                action: onClose
            )

            titleBlock
                .frame(maxWidth: .infinity, alignment: .leading)

            iconButton(
                systemImage: "rectangle.split.2x1",
                label: "Compare before and after",
                value: darkroom.isCompareEnabled ? "On" : "Off",
                isActive: darkroom.isCompareEnabled,
                isEnabled: darkroom.hasActiveSession,
                action: onCompare
            )

            modelStatusButton

            exportButton
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, ThemeTokens.Spacing.xs)
    }

    // MARK: - Title

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(titleText)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(subtitleText)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Darkroom session")
        .accessibilityValue("\(titleText). \(subtitleText)")
    }

    private var titleText: String {
        if darkroom.hasActiveSession, let lens = darkroom.selectedLens {
            return lens.engravingLabel
        }
        return "Darkroom"
    }

    private var subtitleText: String {
        guard darkroom.hasActiveSession else { return "Re-creation studio" }
        let aperture = ParameterScale.formatAperture(darkroom.aperture)
        let stock = darkroom.selectedFilmStock?.shortBadge ?? "Film V2"
        let mode = darkroom.pipelineMode.displayName
        return "\(aperture) · \(stock) · \(mode)"
    }

    // MARK: - Controls

    private func iconButton(
        systemImage: String,
        label: String,
        value: String? = nil,
        isActive: Bool,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(iconColor(isActive: isActive, isEnabled: isEnabled))
                .frame(width: 44, height: 44)
                .cineGlassPill(isActive: isActive)
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
    }

    private var modelStatusButton: some View {
        Button(action: onModelStatus) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "cpu")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(modelTint)
                    .frame(width: 44, height: 44)
                    .cineGlassPill(isActive: !darkroom.modelInstaller.isReady)
                    .contentShape(Circle())
                Circle()
                    .fill(modelTint)
                    .frame(width: 8, height: 8)
                    .overlay { Circle().strokeBorder(ThemeTokens.obsidian, lineWidth: 1.5) }
                    .offset(x: -5, y: 5)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Depth model status")
        .accessibilityValue(darkroom.modelInstaller.statusTitle)
    }

    private var exportButton: some View {
        let enabled = darkroom.canExport
        return Button(action: onExport) {
            HStack(spacing: 5) {
                if darkroom.isExporting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ThemeTokens.obsidian)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.footnote.weight(.bold))
                }
                if !dynamicTypeSize.isAccessibilitySize {
                    Text("Export")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(enabled ? ThemeTokens.obsidian : ThemeTokens.secondaryInk)
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 12 : 14)
            .frame(minWidth: 44, minHeight: 44)
            .background(
                enabled ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.08),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    enabled ? ThemeTokens.tungstenAmber : ThemeTokens.hairline,
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!enabled)
        .accessibilityLabel(darkroom.isExporting ? "Exporting to Photos" : "Export to Photos")
        .accessibilityHint("Renders at full resolution through all 23 optical stages and Film V2, then saves to Photos")
    }

    private var modelTint: Color {
        darkroom.modelInstaller.isReady ? ThemeTokens.success : ThemeTokens.tungstenAmber
    }

    private func iconColor(isActive: Bool, isEnabled: Bool) -> Color {
        guard isEnabled else { return ThemeTokens.secondaryInk }
        return isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite
    }
}
