import SwiftUI

/// Gallery Photo Mode `Lens` tab: `Lens | Tilt-Shift` sub-pills. `Lens` holds clean matte lens
/// cards (`None` strictly first, tabular focal length + max aperture + concise name — no cramped
/// cartoon barrels), the canonical precision aperture ruler, an aspect-ratio pill row and the
/// pipeline mode menu. `Tilt-Shift` (Stage 13A) holds computational Scheimpflug TILT / AXIS
/// sliders with a degree readout and double-tap reset (disabled when `Lens: None`).
struct LensEditorPanel: View {
    private enum SubTab: String, CaseIterable, Identifiable {
        case lens
        case tiltShift

        var id: String { rawValue }

        var title: String {
            switch self {
            case .lens: "Lens"
            case .tiltShift: "Tilt-Shift"
            }
        }
    }

    @Bindable var darkroom: DarkroomState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var subTab: SubTab = .lens

    private let cardWidth: CGFloat = 104
    private let cardHeight: CGFloat = 56

    private var lens: LensProfile? { darkroom.selectedLens }

    private var orderedLenses: [LensProfile] {
        darkroom.lensCatalog.sorted { lhs, rhs in
            if lhs.equivalentFocalLength35mm != rhs.equivalentFocalLength35mm {
                return lhs.equivalentFocalLength35mm < rhs.equivalentFocalLength35mm
            }
            return lhs.id < rhs.id
        }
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
            switch subTab {
            case .lens:
                lensContent
            case .tiltShift:
                tiltShiftContent
            }
        }
    }

    // MARK: - Lens

    private var lensContent: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            lensStrip
            GalleryApertureRuler(darkroom: darkroom)
            aspectRow
        }
    }

    // MARK: - Horizontal matte lens cards

    @ViewBuilder
    private var lensStrip: some View {
        if orderedLenses.isEmpty {
            Text("No lens profiles bundled.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.graphite)
                .frame(maxWidth: .infinity, minHeight: cardHeight, alignment: .leading)
        } else {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ThemeTokens.Spacing.sm) {
                        noneLensCard
                            .id(CameraNoneSelection.id)
                        ForEach(orderedLenses) { lens in
                            lensCard(lens)
                                .id(lens.id)
                        }
                    }
                    .padding(.vertical, 1)
                    .padding(.horizontal, 1)
                }
                .scrollBounceBehavior(.basedOnSize)
                .onAppear {
                    scrollToSelected(reader, animated: false)
                }
                .onChange(of: darkroom.selectedLensId) { _, _ in
                    scrollToSelected(reader, animated: true)
                }
            }
            .frame(height: cardHeight + 2)
        }
    }

    private func lensCard(_ lens: LensProfile) -> some View {
        let style = LensBarrelStyle.style(for: lens)
        let isSelected = lens.id == darkroom.selectedLensId
        let focal = ParameterScale.formatFocal(lens.equivalentFocalLength35mm)
        let aperture = ParameterScale.formatAperture(lens.defaultAperture)
        let primary = LensBarrelStyle.cinemaCardPrimaryLabel(for: lens) ?? "\(focal) · \(aperture)"
        let subtitle = LensBarrelStyle.cinemaCardSubtitle(for: lens) ?? style.shortName
        return Button {
            darkroom.selectLens(lens)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(primary)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text(subtitle)
                    .font(.system(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(width: cardWidth, height: cardHeight, alignment: .leading)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lens.displayName)
        .accessibilityValue("\(primary), \(subtitle)\(isSelected ? ", selected" : "")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// Explicit `Lens: None` — skips Optical23 depth/bokeh/vignette/CA on export.
    private var noneLensCard: some View {
        let isSelected = CameraNoneSelection.isNone(darkroom.selectedLensId)
        return Button {
            darkroom.selectLensNone()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(CameraNoneSelection.displayName)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                    .lineLimit(1)
                Text("Bypass")
                    .font(.system(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(width: cardWidth, height: cardHeight, alignment: .leading)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lens None")
        .accessibilityValue(isSelected ? "Selected, no optical effect" : "Not selected, no optical effect")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func scrollToSelected(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = darkroom.selectedLensId.isEmpty ? CameraNoneSelection.id : darkroom.selectedLensId
        let isValid = activeID == CameraNoneSelection.id || orderedLenses.contains(where: { $0.id == activeID })
        GalleryDeckScroll.scrollToSelected(
            reader,
            activeID: activeID,
            isValid: isValid,
            animated: animated,
            reduceMotion: reduceMotion
        )
    }

    // MARK: - Tilt-Shift (Stage 13A)

    private var tiltShiftContent: some View {
        let isAvailable = lens != nil
        let isActive = isAvailable && darkroom.tiltStrength > 1e-4
        return VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
            GalleryDeckHeaderRow(
                title: "SCHEIMPFLUG TILT-SHIFT",
                readout: tiltReadout,
                readoutColor: isActive ? ThemeTokens.boneWhite : ThemeTokens.graphite
            )
            GalleryProSlider(
                title: "TILT",
                valueText: String(format: "%.2f", darkroom.tiltStrength),
                value: tiltStrengthBinding,
                range: 0...1,
                resetValue: 0,
                accessibilityLabel: "Tilt-shift strength",
                accessibilityHint: "Swipe up or down to tilt the focal plane from flat to full Scheimpflug. Double-tap to reset."
            )
            GalleryProSlider(
                title: "AXIS",
                valueText: String(format: "%+.0f°", darkroom.tiltAxisDegrees),
                value: tiltAxisBinding,
                range: -90...90,
                resetValue: 0,
                accessibilityLabel: "Tilt-shift axis",
                accessibilityHint: "Swipe up or down to rotate the tilt axis from minus ninety to plus ninety degrees. Double-tap to reset."
            )
            GalleryDeckCaption(
                text: isAvailable
                    ? "Tilts the focal plane through the focus point; zero tilt keeps the flat-plane CoC bit-identical."
                    : "Mount a lens to use Tilt-Shift."
            )
        }
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1 : 0.45)
    }

    private var tiltReadout: String {
        let axis = String(format: "%+.0f°", darkroom.tiltAxisDegrees)
        guard darkroom.tiltStrength > 1e-4 else { return "FLAT · AXIS \(axis)" }
        let tilt = String(format: "%.0f%%", darkroom.tiltStrength * 100)
        return "TILT \(tilt) · AXIS \(axis)"
    }

    private var tiltStrengthBinding: Binding<Double> {
        Binding(
            get: { Double(darkroom.tiltStrength) },
            set: { darkroom.tiltStrength = Float(min(max($0, 0), 1)) }
        )
    }

    private var tiltAxisBinding: Binding<Double> {
        Binding(
            get: { Double(darkroom.tiltAxisDegrees) },
            set: { darkroom.tiltAxisDegrees = Float(min(max($0, -90), 90)) }
        )
    }

    // MARK: - Aspect + pipeline row

    private var aspectRow: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ThemeTokens.Spacing.xs) {
                    ForEach(AspectRatioOption.allCases) { option in
                        aspectPill(option)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            pipelineMenu
        }
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
    }

    private func aspectPill(_ option: AspectRatioOption) -> some View {
        let isSelected = darkroom.selectedAspectRatio == option
        let title = option == .native ? "Native" : option.label
        return Button {
            guard !isSelected else { return }
            darkroom.selectedAspectRatio = option
            darkroom.haptics.play(.manualTick)
        } label: {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, ThemeTokens.Spacing.sm)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(isSelected ? ThemeTokens.tactileKey : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(option.accessibilityName)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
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
            .foregroundStyle(ThemeTokens.boneWhite)
            .padding(.horizontal, ThemeTokens.Spacing.sm)
            .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(ThemeTokens.tactileKey, in: Capsule())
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
