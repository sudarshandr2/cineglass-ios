import Foundation

/// Pure, platform-independent Stage 14 histogram → layer-center math.
///
/// Mirrors the host-side parts of `partition_foreground_layers` in
/// `Tests/PythonReference/ref_optical_23.py`: log-spaced bin percentiles,
/// Gaussian histogram smoothing (sigma 1.15, nearest edge mode), local-maximum
/// peak picking, 25% log-distance merging, 4.5% height pruning, and a cap of
/// `maxLayers` centers sorted far → near (ascending |CoC|).
enum OcclusionLayerMath {
    static let statsBins = 256
    static let weightedBins = 48
    static let smoothSigma = 1.15
    static let mergeLogDistance = 0.25
    static let peakHeightFraction = 0.045
    static let defaultMaxLayers = 4

    /// Geometric bin center for log-spaced bins over `[rangeMin, rangeMax]`.
    static func binCenter(index: Int, count: Int, rangeMin: Double, rangeMax: Double) -> Double {
        guard count > 0 else { return rangeMin }
        let safeMin = max(rangeMin, 1e-6)
        let safeMax = max(rangeMax, safeMin * 1.000001)
        let logMin = log(safeMin)
        let logMax = log(safeMax)
        let t = (Double(index) + 0.5) / Double(count)
        return exp(logMin + t * (logMax - logMin))
    }

    /// Percentile from a log-spaced histogram (bin centers, matching `np.percentile` bulk).
    static func percentile(
        _ histogram: [UInt32],
        percentile: Double,
        rangeMin: Double,
        rangeMax: Double
    ) -> Double {
        let count = histogram.count
        guard count > 0 else { return rangeMin }
        var total = 0.0
        for value in histogram {
            total += Double(value)
        }
        guard total > 0 else { return rangeMin }
        let target = min(max(percentile, 0.0), 1.0) * total
        var cumulative = 0.0
        var chosen = count - 1
        for (index, value) in histogram.enumerated() {
            cumulative += Double(value)
            if cumulative >= target {
                chosen = index
                break
            }
        }
        return binCenter(index: chosen, count: count, rangeMin: rangeMin, rangeMax: rangeMax)
    }

    /// Median from a log-spaced histogram.
    static func median(_ histogram: [UInt32], rangeMin: Double, rangeMax: Double) -> Double {
        percentile(histogram, percentile: 0.5, rangeMin: rangeMin, rangeMax: rangeMax)
    }

    /// Gaussian smoothing of a 1D histogram with nearest-edge replication.
    static func smoothHistogram(_ histogram: [UInt32], sigma: Double) -> [Double] {
        let count = histogram.count
        guard count > 0 else { return [] }
        let safeSigma = max(sigma, 1e-3)
        let radius = max(Int(ceil(4.0 * safeSigma)), 1)
        var weights = [Double](repeating: 0, count: 2 * radius + 1)
        var weightSum = 0.0
        for k in -radius...radius {
            let w = exp(-0.5 * Double(k * k) / (safeSigma * safeSigma))
            weights[k + radius] = w
            weightSum += w
        }
        if weightSum > 0 {
            for index in weights.indices {
                weights[index] /= weightSum
            }
        }
        var result = [Double](repeating: 0, count: count)
        for i in 0..<count {
            var sum = 0.0
            for k in -radius...radius {
                let j = min(max(i + k, 0), count - 1)
                sum += Double(histogram[j]) * weights[k + radius]
            }
            result[i] = sum
        }
        return result
    }

    /// Log-spaced bin edges over `[sMin, sMax]` (matches `np.geomspace`).
    static func geometricEdges(sMin: Double, sMax: Double, bins: Int) -> [Double] {
        let n = max(bins, 1)
        let safeMin = max(sMin, 1e-6)
        let safeMax = max(sMax, safeMin * 1.000001)
        let logMin = log(safeMin)
        let logMax = log(safeMax)
        var edges = [Double](repeating: 0, count: n + 1)
        for i in 0...n {
            let t = Double(i) / Double(n)
            edges[i] = exp(logMin + t * (logMax - logMin))
        }
        return edges
    }

    /// Minimum peak-to-valley ratio required to consider a local maximum a real
    /// layer peak (rejects small ripples on a continuous blur ramp).
    static let peakProminenceRatio = 1.6

    /// Selects true layer peaks from a smoothed histogram, rejecting shallow
    /// ripples on monotonic ramps via topographic prominence.
    static func prominentPeakIndices(smooth: [Double], ratio: Double = peakProminenceRatio) -> [Int] {
        let count = smooth.count
        guard count > 0 else { return [] }
        guard let globalMax = smooth.max(), globalMax > 0 else { return [] }
        var indices: [Int] = []
        for i in 0..<count {
            let left = i > 0 ? smooth[i - 1] : -1.0
            let right = i < count - 1 ? smooth[i + 1] : -1.0
            guard smooth[i] > 0.0, smooth[i] >= left, smooth[i] >= right else { continue }
            if smooth[i] >= globalMax * 0.999 {
                indices.append(i)
                continue
            }
            // Nearest strictly taller peak on the left.
            var leftValley = 0.0
            var foundLeft = false
            var j = i - 1
            while j >= 0 {
                if smooth[j] > smooth[i] {
                    foundLeft = true
                    break
                }
                j -= 1
            }
            if foundLeft {
                var minimum = smooth[i]
                for k in j...i {
                    minimum = min(minimum, smooth[k])
                }
                leftValley = minimum
            }
            // Nearest strictly taller peak on the right.
            var rightValley = 0.0
            var foundRight = false
            var m = i + 1
            while m < count {
                if smooth[m] > smooth[i] {
                    foundRight = true
                    break
                }
                m += 1
            }
            if foundRight {
                var minimum = smooth[i]
                for k in i...m {
                    minimum = min(minimum, smooth[k])
                }
                rightValley = minimum
            }
            let valley = max(leftValley, rightValley)
            if valley <= 1e-12 || smooth[i] / valley >= ratio {
                indices.append(i)
            }
        }
        return indices
    }

    /// Picks merged/deduplicated peak centers from a weighted histogram.
    static func peakCenters(
        weightedHistogram: [UInt32],
        edges: [Double],
        maxLayers: Int = OcclusionLayerMath.defaultMaxLayers
    ) -> [Double] {
        let count = weightedHistogram.count
        guard count > 0, edges.count == count + 1 else { return [] }
        let smooth = smoothHistogram(weightedHistogram, sigma: smoothSigma)
        let peakIndices = prominentPeakIndices(smooth: smooth)
        var peaks: [(height: Double, center: Double)] = []
        for i in peakIndices {
            let center = (max(edges[i], 1e-9) * max(edges[i + 1], 1e-9)).squareRoot()
            peaks.append((smooth[i], center))
        }
        guard !peaks.isEmpty else { return [] }
        peaks.sort { $0.height > $1.height }
        var merged: [(height: Double, center: Double)] = []
        for peak in peaks {
            var keep = true
            for existing in merged {
                if abs(log(peak.center / existing.center)) <= mergeLogDistance {
                    keep = false
                    break
                }
            }
            if keep {
                merged.append(peak)
            }
        }
        guard let maxPeak = merged.map(\.height).max(), maxPeak > 0 else { return [] }
        merged = merged.filter { $0.height >= peakHeightFraction * maxPeak }
        merged.sort { $0.height > $1.height }
        let capped = merged.prefix(max(maxLayers, 1))
        return capped.map(\.center).sorted()
    }

    /// Selects final ascending (far → near) layer centers from the two GPU histograms.
    static func selectCenters(
        valueHistogram: [UInt32],
        weightedHistogram: [UInt32]?,
        sMin: Double,
        sMax: Double,
        bgThreshold: Double,
        sRangeMax: Double,
        maxLayers: Int = OcclusionLayerMath.defaultMaxLayers,
        fgCount: Int
    ) -> [Double] {
        guard fgCount > 0, !valueHistogram.isEmpty else { return [] }
        if sMax <= sMin * 1.02 {
            let medianValue = median(valueHistogram, rangeMin: bgThreshold, rangeMax: sRangeMax)
            return [max(medianValue, bgThreshold)]
        }
        guard let weighted = weightedHistogram, !weighted.isEmpty else {
            let medianValue = median(valueHistogram, rangeMin: bgThreshold, rangeMax: sRangeMax)
            return [max(medianValue, bgThreshold)]
        }
        let edges = geometricEdges(sMin: sMin, sMax: sMax * 1.001, bins: weighted.count)
        let centers = peakCenters(weightedHistogram: weighted, edges: edges, maxLayers: maxLayers)
        if centers.isEmpty {
            let medianValue = median(valueHistogram, rangeMin: bgThreshold, rangeMax: sRangeMax)
            return [max(medianValue, bgThreshold)]
        }
        return centers
    }

    /// Contiguous geometric layer bounds (far → near) for the occlusion uniforms.
    static func layerBounds(centers: [Double]) -> (mins: [Float], maxs: [Float]) {
        let count = centers.count
        guard count > 0 else { return ([], []) }
        var mins = [Float](repeating: 0, count: count)
        var maxs = [Float](repeating: 0, count: count)
        for k in 0..<count {
            let c = max(centers[k], 1e-6)
            let lower: Double
            if k == 0 {
                lower = count > 1 ? (c * c / max(centers[1], 1e-6)) : c * 0.5
            } else {
                lower = (max(centers[k - 1], 1e-6) * c).squareRoot()
            }
            let upper: Double
            if k == count - 1 {
                upper = count > 1 ? (c * c / max(centers[k - 1], 1e-6)) : c * 2.0
            } else {
                upper = (c * max(centers[k + 1], 1e-6)).squareRoot()
            }
            mins[k] = Float(max(lower, 1e-4))
            maxs[k] = Float(max(upper, lower * 1.01))
        }
        return (mins, maxs)
    }
}
