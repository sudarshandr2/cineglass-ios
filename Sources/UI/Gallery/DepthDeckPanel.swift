import SwiftUI

/// Gallery Photo Mode `Depth` tab: `Blur | Focus | Depth` sub-pills mapping the canonical optical
/// depth controls — aperture-governed bokeh blur, retroactive focus plane reset, and the metric
/// depth map view + engine readout. Zero dead controls, zero glass chrome.
struct DepthDeckPanel: View {
    enum SubTab: String, CaseIterable, Identifiable {
        case blur
        case focus
        case depth

        var id: String { rawValue }

        var title: String {
            switch self {
            case .blur: "Blur"
            case .focus: "Focus"
            case .depth: "Depth"
            }
        }
    }

    @Bindable var darkroom: DarkroomState

    @State private var subTab: SubTab = .blur

    private var lens: LensProfile? { darkroom.selectedLens }

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            GallerySubTabBar(
                titles: SubTab.allCases.map(\.title),
                selectedIndex: SubTab.allCases.firstIndex(of: subTab) ?? 0
            ) { index in
                let tab = SubTab.allCases[index]
                guard tab != subTab else { return }
                subTab = tab
            }
            content
                .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch subTab {
        case .blur:
            blurContent
        case .focus:
            focusContent
        case .depth:
            depthContent
        }
    }

    // MARK: - Blur

    private var blurContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            GalleryDeckHeaderRow(
                title: "BOKEH BLUR · APERTURE",
                readout: "\(lens?.dialName ?? "None") · \(lens?.formatTag ?? "FF")",
                readoutColor: ThemeTokens.graphite
            )
            GalleryApertureRuler(darkroom: darkroom, showsHeader: false)
            GalleryDeckCaption(text: "Aperture iris — wider stops deepen bokeh; stopping down sharpens depth of field.")
        }
    }

    // MARK: - Focus

    private var focusContent: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            GalleryDeckHeaderRow(
                title: "FOCUS PLANE",
                readout: focusBandText,
                readoutColor: ThemeTokens.boneWhite
            )
            GalleryDeckCaption(text: "Tap the photo to move the optical focus plane.")
            Button {
                darkroom.clearFocusPoint()
            } label: {
                Text("RESET FOCUS")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(darkroom.focusPoint == nil ? ThemeTokens.graphite : ThemeTokens.signalAmber)
                    .padding(.horizontal, ThemeTokens.Spacing.md)
                    .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                    .background(ThemeTokens.tactileKey, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(darkroom.focusPoint == nil)
            .opacity(darkroom.focusPoint == nil ? 0.45 : 1)
            .accessibilityLabel("Reset focus to frame center")
        }
    }

    // MARK: - Depth

    private var depthContent: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            GalleryDeckHeaderRow(
                title: "DEPTH MAP",
                readout: darkroom.depthSourceLabel,
                readoutColor: ThemeTokens.graphite
            )
            HStack(spacing: ThemeTokens.Spacing.sm) {
                GalleryTogglePill(
                    title: darkroom.isDepthMapViewEnabled ? "DEPTH MAP ON" : "DEPTH MAP OFF",
                    isActive: darkroom.isDepthMapViewEnabled,
                    minWidth: 120
                ) {
                    GalleryPhotoActions.toggleDepthMap(darkroom)
                }
                .accessibilityLabel("Depth map view")
                .accessibilityValue(darkroom.isDepthMapViewEnabled ? "On" : "Off")
                Spacer(minLength: 0)
                if DeveloperHUDSetting.isEnabled() {
                    Text(darkroom.liveDepthStatusText)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.66)
                        .accessibilityLabel("Depth engine telemetry")
                        .accessibilityValue(darkroom.liveDepthStatusText)
                }
            }
            GalleryDeckCaption(text: "Shows the refined metric depth map with the active focus-plane band.")
        }
    }

    // MARK: - Helpers

    private var focusBandText: String {
        GalleryPhotoActions.focusBandText(meters: darkroom.depthMapFocusPlaneMeters, empty: "CENTER")
    }
}
