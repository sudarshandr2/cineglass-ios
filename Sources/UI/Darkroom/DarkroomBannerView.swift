import SwiftUI

/// Compact inline notice / error / success banner shared by Settings and Debug Logs.
/// Text is set in `boneWhite` over a matte `recessedWell` fill (zero glass chrome, zero loud
/// outer outline); `signalAmber` marks neutral/success notices and `instrumentRed` is reserved
/// for errors.
struct DarkroomBannerView: View {
    enum Kind: Equatable {
        case info
        case success
        case error
    }

    let kind: Kind
    let message: String
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: ThemeTokens.Spacing.sm) {
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(accent)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.boneWhite)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ThemeTokens.graphite)
                        .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Dismiss message")
                .padding(.vertical, -12)
                .padding(.trailing, -12)
            }
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, onDismiss == nil ? ThemeTokens.Spacing.sm : 10)
        .background(
            ThemeTokens.recessedWell,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private var accent: Color {
        switch kind {
        case .info, .success: ThemeTokens.signalAmber
        case .error: ThemeTokens.instrumentRed
        }
    }

    private var systemImage: String {
        switch kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}
