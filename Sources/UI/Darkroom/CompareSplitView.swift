import SwiftUI
import UIKit

/// Draggable vertical Before/After curtain: the unrendered original photo on the leading side and
/// the Optical 23 + Film V2 render on the trailing side. The divider is a VoiceOver-adjustable
/// control (increment / decrement by 5 %); dragging anywhere on the frame tracks 1:1.
struct CompareSplitView: View {
    let beforeImage: UIImage
    let afterImage: UIImage
    @Binding var fraction: Double

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let height = max(proxy.size.height, 1)
            let clamped = min(max(fraction.isFinite ? fraction : 0.5, 0), 1)
            ZStack(alignment: .leading) {
                Image(uiImage: afterImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .accessibilityHidden(true)

                Image(uiImage: beforeImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: width * CGFloat(clamped))
                    }
                    .accessibilityHidden(true)

                if width > 210 {
                    sideLabel("BEFORE")
                        .padding(.leading, ThemeTokens.Spacing.sm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityHidden(true)
                    sideLabel("AFTER")
                        .padding(.trailing, ThemeTokens.Spacing.sm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .accessibilityHidden(true)
                }

                curtainHandle(height: height)
                    .position(x: width * CGFloat(clamped), y: height / 2)
                    .accessibilityElement()
                    .accessibilityLabel("Before and after split curtain")
                    .accessibilityValue("\(Int((clamped * 100).rounded())) percent original photo")
                    .accessibilityHint("Swipe up or down to move the curtain")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment:
                            fraction = min(clamped + 0.05, 1)
                        case .decrement:
                            fraction = max(clamped - 0.05, 0)
                        @unknown default:
                            break
                        }
                    }
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { value in
                        let next = Double(value.location.x / width)
                        fraction = min(max(next.isFinite ? next : 0.5, 0), 1)
                    }
            )
        }
        .clipped()
    }

    private func curtainHandle(height: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(ThemeTokens.opticalWhite.opacity(0.94))
                .frame(width: 2, height: height)
            Circle()
                .fill(ThemeTokens.obsidian.opacity(0.84))
                .frame(width: 40, height: 40)
                .overlay {
                    Circle().strokeBorder(ThemeTokens.opticalWhite.opacity(0.92), lineWidth: 1.5)
                }
                .overlay {
                    Image(systemName: "arrow.left.and.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                }
                .frame(width: 44, height: 44)
        }
        .frame(width: 44)
    }

    private func sideLabel(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(ThemeTokens.obsidian.opacity(0.80), in: Capsule())
    }
}
