import SwiftUI
import UIKit

/// Interactive Darkroom image canvas.
///
/// * Aspect-fit rendered preview (Optical 23 + Film V2 interactive tier) with the unrendered
///   original as placeholder until the first preview arrives; crisp rounded glass border.
/// * Retroactive tap-to-focus: tapping anywhere on the photo converts the touch into a normalized
///   `FocusPointRecord`, places the glowing amber open-center crosshair `FocusTargetReticle`,
///   samples the cached depth map, and re-renders optical bokeh around the new focal plane.
/// * Before/After `CompareSplitView` curtain when compare mode is enabled.
/// * Floating refractive-glass Recents button, depth source pill, render chip, and focus hint.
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
    let isDepthMapViewEnabled: Bool
    let depthMapImage: UIImage?
    let depthMapFocusMeters: Double?
    let onTapFocus: (FocusPointRecord) -> Void
    let onOpenLibrary: () -> Void

    private let photoCornerRadius: CGFloat = 18

    /// Depth Pro 2 inference is actively running and the `Cinema Full` render has not landed yet.
    private var isReadingDepth: Bool {
        guard renderedImage == nil || isRendering else { return false }
        return isEstimatingDepth || darkroom.depthRuntime.loadState.isRunning
    }

    var body: some View {
        GeometryReader { proxy in
            let fit = DarkroomCanvasGeometry.aspectFitRect(
                aspect: Double(imageAspectRatio),
                inWidth: Double(proxy.size.width),
                inHeight: Double(proxy.size.height)
            )
            let fitted = CGRect(x: fit.x, y: fit.y, width: fit.width, height: fit.height)
            ZStack {
                if fitted.width > 1, fitted.height > 1 {
                    imageSurface(size: fitted.size)
                        .frame(width: fitted.size.width, height: fitted.size.height)
                        .overlay(alignment: .topLeading) {
                            reticleOverlay(size: fitted.size)
                        }
                        .overlay {
                            if isReadingDepth {
                                DepthScanOverlay()
                                    .transition(.opacity)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: photoCornerRadius, style: .continuous))
                        .animation(.easeOut(duration: 0.35), value: isReadingDepth)
                        .overlay {
                            RoundedRectangle(cornerRadius: photoCornerRadius, style: .continuous)
                                .strokeBorder(ThemeTokens.specularRim, lineWidth: 1)
                        }
                        .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
                        .contentShape(RoundedRectangle(cornerRadius: photoCornerRadius, style: .continuous))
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
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    // MARK: - Image surface

    @ViewBuilder
    private func imageSurface(size: CGSize) -> some View {
        if isDepthMapViewEnabled {
            if let depthMapImage {
                Image(uiImage: depthMapImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
            } else {
                ZStack {
                    ThemeTokens.obsidianElevated
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(ThemeTokens.tungstenAmber)
                            .controlSize(.large)
                        Text(isRendering || isReadingDepth ? "Reading the depth…" : "Building depth map…")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    }
                }
                .frame(width: size.width, height: size.height)
            }
        } else if isCompareEnabled, let originalImage {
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
                            .foregroundStyle(ThemeTokens.tungstenAmber.opacity(0.85))
                        Text("No preview yet")
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.8))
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
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .animation(.easeOut(duration: 0.22), value: focusPoint)
                .allowsHitTesting(false)
        }
    }

    // MARK: - Floating glass chrome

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
                if isDepthMapViewEnabled {
                    depthLegendChip
                    Spacer(minLength: 4)
                    depthFocusChip
                } else {
                    statusChip
                    Spacer(minLength: 4)
                    if !isCompareEnabled {
                        focusHintChip
                    }
                }
            }
        }
        .padding(10)
        .frame(width: fitted.width, height: fitted.height)
        .position(x: fitted.midX, y: fitted.midY)
    }

    private var libraryButton: some View {
        Button(action: onOpenLibrary) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .frame(width: 44, height: 44)
                .cineGlassPill(tone: .floating)
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Recent sessions and import")
    }

    private var depthBadge: some View {
        let statusText = darkroom.liveDepthStatusText
        let isRunning = darkroom.depthRuntime.loadState.isRunning || darkroom.isEstimatingDepth
        return HStack(spacing: 5) {
            if isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "cube.transparent")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
            }
            Text(statusText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .cineGlassPill(tone: .floating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth engine status")
        .accessibilityValue(statusText)
    }

    @ViewBuilder
    private var statusChip: some View {
        if isReadingDepth {
            // The Dot-Matrix "Reading the depth" overlay pill owns this slot while scanning.
            EmptyView()
        } else if isRendering {
            pill {
                chipContent(text: "Rendering preview…", showsSpinner: true, showsBolt: false)
            }
            .accessibilityLabel("Rendering preview")
        } else if let milliseconds = darkroom.previewRenderMilliseconds {
            let text = "\(Int(milliseconds.rounded())) ms · \(darkroom.pipelineMode.displayName)"
            pill {
                chipContent(text: text, showsSpinner: false, showsBolt: true)
            }
            .accessibilityLabel("Interactive preview rendered in \(Int(milliseconds.rounded())) milliseconds")
        }
    }

    private var depthLegendChip: some View {
        pill {
            HStack(spacing: 6) {
                Text("FAR")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                LinearGradient(
                    colors: [
                        Color(red: 0.02, green: 0.01, blue: 0.10),
                        Color(red: 0.45, green: 0.10, blue: 0.44),
                        Color(red: 0.90, green: 0.36, blue: 0.18),
                        Color(red: 0.99, green: 0.78, blue: 0.22),
                        Color(red: 0.99, green: 0.98, blue: 0.64)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: 64, height: 6)
                .clipShape(Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                }
                Text("NEAR")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth scale")
        .accessibilityValue("Near subjects are bright yellow, far subjects are dark purple")
    }

    private var depthFocusChip: some View {
        let text = depthFocusBandText
        return pill {
            HStack(spacing: 5) {
                Circle()
                    .fill(ThemeTokens.tungstenAmber)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(text)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus plane band")
        .accessibilityValue(text)
    }

    private var depthFocusBandText: String {
        if let meters = depthMapFocusMeters, meters.isFinite, meters > 0 {
            let digits = meters < 10 ? 1 : 0
            let formatted = meters.formatted(.number.precision(.fractionLength(digits)).grouping(.never))
            return "BAND \(formatted) m"
        }
        return "TAP TO FOCUS"
    }

    @ViewBuilder
    private var focusHintChip: some View {
        if focusPoint == nil, !isReadingDepth {
            pill {
                HStack(spacing: 5) {
                    Image(systemName: "scope")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityHidden(true)
                    Text("Tap photo to focus")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func chipContent(text: String, showsSpinner: Bool, showsBolt: Bool) -> some View {
        HStack(spacing: 5) {
            if showsSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.tungstenAmber)
            } else if showsBolt {
                Image(systemName: "bolt.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }

    private func pill<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .cineGlassPill(tone: .floating)
            .fixedSize()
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
        if isReadingDepth {
            parts.append("Reading the depth")
        }
        if isDepthMapViewEnabled {
            parts.append("Depth map view")
            parts.append(depthFocusBandText)
        }
        return parts.joined(separator: ", ")
    }
}
