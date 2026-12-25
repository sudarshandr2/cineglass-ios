import SwiftUI

/// Compact inline notice / error / success banner used by the Darkroom editor and Model Installer.
/// Text is set in Optical White or the accent tint over a solid Elevated Obsidian fill so it stays
/// legible over any photo (≥ 7:1 contrast).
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
            Text(message)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Dismiss message")
                .padding(.vertical, -10)
                .padding(.trailing, -10)
            }
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, onDismiss == nil ? ThemeTokens.Spacing.sm : 6)
        .background(
            ThemeTokens.obsidianElevated.opacity(0.92),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(accent.opacity(0.60), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var accent: Color {
        switch kind {
        case .info: ThemeTokens.tungstenAmber
        case .success: ThemeTokens.success
        case .error: ThemeTokens.danger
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
