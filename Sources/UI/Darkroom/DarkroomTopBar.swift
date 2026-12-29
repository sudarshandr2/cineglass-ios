import SwiftUI

/// Floating refractive-glass Darkroom top controls: Close (`×`), session title capsule, Compare
/// Split toggle, Depth Map View toggle, Depth Pro 2 model chip (amber dot until installed), and
/// the amber Export CTA. Every control is at least 44 × 44 pt and floats directly over the large
/// photo canvas.
///
/// Stage 9A.2: the top-left session capsule carries concise, non-truncating two-line telemetry
/// (Line 1 `Q 28 · f/1.7`, Line 2 `500T 3513 · Full` / `Optical` / `Film`) so it never clips to
/// `"Cinema Fu…"` / `"Optical O…"` on 393 pt or 430 pt iPhones.
struct DarkroomTopBar: View {
    let darkroom: DarkroomState
    let onClose: () -> Void
    let onCompare: () -> Void
    let onDepthMap: () -> Void
    let onModelStatus: () -> Void
    let onExport: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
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

            Button(action: onDepthMap) {
                Image(systemName: "square.3.layers.3d")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(darkroom.isDepthMapViewEnabled ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .frame(width: 44, height: 44)
                    .cineGlassPill(isActive: darkroom.isDepthMapViewEnabled, tone: .floating)
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!darkroom.hasActiveSession)
            .opacity(darkroom.hasActiveSession ? 1 : 0.45)
            .accessibilityLabel("Depth map view")
            .accessibilityValue(darkroom.isDepthMapViewEnabled ? "On" : "Off")
            .accessibilityHint("Shows the refined metric depth map with the active focus plane band")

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
            ViewThatFits(in: .horizontal) {
                titleLine(titleText)
                titleLine(compactTitleText)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    subtitleLine(subtitleText)
                    subtitleLine("\(compactStockLabel) · \(compactPipelineMode)")
                    subtitleLine(compactPipelineMode)
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .cineGlassPill(tone: .floating)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Darkroom session")
        .accessibilityValue("\(titleText). \(subtitleText)")
    }

    private func titleLine(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
    }

    private func subtitleLine(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
    }

    /// Fallback title when the full lens + aperture line cannot fit on narrow screens.
    private var compactTitleText: String {
        if darkroom.hasActiveSession, let lens = darkroom.selectedLens {
            return lens.dialName
        }
        return darkroom.hasActiveSession ? CameraNoneSelection.displayName : "Darkroom"
    }

    /// Short stock code (`500T` / `Portra` / ...) for narrow top bars.
    private var compactStockLabel: String {
        guard let badge = darkroom.selectedFilmStock?.shortBadge, !badge.isEmpty else {
            return CameraNoneSelection.displayName
        }
        return String(badge.split(separator: " ").first ?? Substring(badge))
    }

    /// Line 1: lens • virtual aperture (e.g. `Q 28 · f/1.7`).
    private var titleText: String {
        if darkroom.hasActiveSession {
            if let lens = darkroom.selectedLens {
                let aperture = ParameterScale.formatAperture(darkroom.aperture)
                return "\(lens.dialName) · \(aperture)"
            }
            return "\(CameraNoneSelection.displayName) · \(ParameterScale.formatAperture(darkroom.aperture))"
        }
        return "Darkroom"
    }

    /// Line 2: capture mode • film stock badge • compact pipeline mode (e.g. `NATIVE FILM · 500T · Full`).
    /// Slice 9D 4-mode rename taxonomy carried into the Darkroom metadata pill.
    private var subtitleText: String {
        guard darkroom.hasActiveSession else { return "Re-creation studio" }
        let stock = darkroom.selectedFilmStock?.shortBadge ?? CameraNoneSelection.displayName
        if let mode = darkroom.cameraMode {
            return "\(mode.shortLabel) · \(stock) · \(compactPipelineMode)"
        }
        if let mode = darkroom.captureMode {
            return "\(CameraMode(legacyProcessingMode: mode).shortLabel) · \(stock) · \(compactPipelineMode)"
        }
        return "\(stock) · \(compactPipelineMode)"
    }

    /// Concise pipeline label that always fits the session pill on 393 pt and 430 pt iPhones.
    private var compactPipelineMode: String {
        switch darkroom.pipelineMode {
        case .cinemaFull: "Full"
        case .opticalOnly: "Optical"
        case .filmOnly: "Film"
        }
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
            .padding(.horizontal, hidesLabel ? 12 : 10)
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
