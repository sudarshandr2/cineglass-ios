import SwiftUI

/// Quick Live Depth toggle in the shutter dock: aperture/depth glyph with a `signalAmber` dot when
/// Live Depth is rendering, `graphite` glyph when off. Toggles cleanly between `Off` and the
/// user's last selected Live Depth engine (strict no-fallback gating preserved); when the selected
/// engine is not ready it opens Settings so the user can install or choose an engine.
struct LiveDepthToggleButton: View {
    let appState: AppState
    let installer: ModelInstallerModel
    var size: CGFloat = ThemeTokens.Layout.minTouchTarget
    let onOpenSettings: () -> Void

    var body: some View {
        let isOn = appState.liveDepth.mode != .off
        RamsIconButton(
            label: "Live Depth",
            value: isOn ? "On, \(appState.liveDepth.mode.shortLabel)" : "Off",
            hint: isOn
                ? "Turns the live depth preview off."
                : "Turns on your selected live depth engine.",
            size: size,
            isActive: false,
            isDimmed: !isOn,
            showsAmberDot: isOn,
            showsActiveBorder: false,
            action: toggle
        ) {
            Image(systemName: "camera.aperture")
                .font(.system(size: size * 0.38, weight: .semibold))
        }
    }

    private func toggle() {
        if appState.liveDepth.mode != .off {
            Task { await installer.requestLiveDepthMode(.off) }
            return
        }
        let preferred = LiveDepthQuickPreference.load()
        if isReady(preferred) {
            Task { await installer.requestLiveDepthMode(preferred) }
        } else {
            onOpenSettings()
        }
    }

    private func isReady(_ approach: LiveDepthApproach) -> Bool {
        switch approach {
        case .off:
            return false
        case .depthPro2S:
            return installer.installedTiers.contains(.s)
        case .compactDepthPro2S:
            return installer.isCompactLiveModelInstalled
        case .hardwareDepth:
            return CameraActor.hardwareDepthDeviceAvailable() && appState.liveDepth.hardwareFormatCompatible
        }
    }
}
