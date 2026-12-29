import SwiftUI

/// Darkroom `LENS` tab (Stage 9B-Fix-1C): horizontal swipeable 26-lens `LensBarrelIcon` cards
/// (widest lens first) showing model name, focal length, and max `f/` stop, auto-centering the
/// active lens, above a compact single-row virtual aperture slider and pipeline-mode menu.
/// (No tall stacked vertical list.)
struct LensEditorPanel: View {
    @Bindable var darkroom: DarkroomState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cellWidth: CGFloat = 104
    private let cardHeight: CGFloat = 82

    private var orderedLenses: [LensProfile] {
        darkroom.lensCatalog.sorted { lhs, rhs in
            if lhs.equivalentFocalLength35mm != rhs.equivalentFocalLength35mm {
                return lhs.equivalentFocalLength35mm < rhs.equivalentFocalLength35mm
            }
            return lhs.id < rhs.id
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            lensStrip
            controlsRow
        }
    }

    // MARK: - Horizontal lens barrel strip

    @ViewBuilder
    private var lensStrip: some View {
        if orderedLenses.isEmpty {
            Text("No lens profiles bundled.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .leading)
        } else {
            GeometryReader { proxy in
                let sideInset = max((proxy.size.width - cellWidth) / 2, 0)
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Color.clear
                                .frame(width: sideInset, height: 1)
                                .id("lens-card-leading")
                            noneLensCard
                                .id(CameraNoneSelection.id)
                            ForEach(orderedLenses) { lens in
                                lensCard(lens)
                                    .id(lens.id)
                            }
                            Color.clear
                                .frame(width: sideInset, height: 1)
                                .id("lens-card-trailing")
                        }
                        .frame(height: proxy.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onAppear {
                        scrollToSelected(reader, animated: false)
                    }
                    .onChange(of: darkroom.selectedLensId) { _, _ in
                        scrollToSelected(reader, animated: true)
                    }
                }
            }
            .frame(height: cardHeight)
        }
    }

    private func lensCard(_ lens: LensProfile) -> some View {
        let style = LensBarrelStyle.style(for: lens)
        let isSelected = lens.id == darkroom.selectedLensId
        return Button {
            darkroom.selectLens(lens)
        } label: {
            VStack(spacing: 2) {
                LensBarrelIcon(style: style, size: CGSize(width: 76, height: 34))
                HStack(spacing: 4) {
                    Text(style.focalLabel)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    Text(style.maxApertureLabel)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .opacity(0.84)
                }
                .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                .lineLimit(1)
                Text(style.shortName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: cellWidth, height: cardHeight)
            .background(
                isSelected ? Color.white.opacity(0.10) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.12),
                        lineWidth: isSelected ? 1.5 : 1
                    )
                    .shadow(color: isSelected ? ThemeTokens.tungstenAmber.opacity(0.35) : .clear, radius: 5)
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(style.displayTitle)
        .accessibilityValue("\(lens.displayName). \(isSelected ? "Selected" : "Not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Explicit `Lens: None` in Darkroom — skips Optical23 depth/bokeh/vignette/CA on export.
    private var noneLensCard: some View {
        let isSelected = darkroom.selectedLensId == CameraNoneSelection.id || darkroom.selectedLensId.isEmpty
        return Button {
            darkroom.selectLensNone()
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "circle.slash")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(height: 34)
                Text(CameraNoneSelection.displayName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                Text("No optical effect")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
            .frame(width: cellWidth, height: cardHeight)
            .background(
                isSelected ? Color.white.opacity(0.10) : Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.12),
                        lineWidth: isSelected ? 1.5 : 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Lens None")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func scrollToSelected(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = darkroom.selectedLensId.isEmpty ? CameraNoneSelection.id : darkroom.selectedLensId
        guard activeID == CameraNoneSelection.id || orderedLenses.contains(where: { $0.id == activeID }) else { return }
        if animated {
            withAnimation(
                reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.08)
            ) {
                reader.scrollTo(activeID, anchor: .center)
            }
        } else {
            reader.scrollTo(activeID, anchor: .center)
        }
    }

    // MARK: - Compact aperture + pipeline row

    private var controlsRow: some View {
        HStack(spacing: 8) {
            Text(ParameterScale.formatAperture(darkroom.aperture))
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(minWidth: 44, alignment: .leading)
                .contentTransition(.numericText())
            Slider(value: $darkroom.aperture, in: darkroom.apertureRange, step: 0.1)
                .tint(ThemeTokens.tungstenAmber)
                .frame(minHeight: 44)
                .accessibilityLabel("Virtual aperture")
                .accessibilityValue(ParameterScale.formatAperture(darkroom.aperture))
            pipelineMenu
        }
    }

    private var pipelineMenu: some View {
        Menu {
            ForEach(PipelineMode.allCases, id: \.self) { mode in
                Button {
                    if darkroom.pipelineMode != mode {
                        darkroom.setPipelineMode(mode)
                        darkroom.haptics.play(.manualTick)
                    }
                } label: {
                    Text("\(darkroom.pipelineMode == mode ? "✓ " : "")\(mode.displayName)")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(compactPipelineName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(ThemeTokens.opticalWhite)
            .padding(.horizontal, 9)
            .frame(minWidth: 44, minHeight: 44)
            .background(Color.white.opacity(0.07), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .accessibilityLabel("Pipeline mode")
        .accessibilityValue(darkroom.pipelineMode.displayName)
    }

    private var compactPipelineName: String {
        switch darkroom.pipelineMode {
        case .cinemaFull: "CINEMA"
        case .opticalOnly: "OPTICAL"
        case .filmOnly: "FILM"
        }
    }
}
