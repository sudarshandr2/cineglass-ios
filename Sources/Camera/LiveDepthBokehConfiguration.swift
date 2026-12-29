import Foundation
import simd

/// Lightweight live-view depth bokeh controls (never the full Optical23 pipeline).
///
/// The live bokeh shader runs a 16-tap depth-aware Vogel disc at half preview resolution — no
/// pull-push, multi-layer occlusion, RL deconvolution, or specular splats.
struct LiveDepthRenderConfiguration: Sendable, Equatable {
    var isEnabled: Bool = false
    var visualization: LiveDepthVisualization = .bokeh
    /// Current focus plane distance in meters (tap-to-focus / manual focus / reticle estimate).
    var focusDistanceMeters: Float = 2.0
    /// Active simulated lens aperture (`f/1.2`…`f/8`).
    var apertureFNumber: Float = 2.8
    /// 35mm-equivalent focal length driving the CoC scale.
    var focalLengthMm: Float = 24.0
    /// Maximum live blur radius in output pixels.
    var maxCoCPixels: Float = 14.0
    var nearDepthMeters: Float = 0.25
    var farDepthMeters: Float = 8.0

    /// 16-tap radius cap per output pixel.
    static let tapCount = 16
    static let maximumCoCPixels: Float = 14.0

    /// Builds the uniform block sent to `liveDepthBokehKernel` in `LiveDepthBokeh.metal`.
    func uniforms(outputWidth: Int, outputHeight: Int, fullRange: Bool = true) -> LiveDepthUniforms {
        LiveDepthUniforms(
            settings: SIMD4<Float>(
                max(focusDistanceMeters.isFinite ? focusDistanceMeters : 2.0, 0.1),
                max(apertureFNumber.isFinite ? apertureFNumber : 2.8, 1.2),
                max(focalLengthMm.isFinite ? focalLengthMm : 24.0, 8.0),
                min(max(maxCoCPixels.isFinite ? maxCoCPixels : 14.0, 0.0), 32.0)
            ),
            depthRange: SIMD4<Float>(
                max(nearDepthMeters.isFinite ? nearDepthMeters : 0.25, 0.05),
                max(farDepthMeters.isFinite ? farDepthMeters : 8.0, 0.5),
                Float(max(outputWidth, 1)),
                Float(max(outputHeight, 1))
            ),
            flags: SIMD4<Float>(
                visualization == .heatmap ? 1.0 : 0.0,
                isEnabled ? 1.0 : 0.0,
                fullRange ? 1.0 : 0.0,
                0.0
            )
        )
    }
}

/// 48-byte 16-byte-aligned uniform mirror of `struct LiveDepthUniforms` in
/// `Sources/Camera/Shaders/LiveDepthBokeh.metal`.
struct LiveDepthUniforms: Sendable, Equatable {
    var settings: SIMD4<Float>   // x=focusDistanceMeters, y=apertureFNumber, z=focalLengthMm (raw physical base), w=maxCoCPixels
    var depthRange: SIMD4<Float> // x=nearMeters, y=farMeters, z=outputWidth, w=outputHeight
    var flags: SIMD4<Float>      // x=visualization (0 bokeh / 1 heatmap), y=enabled, z=fullRange (1 full / 0 video), w reserved
}

/// Pure live bokeh math shared by Settings preview text, unit tests and the CPU fallback scale.
enum LiveDepthBokehMath {
    /// Circle-of-confusion radius in half-resolution live-bokeh output pixels for depth `z` meters.
    ///
    /// Simplified thin-lens approximation:
    /// `coc = |z - focus| / z · (focalMm / aperture) · scale`, clamped to `maxCoC`.
    static func circleOfConfusionPixels(
        depthMeters: Float,
        focusDistanceMeters: Float,
        apertureFNumber: Float,
        focalLengthMm: Float,
        outputWidth: Int,
        maxCoCPixels: Float = LiveDepthRenderConfiguration.maximumCoCPixels
    ) -> Float {
        let z = max(depthMeters.isFinite && depthMeters > 0.05 ? depthMeters : focusDistanceMeters, 0.05)
        let focus = max(focusDistanceMeters.isFinite ? focusDistanceMeters : 2.0, 0.1)
        let aperture = max(apertureFNumber.isFinite ? apertureFNumber : 2.8, 1.2)
        let focal = max(focalLengthMm.isFinite ? focalLengthMm : 24.0, 8.0)
        let relative = abs(z - focus) / z
        let scale = max(Float(outputWidth), 1.0) / 640.0
        let raw = relative * (focal / aperture) * 0.32 * scale
        guard raw.isFinite else { return 0 }
        return min(max(raw, 0), max(maxCoCPixels, 0))
    }

    /// Normalized heatmap coordinate in `[0, 1]` on a logarithmic near-to-far ramp.
    static func normalizedHeatmapDepth(
        depthMeters: Float,
        nearMeters: Float = 0.25,
        farMeters: Float = 8.0
    ) -> Float {
        let near = max(nearMeters, 0.05)
        let far = max(farMeters, near + 0.01)
        let z = depthMeters.isFinite && depthMeters > 0 ? depthMeters : far
        let logNear = logf(near)
        let logFar = logf(far)
        let t = (logf(min(max(z, near), far)) - logNear) / max(logFar - logNear, 1e-5)
        return min(max(t, 0), 1)
    }
}
