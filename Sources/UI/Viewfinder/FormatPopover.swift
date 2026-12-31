import SwiftUI

/// Compact matte format popover anchored directly below the top instrument bar: crisp
/// horizontal pill rows — `RESOLUTION` (`12MP | 24MP | 48MP`), `ASPECT` (`Native | 4:3 | 3:2 |
/// 16:9 | 1.85:1 | 2.39:1 | 1:1`), the Stage 12A `ASSISTS` row (`LEVEL | PEAK | ZEBRA`,
/// preview-only 44 pt `tactileKey` toggles with `signalAmber` active state) and the Stage 13A
/// `OPTICS` row (`HDR | HAIR MATTE`, persisted pro-optics defaults). Zero prose descriptions;
/// resolution/aspect dismiss on selection, assists/optics stay open for multi-toggle.
struct FormatPopover: View {
    let appState: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                rowLabel("RESOLUTION", accessibilityLabel: "Resolution")
                ForEach(CaptureProcessingMode.Resolution.allCases) { resolution in
                    resolutionPill(resolution)
                }
            }
            .frame(height: ThemeTokens.Layout.minTouchTarget)

            HStack(spacing: ThemeTokens.Spacing.sm) {
                rowLabel("ASPECT", accessibilityLabel: "Aspect ratio")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ThemeTokens.Spacing.sm) {
                        ForEach(AspectRatioOption.allCases) { option in
                            aspectPill(option)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(height: ThemeTokens.Layout.minTouchTarget)

            HStack(spacing: ThemeTokens.Spacing.sm) {
                rowLabel("ASSISTS", accessibilityLabel: "Viewfinder assists")
                ForEach(ViewfinderAssistSettings.Assist.allCases) { assist in
                    assistPill(assist)
                }
            }
            .frame(height: ThemeTokens.Layout.minTouchTarget)

            HStack(spacing: ThemeTokens.Spacing.sm) {
                rowLabel("OPTICS", accessibilityLabel: "Pro optics")
                opticsPill(
                    title: "HDR",
                    isOn: appState.proOpticsSettings.hdrGainMapEnabled,
                    accessibilityLabel: "HDR gain map",
                    hint: "Embeds an ISO 21496-1 HDR gain map in exported photos.",
                    action: { appState.toggleHDRGainMap() }
                )
                opticsPill(
                    title: "HAIR MATTE",
                    isOn: appState.proOpticsSettings.hairMatteDefaultEnabled,
                    accessibilityLabel: "Hair-sharp bokeh matte default",
                    hint: "Refines hair edges in the depth map on new captures with a lens.",
                    action: { appState.toggleHairMatteDefaultEnabled() }
                )
            }
            .frame(height: ThemeTokens.Layout.minTouchTarget)
        }
        .padding(ThemeTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            ThemeTokens.recessedWell,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.drawer, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Format options")
    }

    // MARK: - Rows

    private func rowLabel(_ title: String, accessibilityLabel: String) -> some View {
        Text(title)
            .font(.system(.caption2, design: .default, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(ThemeTokens.graphite)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 74, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel(accessibilityLabel)
    }

    private func resolutionPill(_ resolution: CaptureProcessingMode.Resolution) -> some View {
        let isAvailable = appState.availableResolutionsForCaptureMode.contains(resolution)
        let isSelected = isAvailable && appState.effectiveCaptureResolution == resolution
        return Button {
            guard isAvailable else { return }
            appState.setCaptureResolution(resolution)
            appState.dismissPanel()
        } label: {
            Text(resolution.label)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(
                    isSelected
                        ? ThemeTokens.signalAmber
                        : (isAvailable ? ThemeTokens.boneWhite : ThemeTokens.graphite)
                )
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(
                    cornerRadius: ThemeTokens.Radius.key,
                    fill: isAvailable ? ThemeTokens.tactileKey : Color.clear,
                    isActive: isSelected,
                    showsHairline: isAvailable
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isAvailable)
        .accessibilityLabel(resolution.label)
        .accessibilityValue(isSelected ? "Selected" : (isAvailable ? "Available" : "Unavailable"))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func aspectPill(_ option: AspectRatioOption) -> some View {
        let isSelected = appState.selectedAspectRatio == option
        let title = option == .native ? "Native" : option.label
        return Button {
            appState.setAspectRatio(option)
            appState.dismissPanel()
        } label: {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, ThemeTokens.Spacing.md)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isSelected)
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(option.accessibilityName)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func assistPill(_ assist: ViewfinderAssistSettings.Assist) -> some View {
        let isOn = appState.assistSettings.isEnabled(assist)
        return Button {
            appState.toggleAssist(assist)
        } label: {
            Text(assist.title)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(isOn ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(
                    cornerRadius: ThemeTokens.Radius.key,
                    fill: ThemeTokens.tactileKey,
                    isActive: isOn,
                    showsHairline: true
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(assist.accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }

    private func opticsPill(
        title: String,
        isOn: Bool,
        accessibilityLabel: String,
        hint: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(isOn ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(
                    cornerRadius: ThemeTokens.Radius.key,
                    fill: ThemeTokens.tactileKey,
                    isActive: isOn,
                    showsHairline: true
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint(hint)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}
