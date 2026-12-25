import Foundation

/// Result of Huber IRLS affine alignment `d_aligned = a * d_tile + b`.
struct HuberAffineResult: Sendable, Equatable {
    let a: Double
    let b: Double
    let r2: Double
    let inlierRMSE: Double
    let iterations: Int
    let valid: Bool

    static let invalid = HuberAffineResult(
        a: 1.0,
        b: 0.0,
        r2: 0.0,
        inlierRMSE: .infinity,
        iterations: 0,
        valid: false
    )
}

/// Per-tile taper flags (top, left, bottom, right) for raised-cosine seam blending.
struct TileTaper: Sendable, Equatable {
    let top: Bool
    let left: Bool
    let bottom: Bool
    let right: Bool

    init(top: Bool = true, left: Bool = true, bottom: Bool = true, right: Bool = true) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }
}

/// One aligned depth tile positioned on the fusion canvas (row-major `values`).
struct DepthTile: Sendable, Equatable {
    let values: [Double]
    let width: Int
    let height: Int
    let y0: Int
    let x0: Int
    let taper: TileTaper

    init(
        values: [Double],
        width: Int,
        height: Int,
        y0: Int = 0,
        x0: Int = 0,
        taper: TileTaper = TileTaper()
    ) {
        self.values = values
        self.width = width
        self.height = height
        self.y0 = y0
        self.x0 = x0
        self.taper = taper
    }
}

/// Pure deterministic Stages 3–5 depth tiling math mirroring `ref_optical_23.py`.
///
/// * Stage 3 — Huber IRLS (`delta = 0.05` m) affine alignment + rejection (`a <= 0` or `R² < 0.6`).
/// * Stage 4 — Separable 2D raised-cosine weights across overlap bands, normalized by weight sum.
/// * Stage 5 — High-frequency contour fusion: `D_global + (Δ - Gaussian_lowpass(Δ))`.
enum TiledDepthFusion {
    // MARK: - Stage 3: Huber IRLS affine alignment

    /// Solves `d_aligned = a * d_tile + b` robustly against `dGlobal` using Huber IRLS.
    ///
    /// Mirrors `ref_optical_23.huber_irls_affine` (float64). Invalid tiles (fewer than
    /// 4 finite samples, near-zero variance, `a <= 0`, or `R² < minR2`) return
    /// `a = 1, b = 0, valid = false` so callers fall back to `D_global`.
    static func huberIRLSAffine(
        dTile: [Double],
        dGlobal: [Double],
        delta: Double = 0.05,
        maxIter: Int = 40,
        tol: Double = 1e-10,
        minR2: Double = 0.6
    ) -> HuberAffineResult {
        let count = dTile.count
        guard count == dGlobal.count, count >= 4 else { return .invalid }

        var finiteMask = [Double](repeating: 0, count: count)
        var xf = [Double](repeating: 0, count: count)
        var yf = [Double](repeating: 0, count: count)
        var finiteCount = 0
        var sumX = 0.0
        for index in 0..<count {
            let x = dTile[index]
            let y = dGlobal[index]
            if x.isFinite, y.isFinite {
                finiteMask[index] = 1.0
                xf[index] = x
                yf[index] = y
                finiteCount += 1
                sumX += x
            }
        }
        guard finiteCount >= 4 else { return .invalid }

        let meanX = sumX / Double(finiteCount)
        var varianceX = 0.0
        for index in 0..<count where finiteMask[index] > 0 {
            let d = xf[index] - meanX
            varianceX += d * d
        }
        varianceX /= Double(finiteCount)
        guard varianceX >= 1e-12 else { return .invalid }

        // Initial weighted least-squares fit (weights = finite mask).
        var sw = 0.0
        var xm = 0.0
        var ym = 0.0
        for index in 0..<count {
            let w = finiteMask[index]
            sw += w
            xm += w * xf[index]
            ym += w * yf[index]
        }
        guard sw >= 4.0 else { return .invalid }
        xm /= sw
        ym /= sw
        var numerator = 0.0
        var denominator = 0.0
        for index in 0..<count {
            let w = finiteMask[index]
            let dx = xf[index] - xm
            numerator += w * dx * (yf[index] - ym)
            denominator += w * dx * dx
        }
        var a = numerator / max(denominator, 1e-15)
        var b = ym - a * xm

        var iterations = 0
        for iteration in 1...max(maxIter, 1) {
            iterations = iteration
            var swNew = 0.0
            var sumWX = 0.0
            var sumWY = 0.0
            for index in 0..<count {
                let wBase = finiteMask[index]
                guard wBase > 0 else { continue }
                let residual = yf[index] - (a * xf[index] + b)
                let absR = abs(residual)
                let huber = absR <= delta ? 1.0 : delta / max(absR, 1e-12)
                let w = wBase * huber
                swNew += w
                sumWX += w * xf[index]
                sumWY += w * yf[index]
            }
            if swNew < 4.0 { break }
            let xmNew = sumWX / swNew
            let ymNew = sumWY / swNew
            var denomNew = 0.0
            var numNew = 0.0
            for index in 0..<count {
                let wBase = finiteMask[index]
                guard wBase > 0 else { continue }
                let residual = yf[index] - (a * xf[index] + b)
                let absR = abs(residual)
                let huber = absR <= delta ? 1.0 : delta / max(absR, 1e-12)
                let w = wBase * huber
                let dx = xf[index] - xmNew
                denomNew += w * dx * dx
                numNew += w * dx * (yf[index] - ymNew)
            }
            if denomNew < 1e-15 { break }
            let aNew = numNew / denomNew
            let bNew = ymNew - aNew * xmNew
            let deltaA = abs(aNew - a)
            let deltaB = abs(bNew - b)
            a = aNew
            b = bNew
            if deltaA < tol, deltaB < tol { break }
        }

        // Final robust weights, R² and inlier RMSE at the converged (a, b).
        var sumWR = 0.0
        var sumWYFinal = 0.0
        var residualSquares = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let wBase = finiteMask[index]
            guard wBase > 0 else { continue }
            let residual = yf[index] - (a * xf[index] + b)
            residualSquares[index] = residual * residual
            let absR = abs(residual)
            let huber = absR <= delta ? 1.0 : delta / max(absR, 1e-12)
            let w = wBase * huber
            sumWR += w
            sumWYFinal += w * yf[index]
        }
        let weightSum = max(sumWR, 1e-12)
        let weightedMeanY = sumWYFinal / weightSum
        var ssRes = 0.0
        var ssTot = 0.0
        for index in 0..<count {
            let wBase = finiteMask[index]
            guard wBase > 0 else { continue }
            let residual = yf[index] - (a * xf[index] + b)
            let absR = abs(residual)
            let huber = absR <= delta ? 1.0 : delta / max(absR, 1e-12)
            let w = wBase * huber
            ssRes += w * residualSquares[index]
            let dy = yf[index] - weightedMeanY
            ssTot += w * dy * dy
        }
        let r2 = 1.0 - ssRes / max(ssTot, 1e-15)

        let inlierThreshold = max(delta * 2.0, 1e-6)
        var inlierCount = 0
        var inlierSumSquares = 0.0
        for index in 0..<count where finiteMask[index] > 0 {
            let residual = yf[index] - (a * xf[index] + b)
            if abs(residual) <= inlierThreshold {
                inlierCount += 1
                inlierSumSquares += residual * residual
            }
        }
        let inlierRMSE = inlierCount > 0
            ? sqrt(inlierSumSquares / Double(inlierCount))
            : Double.infinity

        let valid = a > 0.0 && r2 >= minR2
        if !valid {
            a = 1.0
            b = 0.0
        }
        return HuberAffineResult(
            a: a,
            b: b,
            r2: r2,
            inlierRMSE: inlierRMSE,
            iterations: iterations,
            valid: valid
        )
    }

    /// Applies Huber IRLS alignment; invalid tiles fall back to `dGlobal` unchanged.
    static func alignDepthTile(
        dTile: [Double],
        dGlobal: [Double],
        delta: Double = 0.05,
        minR2: Double = 0.6
    ) -> (aligned: [Double], result: HuberAffineResult) {
        let result = huberIRLSAffine(dTile: dTile, dGlobal: dGlobal, delta: delta, minR2: minR2)
        guard result.valid, dTile.count == dGlobal.count else {
            return (dGlobal, result)
        }
        var aligned = [Double](repeating: 0, count: dTile.count)
        for index in 0..<dTile.count {
            aligned[index] = result.a * dTile[index] + result.b
        }
        return (aligned, result)
    }

    // MARK: - Stage 4: separable 2D raised-cosine seam blending

    /// Half-cosine ramp 0 → 1 (`up == true`) or 1 → 0 over `count` samples.
    static func raisedCosineRamp(count: Int, up: Bool = true) -> [Double] {
        guard count > 0 else { return [] }
        var ramp = [Double](repeating: 0, count: count)
        let denominator = Double(count)
        for index in 0..<count {
            let t = (Double(index) + 0.5) / denominator
            ramp[index] = 0.5 - 0.5 * cos(Double.pi * t)
        }
        return up ? ramp : ramp.reversed()
    }

    /// Separable 2D raised-cosine weight window for one tile (row-major `height × width`).
    static func tileWindow(
        height: Int,
        width: Int,
        overlap: Int,
        taper: TileTaper
    ) -> [Double] {
        guard height > 0, width > 0 else { return [] }
        let overlapH = min(overlap, max(height / 2, 1))
        let overlapW = min(overlap, max(width / 2, 1))
        var wy = [Double](repeating: 1.0, count: height)
        var wx = [Double](repeating: 1.0, count: width)
        if taper.top {
            let ramp = raisedCosineRamp(count: overlapH, up: true)
            for index in 0..<overlapH { wy[index] *= ramp[index] }
        }
        if taper.bottom {
            let ramp = raisedCosineRamp(count: overlapH, up: false)
            for index in 0..<overlapH { wy[height - overlapH + index] *= ramp[index] }
        }
        if taper.left {
            let ramp = raisedCosineRamp(count: overlapW, up: true)
            for index in 0..<overlapW { wx[index] *= ramp[index] }
        }
        if taper.right {
            let ramp = raisedCosineRamp(count: overlapW, up: false)
            for index in 0..<overlapW { wx[width - overlapW + index] *= ramp[index] }
        }
        var window = [Double](repeating: 0, count: height * width)
        for y in 0..<height {
            let wyValue = wy[y]
            let rowOffset = y * width
            for x in 0..<width {
                window[rowOffset + x] = wyValue * wx[x]
            }
        }
        return window
    }

    /// Composites aligned tiles with separable 2D raised-cosine weights, normalized by weight sum.
    static func raisedCosineBlend(
        tiles: [DepthTile],
        canvasWidth: Int,
        canvasHeight: Int,
        overlap: Int
    ) -> [Double] {
        let total = max(canvasWidth * canvasHeight, 0)
        guard total > 0 else { return [] }
        var accumulator = [Double](repeating: 0, count: total)
        var weightSum = [Double](repeating: 0, count: total)

        for tile in tiles {
            guard tile.width > 0, tile.height > 0, tile.values.count == tile.width * tile.height else {
                continue
            }
            let window = tileWindow(
                height: tile.height,
                width: tile.width,
                overlap: overlap,
                taper: tile.taper
            )
            let yStart = max(tile.y0, 0)
            let yEnd = min(tile.y0 + tile.height, canvasHeight)
            let xStart = max(tile.x0, 0)
            let xEnd = min(tile.x0 + tile.width, canvasWidth)
            guard yStart < yEnd, xStart < xEnd else { continue }
            for y in yStart..<yEnd {
                let tileY = y - tile.y0
                let canvasRow = y * canvasWidth
                let tileRow = tileY * tile.width
                for x in xStart..<xEnd {
                    let tileX = x - tile.x0
                    let tileIndex = tileRow + tileX
                    let canvasIndex = canvasRow + x
                    let weight = window[tileIndex]
                    accumulator[canvasIndex] += tile.values[tileIndex] * weight
                    weightSum[canvasIndex] += weight
                }
            }
        }

        for index in 0..<total {
            accumulator[index] /= max(weightSum[index], 1e-12)
        }
        return accumulator
    }

    // MARK: - Stage 5: high-frequency contour fusion

    /// Separable Gaussian filter with scipy-compatible radius (`truncate = 4`) and nearest edges.
    static func gaussianFilterNearest(
        _ values: [Double],
        width: Int,
        height: Int,
        sigma: Double
    ) -> [Double] {
        guard width > 0, height > 0, values.count == width * height else { return values }
        let s = max(sigma, 1e-6)
        let radius = Int(4.0 * s + 0.5)
        guard radius > 0 else { return values }
        var weights = [Double](repeating: 0, count: 2 * radius + 1)
        var weightSum = 0.0
        for index in 0..<(2 * radius + 1) {
            let offset = Double(index - radius) / s
            let weight = exp(-0.5 * offset * offset)
            weights[index] = weight
            weightSum += weight
        }
        for index in weights.indices { weights[index] /= weightSum }

        var horizontal = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            let rowOffset = y * width
            for x in 0..<width {
                var sum = 0.0
                for k in -radius...radius {
                    var sx = x + k
                    if sx < 0 { sx = 0 } else if sx >= width { sx = width - 1 }
                    sum += weights[k + radius] * values[rowOffset + sx]
                }
                horizontal[rowOffset + x] = sum
            }
        }

        var output = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var sum = 0.0
                for k in -radius...radius {
                    var sy = y + k
                    if sy < 0 { sy = 0 } else if sy >= height { sy = height - 1 }
                    sum += weights[k + radius] * horizontal[sy * width + x]
                }
                output[y * width + x] = sum
            }
        }
        return output
    }

    /// Default Stage 5 low-pass sigma ≈ 2.5% of image width (clamped at 0.5 px).
    static func defaultFusionSigma(width: Int) -> Double {
        max(0.025 * Double(max(width, 1)), 0.5)
    }

    /// Adds only high-frequency tile residual onto the upsampled global metric baseline:
    /// `Δ = D_tiled - D_global`, `D_fused = D_global + (Δ - Gaussian_lowpass(Δ))`.
    static func highFrequencyContourFusion(
        dTiled: [Double],
        dGlobalUp: [Double],
        width: Int,
        height: Int,
        sigmaPx: Double? = nil
    ) -> [Double] {
        guard width > 0, height > 0,
              dTiled.count == width * height,
              dGlobalUp.count == width * height else {
            return dGlobalUp
        }
        let sigma = max(sigmaPx ?? defaultFusionSigma(width: width), 0.5)
        let count = width * height
        var delta = [Double](repeating: 0, count: count)
        for index in 0..<count {
            delta[index] = dTiled[index] - dGlobalUp[index]
        }
        let deltaLow = gaussianFilterNearest(delta, width: width, height: height, sigma: sigma)
        var fused = [Double](repeating: 0, count: count)
        for index in 0..<count {
            fused[index] = dGlobalUp[index] + (delta[index] - deltaLow[index])
        }
        return fused
    }
}
