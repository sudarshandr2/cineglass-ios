import SwiftUI

/// Floating refractive-glass Darkroom top controls: Close (`×`), session title capsule, Compare
/// Split toggle, Depth Pro 2 model chip (amber dot until installed), and the amber Export CTA.
/// Every control is at least 44 × 44 pt and floats directly over the large photo canvas.
struct DarkroomTopBar: View {
    let darkroom: DarkroomState
    let onClose: () -> Void
    let onCompare: () -> Void
    let onModelStatus: () -> Void
    let onExport: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: 44, height: 44)
                    .cineGlassPill(tone: .floating)
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close Darkroom")

            titleChip
                .frame(maxWidth: .infinity)

            Button(action: onCompare) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(darkroom.isCompareEnabled ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .frame(width: 44, height: 44)
                    .cineGlassPill(isActive: darkroom.isCompareEnabled, tone: .floating)
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!darkroom.hasActiveSession)
            .opacity(darkroom.hasActiveSession ? 1 : 0.45)
            .accessibilityLabel("Compare before and after")
            .accessibilityValue(darkroom.isCompareEnabled ? "On" : "Off")

            Button(action: onModelStatus) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "cpu")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .frame(width: 44, height: 44)
                        .cineGlassPill(tone: .floating)
                    if !darkroom.modelInstaller.isReady {
                        Circle()
                            .fill(ThemeTokens.tungstenAmber)
                            .frame(width: 9, height: 9)
                            .overlay {
                                Circle().strokeBorder(ThemeTokens.obsidian.opacity(0.85), lineWidth: 1.5)
                            }
                            .offset(x: -5, y: 5)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Depth model status")
            .accessibilityValue(darkroom.modelInstaller.statusTitle)

            exportButton
        }
    }

    // MARK: - Title

    private var titleChip: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(titleText)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.66)
            if !dynamicTypeSize.isAccessibilitySize {
                Text(subtitleText)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .cineGlassPill(tone: .floating)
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

    // MARK: - Export CTA

    private var exportButton: some View {
        let enabled = darkroom.canExport
        let hidesLabel = dynamicTypeSize.isAccessibilitySize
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
                if !hidesLabel {
                    Text("Export")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(enabled ? ThemeTokens.obsidian : ThemeTokens.opticalWhite.opacity(0.62))
            .padding(.horizontal, hidesLabel ? 12 : 14)
            .frame(minWidth: 44, minHeight: 44)
            .background {
                if enabled {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [ThemeTokens.tungstenAmber, Color(red: 0.92, green: 0.60, blue: 0.11)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.35), radius: 8, y: 3)
                } else {
                    Capsule().fill(Color.white.opacity(0.08))
                }
            }
            .overlay {
                Capsule().strokeBorder(
                    enabled ? Color.white.opacity(0.32) : Color.white.opacity(0.16),
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!enabled)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(darkroom.isExporting ? "Exporting to Photos" : "Export to Photos")
        .accessibilityHint("Renders at full resolution through all 23 optical stages and Film V2, then saves to Photos")
    }
}
