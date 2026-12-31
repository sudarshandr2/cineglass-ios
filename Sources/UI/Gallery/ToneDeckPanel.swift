import SwiftUI

/// Gallery Photo Mode `Tone` tab: `Chroma | Swirl | Tone` sub-pills mapping the canonical lens
/// character and Film Lab tone controls — chromatic aberration / Petzval swirl via the physical
/// aperture stop, and real tone controls (manual negative EV, print contrast, fade overrides).
struct ToneDeckPanel: View {
    enum SubTab: String, CaseIterable, Identifiable {
        case chroma
        case swirl
        case tone

        var id: String { rawValue }

        var title: String {
            switch self {
            case .chroma: "Chroma"
            case .swirl: "Swirl"
            case .tone: "Tone"
            }
        }
    }

    private enum ToneControl: String, CaseIterable, Identifiable {
        case exposure
        case contrast
        case fade

        var id: String { rawValue }

        var title: String {
            switch self {
            case .exposure: "EV"
            case .contrast: "Contrast"
            case .fade: "Fade"
            }
        }
    }

    @Bindable var darkroom: DarkroomState

    @State private var subTab: SubTab = .tone
    @State private var toneControl: ToneControl = .exposure

    private var lens: LensProfile? { darkroom.selectedLens }

    private var character: LensCharacterOverrides {
        lens?.characterOverrides ?? LensCharacterOverrides()
    }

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
                .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch subTab {
        case .chroma:
            chromaContent
        case .swirl:
            swirlContent
        case .tone:
            toneContent
        }
    }

    // MARK: - Chroma

    private var chromaContent: some View {
        let fringing = Int(character.resolvedFringing.rounded())
        let lateral = (lens?.opticalPSF.lateralCACornerPx ?? 0)
            .formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return VStack(alignment: .leading, spacing: 0) {
            GalleryDeckHeaderRow(
                title: "CHROMATIC ABERRATION · APERTURE STOP",
                readout: "FRINGING \(fringing) · CA \(lateral) PX",
                readoutColor: ThemeTokens.graphite
            )
            GalleryApertureRuler(darkroom: darkroom, showsHeader: false)
            GalleryDeckCaption(text: "Stopping down clips marginal rays to suppress axial and lateral chromatic fringing; native LoCA/CA is set by the mounted lens profile.")
        }
    }

    // MARK: - Swirl

    private var swirlContent: some View {
        let characterValue = Int(character.resolvedCharacter.rounded())
        let coma = lens?.psfShape?.front.comaGain ?? lens?.opticalPSF.comaStrength ?? 0
        let comaText = coma.formatted(.number.precision(.fractionLength(2)).grouping(.never))
        return VStack(alignment: .leading, spacing: 0) {
            GalleryDeckHeaderRow(
                title: "SWIRL · PETZVAL APERTURE STOP",
                readout: "CHARACTER \(characterValue) · COMA \(comaText)",
                readoutColor: ThemeTokens.graphite
            )
            GalleryApertureRuler(darkroom: darkroom, showsHeader: false)
            GalleryDeckCaption(text: "Wider stops reveal coma and Petzval field falloff; stopping down tames swirl and tightens field curvature.")
        }
    }

    // MARK: - Tone

    private var toneContent: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            GallerySubTabBar(
                titles: ToneControl.allCases.map(\.title),
                selectedIndex: ToneControl.allCases.firstIndex(of: toneControl) ?? 0
            ) { index in
                toneControl = ToneControl.allCases[index]
            }
            switch toneControl {
            case .exposure:
                exposureControl
            case .contrast:
                contrastControl
            case .fade:
                fadeControl
            }
        }
    }

    private var exposureControl: some View {
        VStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("NEGATIVE EV")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                Spacer(minLength: 4)
                Text(ParameterScale.formatExposureBias(darkroom.negativeExposureEV))
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .contentTransition(.numericText())
                GalleryTogglePill(
                    title: darkroom.negativeExposureIsManual ? "MAN" : "AUTO",
                    isActive: darkroom.negativeExposureIsManual
                ) {
                    darkroom.negativeExposureIsManual.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                .accessibilityLabel("Manual negative exposure")
                .accessibilityValue(darkroom.negativeExposureIsManual ? "On" : "Automatic")
            }
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            PrecisionRulerScrubber(
                scale: .negativeExposureEV,
                stepIndex: ParameterScale.negativeExposureEV.index(nearestTo: darkroom.negativeExposureEV),
                title: "Negative exposure",
                hint: "Swipe left or right to set the manual negative exposure from minus three to plus three stops.",
                onStepChange: { index in
                    let next = ParameterScale.negativeExposureEV.values[index]
                    if abs(darkroom.negativeExposureEV - next) > 1e-6 || !darkroom.negativeExposureIsManual {
                        darkroom.negativeExposureIsManual = true
                        darkroom.negativeExposureEV = next
                        darkroom.haptics.play(.manualTick)
                    }
                }
            )
            .opacity(darkroom.negativeExposureIsManual ? 1 : 0.55)
        }
    }

    private var contrastControl: some View {
        VStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("PRINT CONTRAST")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                Spacer(minLength: 4)
                Text(darkroom.printContrast.formatted(.number.precision(.fractionLength(2)).grouping(.never)))
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .contentTransition(.numericText())
                GalleryTogglePill(
                    title: darkroom.printContrastIsManual ? "MAN" : "AUTO",
                    isActive: darkroom.printContrastIsManual
                ) {
                    darkroom.printContrastIsManual.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                .accessibilityLabel("Manual print contrast")
                .accessibilityValue(darkroom.printContrastIsManual ? "On" : "Automatic")
            }
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            PrecisionRulerScrubber(
                scale: .printContrast,
                stepIndex: ParameterScale.printContrast.index(nearestTo: darkroom.printContrast),
                title: "Print contrast",
                hint: "Swipe left or right to set the manual print contrast from 0.50 to 1.50.",
                onStepChange: { index in
                    let next = ParameterScale.printContrast.values[index]
                    if abs(darkroom.printContrast - next) > 1e-6 || !darkroom.printContrastIsManual {
                        darkroom.printContrastIsManual = true
                        darkroom.printContrast = next
                        darkroom.haptics.play(.manualTick)
                    }
                }
            )
            .opacity(darkroom.printContrastIsManual ? 1 : 0.55)
        }
    }

    private var fadeControl: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                GalleryTogglePill(title: "NEGATIVE FADE", isActive: darkroom.negativeFadeEnabled, minWidth: 0) {
                    darkroom.negativeFadeEnabled.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                GalleryTogglePill(title: "PRINT FADE", isActive: darkroom.printFadeEnabled, minWidth: 0) {
                    darkroom.printFadeEnabled.toggle()
                    darkroom.haptics.play(.manualTick)
                }
                Spacer(minLength: 0)
            }
            GalleryDeckCaption(text: "Fade emulation follows the stock profile unless overridden here.")
        }
    }
}
