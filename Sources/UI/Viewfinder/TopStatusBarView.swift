import SwiftUI

/// Safe-area top HUD: active lens engraving with format micro-tag, AUTO / MAN focal badge,
/// frame guide ratio menu, and RAW / DEPTH capability pills.
///
/// Read-only status apart from the secondary frame guide ratio menu; all primary capture
/// controls live in the bottom thumb deck.
struct TopStatusBarView: View {
    let appState: AppState

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityRows
            } else {
                compactRow
            }
            capabilityRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var focalLength35mm: Double {
        appState.controlState.targetFocalLength35mm
    }

    private var compactRow: some View {
        HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
            LensEngravingView(lens: appState.selectedLens)
            Spacer(minLength: ThemeTokens.Spacing.xs)
            FocalStatusBadge(
                focalLength35mm: focalLength35mm,
                isManual: appState.controlState.isFocalLengthManual
            )
            FrameGuideMenuButton(appState: appState)
        }
    }

    /// At accessibility text sizes the engraving takes its own row so nothing truncates.
    private var accessibilityRows: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            LensEngravingView(lens: appState.selectedLens)
            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                FocalStatusBadge(
                    focalLength35mm: focalLength35mm,
                    isManual: appState.controlState.isFocalLengthManual
                )
                Spacer(minLength: ThemeTokens.Spacing.xs)
                FrameGuideMenuButton(appState: appState)
            }
        }
    }

    private var capabilityRow: some View {
        HStack(spacing: 6) {
            CapabilityBadgeView(title: "RAW", isAvailable: appState.telemetry.rawAvailable)
            CapabilityBadgeView(title: "DEPTH", isAvailable: appState.telemetry.depthAvailable)
            Spacer(minLength: 0)
        }
    }
}
