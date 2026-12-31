import SwiftUI

/// Compact matte header row shared by the Gallery Photo Mode deck panels: quiet micro-label on
/// the leading edge and a monospaced readout on the trailing edge.
struct GalleryDeckHeaderRow: View {
    let title: String
    let readout: String
    var readoutColor: Color = ThemeTokens.boneWhite

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ThemeTokens.Spacing.sm) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.signalAmber)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Text(readout)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(readoutColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(minHeight: 22)
    }
}

/// 44 pt matte capsule toggle used for AUTO / MAN and fade overrides. Active state is
/// `signalAmber` text on `tactileKey`; inactive is `graphite` on clear.
struct GalleryTogglePill: View {
    let title: String
    let isActive: Bool
    var minWidth: CGFloat = 52
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(isActive ? ThemeTokens.signalAmber : ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, ThemeTokens.Spacing.sm)
                .frame(minWidth: minWidth, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(isActive ? ThemeTokens.tactileKey : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(isActive ? "On" : "Off")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

/// Canonical precision aperture ruler shared by the Lens, Depth (Blur / Chroma / Swirl) panels.
struct GalleryApertureRuler: View {
    let darkroom: DarkroomState
    var title: String = "APERTURE"
    var showsHeader: Bool = true

    var body: some View {
        let scale = ParameterScale.aperture(for: darkroom.selectedLens)
        VStack(spacing: 0) {
            if showsHeader {
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    Text(title)
                        .font(.system(.caption2, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(ThemeTokens.graphite)
                        .accessibilityAddTraits(.isHeader)
                    Text(ParameterScale.formatAperture(darkroom.aperture))
                        .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                        .foregroundStyle(ThemeTokens.signalAmber)
                        .contentTransition(.numericText())
                    Spacer(minLength: 4)
                    Text(focalReadout)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(minHeight: 22)
            }
            PrecisionRulerScrubber(
                scale: scale,
                stepIndex: scale.index(nearestTo: darkroom.aperture),
                title: "Virtual aperture",
                hint: "Swipe left or right to change the virtual aperture.",
                onStepChange: { index in
                    let value = scale.values[index]
                    if abs(darkroom.aperture - value) > 1e-6 {
                        darkroom.setAperture(value)
                        darkroom.haptics.play(.manualTick)
                    }
                }
            )
        }
    }

    private var focalReadout: String {
        guard let lens = darkroom.selectedLens else { return "NONE · FF" }
        return "\(ParameterScale.formatFocal(lens.equivalentFocalLength35mm)) · \(lens.formatTag)"
    }
}

/// Quiet two-line caption used by the Depth / Tone deck panels.
struct GalleryDeckCaption: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(ThemeTokens.graphite)
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
    }
}

/// Shared Photo Mode actions/formatting used by both the stage/deck and the top bar.
enum GalleryPhotoActions {
    /// Toggles the Depth Map view; turning it on before a map exists kicks an immediate preview
    /// so Depth Pro 2 estimates the map.
    @MainActor
    static func toggleDepthMap(_ darkroom: DarkroomState) {
        let wasEnabled = darkroom.isDepthMapViewEnabled
        darkroom.toggleDepthMapView()
        if !wasEnabled, !darkroom.hasDepthMap, darkroom.activeSessionId != nil {
            darkroom.schedulePreview(debounceMilliseconds: 0)
        }
    }

    /// Compact focus-plane band copy (`BAND 2.4 m` / `BAND —` / `CENTER`).
    static func focusBandText(meters: Double?, empty: String) -> String {
        guard let meters, meters.isFinite, meters > 0 else { return empty }
        let digits = meters < 10 ? 1 : 0
        let formatted = meters.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
        return "BAND \(formatted) m"
    }
}

/// Shared horizontal-strip auto-centering helper for the Film and Lens card strips.
enum GalleryDeckScroll {
    @MainActor
    static func scrollToSelected(
        _ reader: ScrollViewProxy,
        activeID: String,
        isValid: Bool,
        animated: Bool,
        reduceMotion: Bool
    ) {
        guard isValid else { return }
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
}
