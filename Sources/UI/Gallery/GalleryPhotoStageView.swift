import SwiftUI
import UIKit

/// Untouchable edge-to-edge photo stage for Gallery Photo Mode (`opticalCanvas` `#000000`).
///
/// * Full-bleed aspect-fit photograph with zero floating telemetry pills, borders or shadows.
/// * Retroactive tap-to-focus: a hairline `signalAmber` reticle + compact metric distance tag
///   appears on tap and auto-fades ~1.5 s after the render settles.
/// * Depth Map view: clean false-color visualization with a minimal `FAR — NEAR` legend and
///   `BAND` focus-plane readout anchored inside the stage.
/// * Compare: draggable before/after curtain with no permanent chrome.
struct GalleryPhotoStageView: View {
    let darkroom: DarkroomState
    let originalImage: UIImage?
    let loadErrorMessage: String?
    @Binding var compareFraction: Double
    let onTapFocus: (FocusPointRecord) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsReticle = false
    @State private var hasTappedFocus = false
    @State private var tapPulse = 0

    private struct ReticleKey: Equatable {
        let focusPoint: FocusPointRecord?
        let isRendering: Bool
        let tapPulse: Int
        let isCompareEnabled: Bool
    }

    /// Depth Pro 2 inference is actively running and the `Cinema Full` render has not landed yet.
    private var isReadingDepth: Bool {
        guard darkroom.renderedImage == nil || darkroom.isRendering else { return false }
        return darkroom.isEstimatingDepth || darkroom.depthRuntime.loadState.isRunning
    }

    private var displayImage: UIImage? {
        darkroom.renderedImage ?? originalImage ?? darkroom.sourcePreviewImage
    }

    private var displayAspect: CGFloat {
        if darkroom.hasActiveSession, darkroom.imageAspectRatio.isFinite, darkroom.imageAspectRatio > 0.01 {
            return darkroom.imageAspectRatio
        }
        if let originalImage, originalImage.size.height > 0 {
            return originalImage.size.width / originalImage.size.height
        }
        return darkroom.imageAspectRatio
    }

    var body: some View {
        GeometryReader { proxy in
            let fit = DarkroomCanvasGeometry.aspectFitRect(
                aspect: Double(displayAspect),
                inWidth: Double(proxy.size.width),
                inHeight: Double(proxy.size.height)
            )
            let fitted = CGRect(x: fit.x, y: fit.y, width: fit.width, height: fit.height)
            ZStack {
                ThemeTokens.opticalCanvas
                if fitted.width > 1, fitted.height > 1 {
                    stageContent(size: fitted.size)
                        .frame(width: fitted.size.width, height: fitted.size.height)
                        .overlay(alignment: .topLeading) {
                            reticleOverlay(size: fitted.size)
                        }
                        .overlay {
                            if isReadingDepth && !darkroom.isDepthMapViewEnabled {
                                DepthScanOverlay()
                                    .transition(.opacity)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if darkroom.isDepthMapViewEnabled {
                                depthLegend
                                    .padding(.horizontal, ThemeTokens.Spacing.sm)
                                    .padding(.bottom, ThemeTokens.Spacing.sm)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(tapToFocusGesture(size: fitted.size))
                        .position(x: fitted.midX, y: fitted.midY)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Photo preview")
                        .accessibilityValue(canvasAccessibilityValue)
                        .accessibilityHint(
                            darkroom.isCompareEnabled
                                ? "Drag the curtain to compare the original photo with the render"
                                : "Tap the photo to move the optical focus plane; use the Focus center action to reset"
                        )
                        .accessibilityAction(named: Text("Focus center")) {
                            darkroom.clearFocusPoint()
                        }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(ThemeTokens.opticalCanvas)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: isReadingDepth)
        .task(id: ReticleKey(
            focusPoint: darkroom.focusPoint,
            isRendering: darkroom.isRendering,
            tapPulse: tapPulse,
            isCompareEnabled: darkroom.isCompareEnabled
        )) {
            await updateReticleVisibility()
        }
    }

    // MARK: - Stage content

    @ViewBuilder
    private func stageContent(size: CGSize) -> some View {
        if darkroom.isDepthMapViewEnabled {
            if let depthMapImage = darkroom.depthMapPreviewImage {
                Image(uiImage: depthMapImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .accessibilityLabel("Depth map visualization")
            } else {
                VStack(spacing: ThemeTokens.Spacing.sm) {
                    ProgressView()
                        .tint(ThemeTokens.signalAmber)
                    Text(isReadingDepth || darkroom.isRendering ? "Reading the depth…" : "Building depth map…")
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.graphite)
                }
                .frame(width: size.width, height: size.height)
            }
        } else if darkroom.isCompareEnabled,
                  let before = originalImage ?? darkroom.sourcePreviewImage,
                  let after = darkroom.renderedImage ?? darkroom.sourcePreviewImage ?? originalImage {
            CompareSplitView(
                beforeImage: before,
                afterImage: after,
                fraction: $compareFraction
            )
            .frame(width: size.width, height: size.height)
        } else if let image = displayImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
        } else if let loadErrorMessage {
            Text(loadErrorMessage)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.graphite)
                .multilineTextAlignment(.center)
                .padding(ThemeTokens.Spacing.lg)
                .frame(width: size.width, height: size.height)
        } else {
            ProgressView()
                .tint(ThemeTokens.boneWhite)
                .frame(width: size.width, height: size.height)
        }
    }

    // MARK: - Tap-to-focus

    private func tapToFocusGesture(size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 1, coordinateSpace: .local)
            .onEnded { value in
                guard !darkroom.isCompareEnabled, size.width > 0, size.height > 0 else { return }
                let nx = Double(value.location.x / size.width)
                let ny = Double(value.location.y / size.height)
                guard nx >= 0, nx <= 1, ny >= 0, ny <= 1 else { return }
                hasTappedFocus = true
                tapPulse += 1
                showsReticle = true
                onTapFocus(FocusPointRecord(x: nx, y: ny))
            }
    }

    @ViewBuilder
    private func reticleOverlay(size: CGSize) -> some View {
        if showsReticle, !darkroom.isCompareEnabled, let focusPoint = darkroom.focusPoint {
            FocusTargetReticle(distanceMeters: darkroom.resolvedFocusDistanceMeters)
                .position(
                    x: CGFloat(focusPoint.x) * size.width,
                    y: CGFloat(focusPoint.y) * size.height
                )
                .transition(.opacity)
                .allowsHitTesting(false)
        }
    }

    /// Shows the reticle on tap, keeps it while the preview render is settling, then fades it
    /// away 1.5 s after settling so the photograph stays clean.
    private func updateReticleVisibility() async {
        guard hasTappedFocus, darkroom.focusPoint != nil, !darkroom.isCompareEnabled else {
            showsReticle = false
            return
        }
        showsReticle = true
        guard !darkroom.isRendering else { return }
        do {
            try await Task.sleep(for: .milliseconds(1500))
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
            showsReticle = false
        }
    }

    // MARK: - Depth legend

    private var depthLegend: some View {
        HStack(spacing: 6) {
            Text("FAR")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.boneWhite)
            LinearGradient(
                colors: legendColors,
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 56, height: 5)
            .clipShape(Capsule())
            Text("NEAR")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.boneWhite)
            Spacer(minLength: 8)
            Circle()
                .fill(ThemeTokens.signalAmber)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(depthFocusBandText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ThemeTokens.opticalCanvas.opacity(0.62), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Depth scale and focus plane band")
        .accessibilityValue("Far subjects are dark purple, near subjects are bright yellow. \(depthFocusBandText)")
    }

    /// Inferno legend swatches sampled from the canonical `DepthMapVisualizer` colormap.
    private var legendColors: [Color] {
        [0.0, 0.25, 0.5, 0.75, 1.0].map { t in
            let rgb = DepthMapVisualizer.infernoColor(at: t)
            return Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        }
    }

    private var depthFocusBandText: String {
        GalleryPhotoActions.focusBandText(meters: darkroom.depthMapFocusPlaneMeters, empty: "BAND —")
    }

    private var canvasAccessibilityValue: String {
        var parts: [String] = []
        if let lens = darkroom.selectedLens {
            parts.append(lens.dialName)
        }
        parts.append(ParameterScale.formatAperture(darkroom.aperture))
        if let stock = darkroom.selectedFilmStock {
            parts.append(stock.displayName)
        }
        if isReadingDepth {
            parts.append("Reading the depth")
        }
        if darkroom.isDepthMapViewEnabled {
            parts.append("Depth map view")
            parts.append(depthFocusBandText)
        }
        return parts.joined(separator: ", ")
    }
}
