import Foundation

/// Pure Stage 6 focus-plane median helpers (mirrors `ref_optical_23.median_focus_distance`).
enum FocusPlaneMath {
    /// Returns the median of valid positive finite values in a `(2r+1)` window around `(x, y)`.
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[middle]
        }
        return 0.5 * (sorted[middle - 1] + sorted[middle])
    }

    /// Stage 6 median metric depth (meters) from a metric-depth map (meters).
    ///
    /// Default `radius = 2` corresponds to the 5×5 focus tap window.
    static func medianFocusDistance(
        depthMeters: [Float],
        width: Int,
        height: Int,
        x: Int,
        y: Int,
        radius: Int = 2
    ) -> Double? {
        guard width > 0, height > 0, depthMeters.count >= width * height else { return nil }
        let samples = windowSamples(
            width: width,
            height: height,
            x: x,
            y: y,
            radius: radius
        ) { px, py in
            let value = Double(depthMeters[py * width + px])
            guard value.isFinite, value > 0 else { return nil }
            return value
        }
        return median(samples)
    }

    /// Stage 6 median metric depth (meters) from a depth-meters `Double` buffer.
    static func medianFocusDistance(
        depthMeters: [Double],
        width: Int,
        height: Int,
        x: Int,
        y: Int,
        radius: Int = 2
    ) -> Double? {
        guard width > 0, height > 0, depthMeters.count >= width * height else { return nil }
        let samples = windowSamples(
            width: width,
            height: height,
            x: x,
            y: y,
            radius: radius
        ) { px, py in
            let value = depthMeters[py * width + px]
            guard value.isFinite, value > 0 else { return nil }
            return value
        }
        return median(samples)
    }

    /// Stage 6 inverse-depth variant: `z_f = 1 / median(D_fused)` where `D_fused` stores `1/m`.
    static func medianFocusDistance(
        inverseDepth: [Float],
        width: Int,
        height: Int,
        x: Int,
        y: Int,
        radius: Int = 2
    ) -> Double? {
        guard width > 0, height > 0, inverseDepth.count >= width * height else { return nil }
        let samples = windowSamples(
            width: width,
            height: height,
            x: x,
            y: y,
            radius: radius
        ) { px, py in
            let value = Double(inverseDepth[py * width + px])
            guard value.isFinite, value > 0 else { return nil }
            return value
        }
        guard let medianInverse = median(samples), medianInverse > 0 else { return nil }
        return 1.0 / medianInverse
    }

    private static func windowSamples(
        width: Int,
        height: Int,
        x: Int,
        y: Int,
        radius: Int,
        valueAt: (Int, Int) -> Double?
    ) -> [Double] {
        let clampedX = min(max(x, 0), width - 1)
        let clampedY = min(max(y, 0), height - 1)
        let r = max(radius, 0)
        let yStart = max(clampedY - r, 0)
        let yEnd = min(clampedY + r + 1, height)
        let xStart = max(clampedX - r, 0)
        let xEnd = min(clampedX + r + 1, width)
        var samples = [Double]()
        samples.reserveCapacity((2 * r + 1) * (2 * r + 1))
        for py in yStart..<yEnd {
            for px in xStart..<xEnd {
                if let value = valueAt(px, py) {
                    samples.append(value)
                }
            }
        }
        return samples
    }
}
