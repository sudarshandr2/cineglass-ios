import SwiftUI

/// Gallery Photo Mode `Depth` tab: `Blur | Focus | Mist | Depth` sub-pills mapping the canonical
/// optical depth controls — aperture-governed bokeh blur, retroactive focus plane reset, physical
/// volumetric mist (Beer-Lambert scene-linear haze) and the metric depth map view + hair-sharp
/// bokeh matte toggle. Zero dead controls, zero glass chrome.
struct DepthDeckPanel: View {
    enum SubTab: String, CaseIterable, Identifiable {
        case blur
        case focus
        case mist
        case depth

        var id: String { rawValue }

        var title: String {
            switch self {
            case .blur: "Blur"
            case .focus: "Focus"
            case .mist: "Mist"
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
        case .mist:
            mistContent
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

    // MARK: - Mist (Stage 13A)

    /// Mist start plane range (meters) and neutral default. The slider maps a normalized 0...1
    /// track through a quadratic curve so 0.5...6.0 m (indoor/street subjects) gets finer control.
    private static let mistStartMinimum: Double = 0.5
    private static let mistStartMaximum: Double = 15.0
    private static let mistStartDefault: Double = 2.0

    private var mistContent: some View {
        let isActive = darkroom.mistDensity > VolumetricMistMath.minimumDensity
        return VStack(alignment: .leading, spacing: 2) {
            GalleryDeckHeaderRow(
                title: "VOLUMETRIC MIST",
                readout: mistReadout,
                readoutColor: isActive ? ThemeTokens.boneWhite : ThemeTokens.graphite
            )
            GalleryProSlider(
                title: "DENSITY",
                valueText: String(format: "%.2f", darkroom.mistDensity),
                value: mistDensityBinding,
                range: 0...1,
                resetValue: 0,
                accessibilityLabel: "Mist density",
                accessibilityHint: "Swipe up or down to set volumetric mist density from zero to one. Double-tap to reset.",
                compact: true
            )
            GalleryProSlider(
                title: "START",
                valueText: String(format: "%.1f m", darkroom.mistStartMeters),
                value: mistStartBinding,
                range: 0...1,
                resetValue: Self.sliderPosition(forMistStart: Self.mistStartDefault),
                accessibilityLabel: "Mist start distance",
                accessibilityHint: "Swipe up or down to set where the mist begins, from 0.5 to 15 meters. Double-tap to reset to 2 meters.",
                compact: true
            )
            GalleryProSlider(
                title: "WARMTH",
                valueText: String(format: "%+.2f", darkroom.mistWarmth),
                value: mistWarmthBinding,
                range: -1...1,
                resetValue: 0,
                accessibilityLabel: "Mist warmth",
                accessibilityHint: "Swipe up or down to shift the mist scatter from cool to warm. Double-tap to reset.",
                compact: true
            )
        }
    }

    private static func mistStart(fromSliderPosition position: Double) -> Double {
        let t = min(max(position.isFinite ? position : 0, 0), 1)
        return mistStartMinimum + (mistStartMaximum - mistStartMinimum) * t * t
    }

    private static func sliderPosition(forMistStart meters: Double) -> Double {
        let clamped = min(max(meters.isFinite ? meters : mistStartDefault, mistStartMinimum), mistStartMaximum)
        return sqrt((clamped - mistStartMinimum) / (mistStartMaximum - mistStartMinimum))
    }

    private var mistReadout: String {
        guard darkroom.mistDensity > VolumetricMistMath.minimumDensity else {
            return String(format: "OFF · START %.1f m", darkroom.mistStartMeters)
        }
        return String(
            format: "%.2f · START %.1f m",
            darkroom.mistDensity,
            darkroom.mistStartMeters
        )
    }

    private var mistDensityBinding: Binding<Double> {
        Binding(
            get: { Double(darkroom.mistDensity) },
            set: { darkroom.mistDensity = Float(min(max($0, 0), 1)) }
        )
    }

    private var mistStartBinding: Binding<Double> {
        Binding(
            get: { Self.sliderPosition(forMistStart: Double(darkroom.mistStartMeters)) },
            set: { darkroom.mistStartMeters = Float(Self.mistStart(fromSliderPosition: $0)) }
        )
    }

    private var mistWarmthBinding: Binding<Double> {
        Binding(
            get: { Double(darkroom.mistWarmth) },
            set: { darkroom.mistWarmth = Float(min(max($0, -1), 1)) }
        )
    }

    // MARK: - Depth

    private var depthContent: some View {
        let hairAvailable = lens != nil
        let hairOn = hairAvailable && darkroom.hairMatteEnabled
        return VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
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
            HStack(spacing: ThemeTokens.Spacing.sm) {
                GalleryTogglePill(
                    title: hairOn ? "HAIR MATTE ON" : "HAIR MATTE OFF",
                    isActive: hairOn,
                    minWidth: 120
                ) {
                    guard hairAvailable else { return }
                    darkroom.hairMatteEnabled.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                .disabled(!hairAvailable)
                .opacity(hairAvailable ? 1 : 0.45)
                .accessibilityLabel("Hair-sharp bokeh matte")
                .accessibilityValue(hairOn ? "On" : "Off")
                .accessibilityHint(
                    hairAvailable
                        ? "Refines hair edges in the depth map before bokeh."
                        : "Requires a mounted lens."
                )
                Spacer(minLength: 0)
                if !hairAvailable {
                    Text("LENS REQUIRED")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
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
