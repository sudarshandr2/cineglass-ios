import SwiftUI

/// Temporary Stage 9A capture bar (shown until the full Stage 9C Viewfinder redesign).
///
/// Three compact floating glass menus directly below the top bar let you test on device:
/// * the four capture modes (`Process Zero`, `Native Film`, `ProRAW Max`, `Apple Max`),
/// * the dynamic resolutions (`12MP` / `24MP` / `48MP`) valid for the active mode + lens,
/// * every discovered physical lens and its optical crop stops (`13mm`, `24mm`, `28mm`, `35mm`,
///   `48mm`, `100mm`, `200mm` on iPhone 17 Pro Max).
struct Stage9ACaptureBar: View {
    let appState: AppState
    let width: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            modeMenu
            resolutionMenu
            lensMenu
        }
        .frame(width: width, height: 44)
    }

    // MARK: - Capture mode

    private var modeMenu: some View {
        Menu {
            ForEach(CaptureProcessingMode.allCases) { mode in
                Button {
                    appState.setCaptureMode(mode)
                } label: {
                    Text("\(appState.captureMode == mode ? "✓ " : "")\(mode.displayName) · \(mode.badgeLabel)")
                }
            }
        } label: {
            pillLabel(
                title: appState.captureMode.shortLabel,
                systemImage: "camera.filters",
                highlighted: appState.captureMode != .nativeFilm
            )
        }
        .accessibilityLabel("Capture mode")
        .accessibilityValue("\(appState.captureMode.displayName). \(appState.captureMode.accessibilityDescription)")
        .accessibilityHint("Opens the Process Zero, Native Film, ProRAW Max, and Apple Max capture modes.")
    }

    // MARK: - Resolution

    private var resolutionMenu: some View {
        let available = appState.availableResolutionsForCaptureMode
        return Menu {
            if available.isEmpty {
                Text("No resolution available for this mode on this lens")
            } else {
                ForEach(available) { resolution in
                    Button {
                        appState.setCaptureResolution(resolution)
                    } label: {
                        Text("\(appState.effectiveCaptureResolution == resolution ? "✓ " : "")\(resolution.label)")
                    }
                }
            }
        } label: {
            pillLabel(
                title: appState.effectiveCaptureResolutionLabel,
                systemImage: "rectangle.and.text.magnifyingglass",
                highlighted: appState.effectiveCaptureResolution != .mp12
            )
        }
        .accessibilityLabel("Capture resolution")
        .accessibilityValue(appState.effectiveCaptureResolutionLabel)
        .accessibilityHint("Opens the 12, 24, and 48 megapixel choices supported by this mode and lens.")
    }

    // MARK: - Physical lens + crop stop

    private var lensMenu: some View {
        Menu {
            ForEach(appState.physicalLenses) { lens in
                Section(lens.displayName) {
                    ForEach(lens.opticalCropStops) { stop in
                        Button {
                            appState.selectPhysicalLens(lens.id, cropFocalLength35mm: stop.focalLength35mm)
                        } label: {
                            Text("\(stop.label) · \(zoomText(stop.zoomFactor))\(isActive(lens: lens, stop: stop) ? " ✓" : "")")
                        }
                    }
                }
            }
        } label: {
            pillLabel(
                title: appState.activePhysicalLensSummary,
                systemImage: "camera.aperture",
                highlighted: appState.controlState.isFocalLengthManual || (appState.telemetry.zoomFactor > 1.05)
            )
        }
        .accessibilityLabel("Physical camera lens")
        .accessibilityValue(appState.activePhysicalLensSummary)
        .accessibilityHint("Opens every discovered physical lens and its optical crop stops.")
    }

    private func zoomText(_ zoom: Double) -> String {
        zoom.formatted(.number.precision(.fractionLength(zoom == zoom.rounded() ? 0 : 2)).grouping(.never)) + "×"
    }

    private func isActive(lens: PhysicalLensDescriptor, stop: OpticalCropStop) -> Bool {
        guard appState.activePhysicalLensID == lens.id else { return false }
        let zoom = appState.telemetry.zoomFactor
        let focal = lens.nativeFocalLength35mm * max(zoom, 1.0)
        return abs(focal - stop.focalLength35mm) < 0.6
    }

    // MARK: - Pill chrome

    private func pillLabel(title: String, systemImage: String, highlighted: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .accessibilityHidden(true)
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.62)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .heavy))
                .accessibilityHidden(true)
        }
        .foregroundStyle(highlighted ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .cineGlassPill(isActive: highlighted, tone: .control)
        .contentShape(Capsule())
    }
}
