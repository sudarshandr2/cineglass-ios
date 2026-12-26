import SwiftUI

/// Darkroom optical character tab (`BLUR` / `CHROMA` / `SWIRL` / `SHAPE`, Stage 9B-Fix-1C).
///
/// The optical pipeline's chromatic fringing, swirl/coma character and blade/cat's-eye geometry
/// are physical properties of the mounted `LensProfile`; the one live, editable optical parameter
/// in `DarkroomState` is the iris aperture, which physically governs all four phenomena (bokeh
/// CoC blur, marginal-ray chroma, coma/Petzval falloff, and iris/cat's-eye shape). Each tab
/// therefore renders a single-row slider bound directly to `darkroom.aperture` plus the mounted
/// lens's native readout — real render changes only, zero dead sliders.
struct DarkroomOpticalTabPanel: View {
    @Bindable var darkroom: DarkroomState
    let tab: DarkroomTab

    private var lens: LensProfile? { darkroom.selectedLens }

    private var character: LensCharacterOverrides {
        lens?.characterOverrides ?? LensCharacterOverrides()
    }

    private var apertureText: String {
        ParameterScale.formatAperture(darkroom.aperture)
    }

    var body: some View {
        let config = presentation
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(config.headline)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text(config.nativeReadout)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            HStack(spacing: 8) {
                Text(apertureText)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 46, alignment: .leading)
                    .contentTransition(.numericText())
                Slider(value: $darkroom.aperture, in: darkroom.apertureRange, step: 0.1)
                    .tint(ThemeTokens.tungstenAmber)
                    .frame(minHeight: 44)
                    .accessibilityLabel(config.sliderLabel)
                    .accessibilityValue(apertureText)
            }
            Text(config.caption)
                .font(.caption2)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .lineLimit(2)
                .minimumScaleFactor(0.78)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    // MARK: - Per-tab copy & native lens readout

    private struct Presentation {
        let headline: String
        let nativeReadout: String
        let sliderLabel: String
        let caption: String
    }

    private var presentation: Presentation {
        switch tab {
        case .chroma:
            let fringing = Int(character.resolvedFringing.rounded())
            let lateral = (lens?.opticalPSF.lateralCACornerPx ?? 0)
                .formatted(.number.precision(.fractionLength(1)).grouping(.never))
            return Presentation(
                headline: "CHROMATIC ABERRATION · APERTURE STOP",
                nativeReadout: "NATIVE FRINGING \(fringing) · CA \(lateral) PX",
                sliderLabel: "Chromatic aperture stop",
                caption: "Stopping down clips marginal rays to suppress axial and lateral chromatic fringing; native LoCA/CA is set by the mounted lens profile."
            )
        case .swirl:
            let characterValue = Int(character.resolvedCharacter.rounded())
            let coma = lens?.psfShape?.front.comaGain ?? lens?.opticalPSF.comaStrength ?? 0
            let comaText = coma.formatted(.number.precision(.fractionLength(2)).grouping(.never))
            return Presentation(
                headline: "SWIRL · PETZVAL APERTURE STOP",
                nativeReadout: "CHARACTER \(characterValue) · COMA \(comaText)",
                sliderLabel: "Swirl aperture stop",
                caption: "Wider stops reveal coma and Petzval field falloff; stopping down tames swirl and tightens field curvature."
            )
        case .shape:
            let blades = lens?.bladeCount ?? 9
            let badge = lens?.formatTag ?? "FF"
            return Presentation(
                headline: "APERTURE SHAPE · IRIS STOP",
                nativeReadout: "\(blades) BLADES · \(badge)",
                sliderLabel: "Aperture shape iris stop",
                caption: "Iris diameter shapes specular bokeh and cat's-eye clipping; stop down for rounder highlights. Blade count is set by the lens."
            )
        case .blur, .presets, .film, .lens:
            let lensName = lens?.dialName ?? "No lens"
            return Presentation(
                headline: "BOKEH BLUR · APERTURE",
                nativeReadout: "\(lensName) · \(lens?.formatTag ?? "FF")",
                sliderLabel: "Bokeh aperture",
                caption: "Aperture iris — wider stops deepen bokeh CoC and background defocus; stopping down sharpens depth of field."
            )
        }
    }
}
