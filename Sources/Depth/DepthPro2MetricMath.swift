import Foundation

/// Pure Apple Depth Pro 2 (`apple/DepthPro2-coreml`) geometry and metric conversion math.
///
/// Kept free of CoreML imports so the exact formulas are unit-tested both on Windows (Swift 6.4
/// logic harness) and on the iOS Simulator (`DarkroomSessionTests`).
///
/// Model card contract:
/// * input `frame`: `(1, 3, H, W)` float16 tensor in display-referred sRGB **`[0, 1]`**; live
///   preprocessing packs the upright image aspect-preservingly with neutral mid-grey (`0.5`)
///   padding on inactive sidebars; the legacy `[0, 1]` aspect-fill helpers are retained for
///   offline parity/tests;
/// * output `inverse_depth`: `(1, H, W)` normalized by the focal length;
/// * `depthMeters = f_px / (W * inverse_depth)` with `f_px` the focal length in pixels of the
///   model's H×W frame (`W` = active function width, e.g. 640 for `res_640x360`).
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

    /// Upright, aspect-preserving fit of an image inside a Depth Pro 2 `W×H` canvas.
    ///
    /// `scale = min(modelWidth / sourceWidth, modelHeight / sourceHeight)` is applied identically
    /// to both axes (zero aspect distortion) and the source is never rotated 90°. The active
    /// rectangle is centered; pixels outside it are padded with neutral mid-grey `0.5` by the input packer and the
    /// predicted depth is cropped back to this exact interval.
    static func canvasFit(
        sourceWidth: Int,
        sourceHeight: Int,
        modelWidth: Int = DepthPro2MetricMath.defaultModelWidth,
        modelHeight: Int = DepthPro2MetricMath.defaultModelHeight
    ) -> DepthModelCanvasFit {
        let srcW = max(sourceWidth, 1)
        let srcH = max(sourceHeight, 1)
        let modelW = max(modelWidth, 1)
        let modelH = max(modelHeight, 1)
        let scale = min(Double(modelW) / Double(srcW), Double(modelH) / Double(srcH))
        let activeW = min(max(Int((Double(srcW) * scale).rounded()), 1), modelW)
        let activeH = min(max(Int((Double(srcH) * scale).rounded()), 1), modelH)
        let originX = max((modelW - activeW) / 2, 0)
        let originY = max((modelH - activeH) / 2, 0)
        return DepthModelCanvasFit(
            sourceWidth: srcW,
            sourceHeight: srcH,
            modelWidth: modelW,
            modelHeight: modelH,
            scale: scale,
            activeX: originX,
            activeY: originY,
            activeWidth: activeW,
            activeHeight: activeH
        )
    }

    /// Fraction of the upright sensor's long axis kept by the centered aspect + focal crop
    /// (`geometry.normalizedRect` already includes the focal crop zoom).
    static func longAxisCropFraction(
        orientedWidth: Int,
        orientedHeight: Int,
        normalizedWidth: Double,
        normalizedHeight: Double
    ) -> Double {
        let span = orientedWidth >= orientedHeight
            ? normalizedWidth
            : normalizedHeight
        guard span.isFinite, span > 1e-6 else { return 1.0 }
        return min(max(span, 1e-6), 1.0)
    }

    /// Effective 35 mm-equivalent focal length of the actual upright cropped frame.
    ///
    /// `physicalBaseFocal35mm` is the focal of the full sensor's long axis (e.g. 24 mm on the
    /// iPhone Main Wide). `longAxisCropFraction` is the normalized long-axis span of the crop
    /// (focal zoom × aspect-long-edge crop). A Q3 43 3:2 crop of the 24 mm sensor keeps the long
    /// axis `1 / (43 / 24)` → `24 / (24 / 43) = 43 mm`, never the 24 mm base focal.
    static func effectiveFocalLength35mm(
        physicalBaseFocal35mm: Double,
        longAxisCropFraction: Double
    ) -> Double {
        let base = physicalBaseFocal35mm.isFinite && physicalBaseFocal35mm > 0
            ? physicalBaseFocal35mm
            : 50.0
        let fraction = longAxisCropFraction.isFinite && longAxisCropFraction > 1e-6
            ? min(max(longAxisCropFraction, 1e-6), 1.0)
            : 1.0
        return max(base / fraction, 1.0)
    }

    /// Focal length in pixels of the model's `W×H` canvas after upright aspect-preserving fit.
    ///
    /// The source image's pixel focal length is `effectiveFocal35mm / 36 × longEdgePx` (36 mm
    /// is the full-frame long-edge reference used by the app's lens geometry). Scaling the image
    /// by the isotropic canvas fit scale maps that to canvas pixels; the active long edge inside
    /// the padded canvas is `fit.activeLongEdge` while the canvas itself remains `W×H`.
    static func canvasModelFocalLengthPx(
        effectiveFocalLength35mm: Double,
        sourceWidth: Int,
        sourceHeight: Int,
        modelWidth: Int = DepthPro2MetricMath.defaultModelWidth,
        modelHeight: Int = DepthPro2MetricMath.defaultModelHeight
    ) -> Double {
        let focal = effectiveFocalLength35mm.isFinite && effectiveFocalLength35mm > 0
            ? effectiveFocalLength35mm
            : 50.0
        let srcLongEdge = Double(max(max(sourceWidth, 1), max(sourceHeight, 1)))
        let fit = canvasFit(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        return max((focal / 36.0) * srcLongEdge * fit.scale, minimumModelFocalLengthPx)
    }

    /// Crops the active (unpadded) region out of a model-canvas depth output and bilinearly
    /// resamples it back onto the exact full source frame (`targetWidth × targetHeight`).
    static func resampleUnpaddedDepth(
        output: ModelDepthOutput,
        fit: DepthModelCanvasFit,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Double] {
        guard targetWidth > 0, targetHeight > 0 else { return [] }
        let canvasW = output.width
        let canvasH = output.height
        guard canvasW > 0, canvasH > 0,
              output.depthMeters.count >= canvasW * canvasH,
              fit.activeWidth > 0, fit.activeHeight > 0 else {
            return [Double](repeating: 3.0, count: max(targetWidth * targetHeight, 0))
        }
        let activeX = Double(min(max(fit.activeX, 0), canvasW - 1))
        let activeY = Double(min(max(fit.activeY, 0), canvasH - 1))
        let activeW = Double(min(max(fit.activeWidth, 1), canvasW - Int(activeX)))
        let activeH = Double(min(max(fit.activeHeight, 1), canvasH - Int(activeY)))
        let stepX = activeW / Double(targetWidth)
        let stepY = activeH / Double(targetHeight)
        var depth = [Double](repeating: 3.0, count: targetWidth * targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(
                max(activeY + (Double(y) + 0.5) * stepY - 0.5, activeY),
                activeY + activeH - 1.0
            )
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, canvasH - 1)
            let fy = sourceY - Double(y0)
            for x in 0..<targetWidth {
                let sourceX = min(
                    max(activeX + (Double(x) + 0.5) * stepX - 0.5, activeX),
                    activeX + activeW - 1.0
                )
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, canvasW - 1)
                let fx = sourceX - Double(x0)
                let v00 = output.depthMeters[y0 * canvasW + x0]
                let v10 = output.depthMeters[y0 * canvasW + x1]
                let v01 = output.depthMeters[y1 * canvasW + x0]
                let v11 = output.depthMeters[y1 * canvasW + x1]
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
