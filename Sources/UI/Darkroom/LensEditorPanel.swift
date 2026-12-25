import SwiftUI

/// Lens tab: mount any of the 6 calibrated lenses retroactively, scrub the virtual aperture
/// (`open stop … f/16`), and choose the pipeline mode (`Cinema Full` / `Optical Only` / `Film Only`).
struct LensEditorPanel: View {
    @Bindable var darkroom: DarkroomState

    private let columns = [
        GridItem(.adaptive(minimum: 108), spacing: ThemeTokens.Spacing.sm)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
            lensGrid
            apertureControl
            pipelinePicker
        }
    }

    // MARK: - Lens roster

    private var lensGrid: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("LENS · RETROACTIVE SWAP")
            LazyVGrid(columns: columns, spacing: ThemeTokens.Spacing.sm) {
                ForEach(darkroom.lenses) { lens in
                    lensChip(lens)
                }
            }
        }
    }

    private func lensChip(_ lens: LensProfile) -> some View {
        let isSelected = lens.id == darkroom.selectedLensId
        let focal = lens.equivalentFocalLength35mm.formatted(
            .number.precision(.fractionLength(0)).grouping(.never)
        )
        let caption = "\(focal)mm · \(ParameterScale.formatAperture(lens.defaultAperture))"
        return Button {
            darkroom.selectLens(lens)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(lens.dialName)
                        .font(.footnote.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    Text(lens.formatTag)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.72) : ThemeTokens.tungstenAmber)
                }
                Text(caption)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.obsidian.opacity(0.78) : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .background(
                isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.07),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16), lineWidth: 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(lens.engravingLabel)
        .accessibilityValue("\(focal) millimeter equivalent, \(caption). \(isSelected ? "Selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Aperture

    private var apertureControl: some View {
        let range = darkroom.apertureRange
        let displayed = ParameterScale.formatAperture(darkroom.aperture)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: ThemeTokens.Spacing.sm) {
                sectionTitle("VIRTUAL APERTURE")
                Spacer(minLength: 4)
                Text(displayed)
                    .font(ThemeTokens.monoDigits(.body, weight: .semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Virtual aperture")
            .accessibilityValue(displayed)

            Slider(value: $darkroom.aperture, in: range, step: 0.1)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .accessibilityLabel("Virtual aperture")
                .accessibilityValue(displayed)

            HStack {
                Text(ParameterScale.formatAperture(range.lowerBound))
                Spacer(minLength: 4)
                Text("f/16")
            }
            .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
            .accessibilityHidden(true)
        }
    }

    // MARK: - Pipeline mode

    private var pipelinePicker: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("PIPELINE MODE")
            HStack(spacing: ThemeTokens.Spacing.xs) {
                ForEach(PipelineMode.allCases, id: \.self) { mode in
                    pipelineButton(mode)
                }
            }
        }
    }

    private func pipelineButton(_ mode: PipelineMode) -> some View {
        let isSelected = darkroom.pipelineMode == mode
        return Button {
            darkroom.setPipelineMode(mode)
            if !isSelected {
                HapticsEngine.shared.play(.manualTick)
            }
        } label: {
            Text(mode.displayName)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.07),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16), lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(mode.displayName) pipeline")
        .accessibilityValue(mode.accessibilityDescription)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .accessibilityAddTraits(.isHeader)
    }
}
