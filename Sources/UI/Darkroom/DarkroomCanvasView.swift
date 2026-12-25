import SwiftUI
import UIKit

/// Interactive Darkroom image canvas.
///
/// * Aspect-fit rendered preview (Optical 23 + Film V2 interactive tier) with the unrendered
///   original as placeholder until the first preview arrives.
/// * Retroactive tap-to-focus: tapping anywhere on the photo converts the touch into a normalized
///   `FocusPointRecord`, places the crisp `FocusTargetReticle`, samples the cached depth map, and
///   re-renders optical bokeh around the new focal plane.
/// * Before/After `CompareSplitView` curtain when compare mode is enabled.
/// * Floating Recents button (session browser), depth source badge, preview time chip.
struct DarkroomCanvasView: View {
    let darkroom: DarkroomState
    let renderedImage: UIImage?
    let originalImage: UIImage?
    let imageAspectRatio: CGFloat
    let isCompareEnabled: Bool
    @Binding var compareFraction: Double
    let focusPoint: FocusPointRecord?
    let focusDistanceMeters: Double?
    let isRendering: Bool
    let isEstimatingDepth: Bool
    let onTapFocus: (FocusPointRecord) -> Void
    let onOpenLibrary: () -> Void

    var body: some View {
        GeometryReader { proxy in
            let fit = DarkroomCanvasGeometry.aspectFitRect(
                aspect: Double(imageAspectRatio),
                inWidth: Double(proxy.size.width),
                inHeight: Double(proxy.size.height)
            )
            let fitted = CGRect(x: fit.x, y: fit.y, width: fit.width, height: fit.height)
            ZStack {
                ThemeTokens.obsidian

                imageSurface(size: fitted.size)
                    .frame(width: fitted.size.width, height: fitted.size.height)
                    .overlay(alignment: .topLeading) {
                        reticleOverlay(size: fitted.size)
                    }
                    .clipShape(.rect(cornerRadius: ThemeTokens.Radius.tile))
                    .overlay {
                        RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                            .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
                    }
                    .contentShape(Rectangle())
                    .gesture(tapToFocusGesture(size: fitted.size))
                    .position(x: fitted.midX, y: fitted.midY)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Darkroom canvas")
                    .accessibilityValue(canvasAccessibilityValue)
                    .accessibilityHint(isCompareEnabled
                        ? "Drag the curtain to compare the original photo with the render"
                        : "Tap the photo to move the optical focus plane; use the Focus center action to reset")
                    .accessibilityAction(named: Text("Focus center")) {
                        darkroom.clearFocusPoint()
                    }

                canvasChrome(fitted: fitted)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // MARK: - Image surface

    @ViewBuilder
    private func imageSurface(size: CGSize) -> some View {
        if isCompareEnabled, let originalImage {
            let afterImage = renderedImage ?? originalImage
            CompareSplitView(
                beforeImage: originalImage,
                afterImage: afterImage,
                fraction: $compareFraction
            )
            .frame(width: size.width, height: size.height)
        } else if let image = renderedImage ?? originalImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
        } else {
            ZStack {
                ThemeTokens.obsidianElevated
                if isRendering {
                    ProgressView()
                        .tint(ThemeTokens.tungstenAmber)
                        .controlSize(.large)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "camera.aperture")
                            .font(.largeTitle.weight(.light))
                            .foregroundStyle(ThemeTokens.secondaryInk)
                        Text("No preview yet")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.secondaryInk)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    // MARK: - Tap-to-focus gesture

    private func tapToFocusGesture(size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 1, coordinateSpace: .local)
            .onEnded { value in
                guard !isCompareEnabled, size.width > 0, size.height > 0 else { return }
                let nx = Double(value.location.x / size.width)
                let ny = Double(value.location.y / size.height)
                guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return }
                onTapFocus(FocusPointRecord(x: nx, y: ny))
            }
    }

    @ViewBuilder
    private func reticleOverlay(size: CGSize) -> some View {
        if !isCompareEnabled, let focusPoint {
            FocusTargetReticle(distanceMeters: focusDistanceMeters)
                .position(
                    x: CGFloat(focusPoint.x) * size.width,
                    y: CGFloat(focusPoint.y) * size.height
                )
                .allowsHitTesting(false)
        }
    }

    // MARK: - Floating chrome

    @ViewBuilder
    private func canvasChrome(fitted: CGRect) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: ThemeTokens.Spacing.sm) {
                libraryButton
                Spacer(minLength: 4)
                depthBadge
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: ThemeTokens.Spacing.sm) {
                statusChip
                Spacer(minLength: 4)
                if !isCompareEnabled {
                    focusHintChip
                }
            }
        }
        .padding(ThemeTokens.Spacing.sm)
        .frame(width: fitted.width, height: fitted.height)
        .position(x: fitted.midX, y: fitted.midY)
    }

    private var libraryButton: some View {
        Button(action: onOpenLibrary) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(width: 44, height: 44)
                .background(ThemeTokens.obsidian.opacity(0.78), in: Circle())
                .overlay {
                    Circle().strokeBorder(ThemeTokens.hairline, lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Recent sessions and import")
    }

    private var depthBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: "cube.transparent")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(DarkroomState.depthSourceBadge(for: darkroom.depthMap?.source))
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
        }
        .foregroundStyle(ThemeTokens.opticalWhite)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ThemeTokens.obsidian.opacity(0.78), in: Capsule())
        .overlay {
            Capsule().strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth source")
        .accessibilityValue(darkroom.depthSourceLabel)
    }

    @ViewBuilder
    private var statusChip: some View {
        if isRendering {
            chip(text: "Rendering preview…", systemImage: "bolt.fill", showsSpinner: true)
                .accessibilityLabel("Rendering preview")
        } else if isEstimatingDepth {
            chip(text: "Estimating depth…", systemImage: "cube.transparent", showsSpinner: true)
                .accessibilityLabel("Estimating depth with Depth Pro 2")
        } else if let milliseconds = darkroom.previewRenderMilliseconds {
            let text = "\(Int(milliseconds.rounded())) ms · \(darkroom.pipelineMode.displayName)"
            chip(text: text, systemImage: "bolt.fill", showsSpinner: false)
                .accessibilityLabel("Interactive preview rendered in \(Int(milliseconds.rounded())) milliseconds")
        }
    }

    @ViewBuilder
    private var focusHintChip: some View {
        if focusPoint == nil {
            chip(text: "Tap photo to focus", systemImage: "scope", showsSpinner: false)
                .accessibilityHidden(true)
        }
    }

    private func chip(text: String, systemImage: String, showsSpinner: Bool) -> some View {
        HStack(spacing: 5) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.tungstenAmber)
            } else {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .foregroundStyle(ThemeTokens.opticalWhite)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ThemeTokens.obsidian.opacity(0.78), in: Capsule())
        .overlay {
            Capsule().strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    private var canvasAccessibilityValue: String {
        var parts: [String] = []
        if let lens = darkroom.selectedLens {
            parts.append(lens.engravingLabel)
        }
        parts.append(ParameterScale.formatAperture(darkroom.aperture))
        if let stock = darkroom.selectedFilmStock {
            parts.append(stock.displayName)
        }
        parts.append(darkroom.depthSourceLabel)
        return parts.joined(separator: ", ")
    }
}
