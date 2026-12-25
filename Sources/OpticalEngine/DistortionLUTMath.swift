import Foundation

/// Pure, platform-independent Stage 23 Brown-Conrady distortion LUT math.
///
/// Mirrors `build_distortion_lut` in `Tests/PythonReference/ref_optical_23.py`:
/// distorted radius `r' = r (1 + k1 r^2 + k2 r^4)` normalized by the frame
/// half-diagonal (corner = 1.0), inverted per destination pixel with Newton
/// iterations. A subtle automatic edge crop (`cropScale <= 1`) scales the
/// destination radius so barrel distortion never samples beyond the source
/// frame, eliminating black corners.
enum DistortionLUTMath {
    /// Subtle edge auto-crop that keeps every warped source coordinate inside the frame.
    ///
    /// For barrel distortion (`k1 + k2 < 0`) the distorted corner `f(1) = 1 + k1 + k2`
    /// is below 1; scaling the destination radius by `f(1)` maps the destination corner
    /// exactly onto the source corner. Pincushion lenses (`f(1) > 1`) keep `cropScale = 1`
    /// because their source coordinates already fall inside the frame.
    static func autoCropScale(k1: Float, k2: Float) -> Float {
        guard k1.isFinite, k2.isFinite else { return 1 }
        let corner = 1.0 + k1 + k2
        if corner >= 1.0 { return 1.0 }
        return max(corner, 0.35)
    }

    /// Computes the row-major `RG32Float` source-coordinate LUT `(sx, sy)` plus crop scale.
    ///
    /// Output contains `width * height * 2` floats: source x, source y per pixel.
    static func lutValues(
        width: Int,
        height: Int,
        k1: Float,
        k2: Float,
        iterations: Int = 8
    ) -> (values: [Float], cropScale: Float) {
        let w = max(width, 1)
        let h = max(height, 1)
        let cropScale = autoCropScale(k1: k1, k2: k2)
        var values = [Float](repeating: 0, count: w * h * 2)
        let cx = 0.5 * Double(w - 1)
        let cy = 0.5 * Double(h - 1)
        let halfDiag = max((0.25 * Double(w) * Double(w) + 0.25 * Double(h) * Double(h)).squareRoot(), 1e-9)
        let kk1 = Double(k1)
        let kk2 = Double(k2)
        let crop = Double(cropScale)
        let iterCount = max(iterations, 1)
        for y in 0..<h {
            for x in 0..<w {
                let dx = Double(x) - cx
                let dy = Double(y) - cy
                let rd = (dx * dx + dy * dy).squareRoot() / halfDiag
                let target = rd * crop
                var rs = target
                for _ in 0..<iterCount {
                    let rs2 = rs * rs
                    let rs4 = rs2 * rs2
                    let f = rs * (1.0 + kk1 * rs2 + kk2 * rs4) - target
                    var df = 1.0 + 3.0 * kk1 * rs2 + 5.0 * kk2 * rs4
                    if abs(df) <= 1e-6 {
                        df = df < 0 ? -1e-6 : 1e-6
                    }
                    rs -= f / df
                    rs = min(max(rs, 0.0), 4.0)
                }
                let scale = rd > 1e-9 ? (rs / rd) : crop
                let sx = min(max(cx + dx * scale, 0.0), Double(w - 1))
                let sy = min(max(cy + dy * scale, 0.0), Double(h - 1))
                let index = (y * w + x) * 2
                values[index] = Float(sx)
                values[index + 1] = Float(sy)
            }
        }
        return (values, cropScale)
    }
}
