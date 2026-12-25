import Foundation

/// Pure Apple Depth Pro 2 (`apple/DepthPro2-coreml`) geometry and metric conversion math.
///
/// Kept free of CoreML imports so the exact formulas are unit-tested both on Windows (Swift 6.4
/// logic harness) and on the iOS Simulator (`DarkroomSessionTests`).
///
/// Model card contract:
/// * input `frame`: `(1, 3, 480, 854)` RGB in `[0, 1]`, prepared with Apple's aspect-fill crop;
/// * output `inverse_depth`: `(1, 480, 854)` normalized by the focal length;
/// * `depthMeters = f_px / (W * inverse_depth)` with `f_px` the focal length in pixels of the
///   model's H×W frame (`W = 854`).
enum DepthPro2MetricMath {
    static let defaultModelWidth = 854
    static let defaultModelHeight = 480
    /// Minimum clamp for `inverse_depth` (Apple's formula guards against division by zero).
    static let minimumNormalizedInverseDepth: Double = 1e-6
    /// Bias the 35mm-equivalent focal length when the rounded crop would otherwise be degenerate.
    static let minimumModelFocalLengthPx: Double = 1.0
    /// Sanity bounds for resampled metric depth (meters).
    static let minimumDepthMeters: Double = 0.05
    static let maximumDepthMeters: Double = 10_000.0

    /// Apple metric conversion for one `inverse_depth` sample:
    /// `depthMeters = focalLengthPx / (W * max(normalizedInverseDepth, 1e-6))`.
    static func metricDepthMeters(
        normalizedInverseDepth: Float,
        modelWidth: Int,
        focalLengthPx: Double
    ) -> Double {
        let width = Double(max(modelWidth, 1))
        let focal = focalLengthPx.isFinite && focalLengthPx > 0 ? focalLengthPx : 1.0
        let raw = normalizedInverseDepth.isFinite ? Double(normalizedInverseDepth) : 0
        let inverse = max(raw, minimumNormalizedInverseDepth)
        let depth = focal / (width * inverse)
        return depth.isFinite && depth > 0 ? depth : 0
    }

    /// Consistent inverse metric depth (`1 / depthMeters`) stored inside `MetricDepthMap`:
    /// `inverseDepth = W * max(normalizedInverseDepth, 1e-6) / f_px`.
    static func inverseDepth(
        normalizedInverseDepth: Float,
        modelWidth: Int,
        focalLengthPx: Double
    ) -> Double {
        let depth = metricDepthMeters(
            normalizedInverseDepth: normalizedInverseDepth,
            modelWidth: modelWidth,
            focalLengthPx: focalLengthPx
        )
        return depth > 0 ? 1.0 / depth : 0
    }

    /// Camera pixel focal length on the source frame (`f_eq / 36 × sourceWidth`; cropping keeps it).
    static func sourceFocalLengthPx(equivalentFocalLength35mm: Double, sourceWidth: Int) -> Double {
        let focal = equivalentFocalLength35mm.isFinite && equivalentFocalLength35mm > 0
            ? equivalentFocalLength35mm
            : 50.0
        return max((focal / 36.0) * Double(max(sourceWidth, 1)), minimumModelFocalLengthPx)
    }

    /// Focal length in pixels of the model's `modelWidth × modelHeight` frame: the source camera's
    /// pixel focal length scaled by the aspect-fill crop (`modelWidth / cropWidthPx`).
    static func modelFocalLengthPx(
        equivalentFocalLength35mm: Double,
        sourceWidth: Int,
        cropWidthPx: Int,
        modelWidth: Int
    ) -> Double {
        let sourceFocal = sourceFocalLengthPx(
            equivalentFocalLength35mm: equivalentFocalLength35mm,
            sourceWidth: sourceWidth
        )
        let scale = Double(max(modelWidth, 1)) / Double(max(cropWidthPx, 1))
        return max(sourceFocal * scale, minimumModelFocalLengthPx)
    }

    /// Aspect-fill scale (`max(W/w, H/h)`) with a centered crop of the region
    /// `[x0, x1) × [y0, y1)` onto the model's H×W frame.
    static func aspectFillCrop(
        x0: Int,
        y0: Int,
        x1: Int,
        y1: Int,
        modelWidth: Int = DepthPro2MetricMath.defaultModelWidth,
        modelHeight: Int = DepthPro2MetricMath.defaultModelHeight
    ) -> DepthModelCrop {
        let left = max(x0, 0)
        let top = max(y0, 0)
        let right = max(x1, left + 1)
        let bottom = max(y1, top + 1)
        let regionWidth = right - left
        let regionHeight = bottom - top
        let targetWidth = max(modelWidth, 1)
        let targetHeight = max(modelHeight, 1)
        let fillScale = max(
            Double(targetWidth) / Double(regionWidth),
            Double(targetHeight) / Double(regionHeight)
        )
        let cropWidth = min(max(Int((Double(targetWidth) / fillScale).rounded()), 1), regionWidth)
        let cropHeight = min(max(Int((Double(targetHeight) / fillScale).rounded()), 1), regionHeight)
        let cropX0 = left + (regionWidth - cropWidth) / 2
        let cropY0 = top + (regionHeight - cropHeight) / 2
        return DepthModelCrop(x0: cropX0, y0: cropY0, x1: cropX0 + cropWidth, y1: cropY0 + cropHeight)
    }

    /// Resamples one model depth output (covering `crop`, in absolute source pixels) onto a
    /// `targetWidth × targetHeight` canvas that spans the source region
    /// `[regionX0, regionX0 + regionWidth) × [regionY0, regionY0 + regionHeight)`.
    ///
    /// Canvas pixels outside the aspect-fill crop replicate the nearest crop-edge depth so the
    /// depth field always covers the full frame / tile. Bilinear sampling in metric depth.
    static func resampleDepthMeters(
        output: ModelDepthOutput,
        crop: DepthModelCrop,
        regionX0: Double,
        regionY0: Double,
        regionWidth: Double,
        regionHeight: Double,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Double] {
        guard targetWidth > 0, targetHeight > 0 else { return [] }
        guard output.width > 0, output.height > 0, crop.width > 0, crop.height > 0,
              output.depthMeters.count >= output.width * output.height,
              regionWidth > 0, regionHeight > 0 else {
            return [Double](repeating: 3.0, count: max(targetWidth * targetHeight, 0))
        }
        var depth = [Double](repeating: 3.0, count: targetWidth * targetHeight)
        let cropX0 = Double(crop.x0)
        let cropY0 = Double(crop.y0)
        let cropW = Double(crop.width)
        let cropH = Double(crop.height)
        let sourceW = output.width
        let sourceH = output.height
        let stepX = regionWidth / Double(targetWidth)
        let stepY = regionHeight / Double(targetHeight)
        for y in 0..<targetHeight {
            let sourceY = regionY0 + (Double(y) + 0.5) * stepY
            let v = min(max((sourceY - cropY0) / cropH, 0.0), 1.0)
            let modelY = min(max(v * Double(sourceH) - 0.5, 0.0), Double(sourceH - 1))
            let y0 = Int(floor(modelY))
            let y1 = min(y0 + 1, sourceH - 1)
            let fy = modelY - Double(y0)
            for x in 0..<targetWidth {
                let sourceX = regionX0 + (Double(x) + 0.5) * stepX
                let u = min(max((sourceX - cropX0) / cropW, 0.0), 1.0)
                let modelX = min(max(u * Double(sourceW) - 0.5, 0.0), Double(sourceW - 1))
                let x0 = Int(floor(modelX))
                let x1 = min(x0 + 1, sourceW - 1)
                let fx = modelX - Double(x0)
                let v00 = output.depthMeters[y0 * sourceW + x0]
                let v10 = output.depthMeters[y0 * sourceW + x1]
                let v01 = output.depthMeters[y1 * sourceW + x0]
                let v11 = output.depthMeters[y1 * sourceW + x1]
                let top = v00 * (1 - fx) + v10 * fx
                let bottom = v01 * (1 - fx) + v11 * fx
                let sampled = top * (1 - fy) + bottom * fy
                let safe = sampled.isFinite && sampled > 0
                    ? min(max(sampled, minimumDepthMeters), maximumDepthMeters)
                    : 3.0
                depth[y * targetWidth + x] = safe
            }
        }
        return depth
    }
}
