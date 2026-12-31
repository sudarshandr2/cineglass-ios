import SwiftUI

/// Single 44 pt top instrument bar shared by Portrait and Landscape:
/// * **Left:** compact matte `[ Film | Normal ]` segmented switch inside a `recessedWell` capsule
///   (`tactileKey` active thumb, subtle `signalAmber` dot + text on Film, `boneWhite` on Normal).
/// * **Center:** tappable optical format key (`12MP · 3:2`) opening the compact resolution/aspect
///   popover.
/// * **Right:** quiet 44 pt `HDR` gain map toggle pill, then 44 × 44 pt Flash and Settings matte
///   icon keys.
struct ViewfinderTopBar: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let isDepthModelReady: Bool
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            modeSwitch
                .viewfinderPlacement(layout.modeSwitch)

            formatButton
                .viewfinderPlacement(layout.formatPickerPill)

            hdrButton
                .viewfinderPlacement(layout.hdrToggle)

            flashButton
                .viewfinderPlacement(layout.flashButton)

            settingsButton
                .viewfinderPlacement(layout.settingsButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - [ Film | Normal ] segmented switch

    private var modeSwitch: some View {
        HStack(spacing: 0) {
            modeSegment(.film)
            modeSegment(.normal)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.recessedWell, in: Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: appState.cameraMode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera mode")
    }

    private func modeSegment(_ mode: CameraMode) -> some View {
        let isSelected = appState.cameraMode == mode
        let isFilm = mode == .film
        return Button {
            appState.setCameraMode(mode)
        } label: {
            HStack(spacing: ThemeTokens.Spacing.xs) {
                if isFilm && isSelected {
                    Circle()
                        .fill(ThemeTokens.signalAmber)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
                Text(mode.displayName)
                    .font(.system(.footnote, design: .default, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .foregroundStyle(segmentTextColor(isSelected: isSelected, isFilm: isFilm))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isSelected {
                    Capsule()
                        .fill(ThemeTokens.tactileKey)
                        .padding(2)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mode.displayName) mode")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func segmentTextColor(isSelected: Bool, isFilm: Bool) -> Color {
        guard isSelected else { return ThemeTokens.graphite }
        return isFilm ? ThemeTokens.signalAmber : ThemeTokens.boneWhite
    }

    // MARK: - Center optical format key

    private var formatButton: some View {
        let isPresented = appState.activePanel == .format
        return Button {
            appState.togglePanel(.format)
        } label: {
            HStack(spacing: ThemeTokens.Spacing.xs) {
                Text("\(appState.effectiveCaptureResolutionLabel) · \(aspectCaption)")
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(isPresented ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .contentTransition(.numericText())
                Image(systemName: isPresented ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(ThemeTokens.graphite)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isPresented)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Format and aspect ratio")
        .accessibilityValue("\(appState.cameraMode.displayName), \(appState.effectiveCaptureResolutionLabel), \(aspectAccessibilityName)")
        .accessibilityHint("Opens resolution and aspect ratio options.")
        .accessibilityAddTraits(isPresented ? [.isSelected] : [])
    }

    private var aspectCaption: String {
        appState.selectedAspectRatio == .native
            ? appState.activeLensNativeGuide
            : appState.selectedAspectRatio.label
    }

    private var aspectAccessibilityName: String {
        appState.selectedAspectRatio == .native
            ? "lens native \(appState.activeLensNativeGuide)"
            : appState.selectedAspectRatio.accessibilityName
    }

    // MARK: - Stage 13A HDR gain map toggle pill

    private var hdrButton: some View {
        let isOn = appState.proOpticsSettings.hdrGainMapEnabled
        return Button {
            appState.toggleHDRGainMap()
        } label: {
            Text("HDR")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(isOn ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ramsTile(
                    cornerRadius: ThemeTokens.Radius.key,
                    fill: isOn ? ThemeTokens.tactileKey : Color.clear,
                    isActive: isOn,
                    showsHairline: false
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("HDR gain map")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("Embeds an ISO 21496-1 HDR gain map in exported photos.")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }

    // MARK: - Flash & Settings keys

    private var flashButton: some View {
        let mode = appState.flashMode
        let manualExposureConflict = mode != .off && appState.controlState.isExposureManual
        let value = manualExposureConflict
            ? "\(mode.accessibilityLabel), unavailable in Manual exposure"
            : mode.accessibilityLabel
        let hint = manualExposureConflict
            ? "Cycles flash off, auto, and on. Hardware flash is unavailable while Manual exposure is active."
            : "Cycles flash off, auto, and on."
        return RamsIconButton(
            label: "Flash",
            value: value,
            hint: hint,
            size: layout.flashButton.width,
            isActive: mode.isActive,
            isDimmed: mode == .off,
            showsActiveBorder: true,
            action: { appState.cycleFlashMode() }
        ) {
            Image(systemName: flashSymbol(for: mode))
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
        }
    }

    private func flashSymbol(for mode: CameraFlashMode) -> String {
        switch mode {
        case .off: "bolt.slash"
        case .auto: "bolt.badge.a"
        case .on: "bolt"
        }
    }

    private var settingsButton: some View {
        RamsIconButton(
            label: "Settings",
            value: isDepthModelReady ? "Depth Pro 2 installed" : "Depth Pro 2 not installed",
            hint: "Opens settings.",
            size: layout.settingsButton.width,
            isActive: false,
            showsAmberDot: !isDepthModelReady,
            showsActiveBorder: false,
            action: onOpenSettings
        ) {
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .semibold))
        }
    }
}
