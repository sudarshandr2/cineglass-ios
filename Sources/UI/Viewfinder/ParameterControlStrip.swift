import SwiftUI

/// Horizontal thumb-zone strip of the six parameter pills:
/// Aperture, Focal, Shutter, ISO, White Balance, and Film Stock.
///
/// Values are SF Mono tabular digits; manually overridden parameters turn Tungsten Amber with an
/// explicit `M` badge. The strip scrolls horizontally when the six pills exceed the screen width.
struct ParameterControlStrip: View {
    let appState: AppState

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: ThemeTokens.Spacing.md) {
                ForEach(ActiveParameterPopover.allCases) { parameter in
                    ParameterPillView(
                        parameter: parameter,
                        valueText: valueText(for: parameter),
                        isManual: appState.isParameterManual(parameter),
                        isPresented: appState.activePopover == parameter,
                        onTap: { appState.togglePopover(parameter) },
                        onLongPressReset: { appState.resetParameterToAuto(parameter) }
                    )
                }
            }
            .padding(.horizontal, ThemeTokens.Spacing.lg)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    }

    private func valueText(for parameter: ActiveParameterPopover) -> String {
        switch parameter {
        case .aperture:
            ParameterScale.formatAperture(appState.controlState.aperture)
        case .focal:
            ParameterScale.formatFocal(appState.controlState.targetFocalLength35mm)
        case .shutter:
            ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds)
        case .iso:
            ParameterScale.formatISO(appState.displayedISO)
        case .whiteBalance:
            ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin)
        case .filmStock:
            appState.selectedFilmStock.badge
        }
    }
}
