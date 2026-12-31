import CoreGraphics
import Foundation
import UIKit

/// Renders a refined metric depth map as a perceptually uniform Inferno false-color image with a
/// live Tungsten Amber focus-plane band overlay for the Darkroom Depth Map View.
///
/// Near subjects map to bright yellow-white (Inferno high end), far subjects to deep purple-black
/// (Inferno low end), normalized by robust 2nd–98th percentile inverse-depth percentiles so every
/// scene uses the full colormap. Pixels whose inverse depth is within `±relativeBandHalfWidth`
/// of the active focus plane's inverse depth are highlighted in Tungsten Amber with a crisp
/// brighter band edge; the band updates instantly when the user taps to refocus.
enum DepthMapVisualizer {
    /// Relative half-width of the focus band in inverse-depth (disparity) space.
    static let focusBandRelativeHalfWidth: Double = 0.15
    /// Maximum rendered long edge (CPU colormap + band overlay budget).
    static let maximumLongEdge = 768

    /// Inferno control points (`t = 0` far/dark → `t = 1` near/bright).
    private static let infernoStops: [(t: Float, r: Float, g: Float, b: Float)] = [
        (0.000, 0.001, 0.000, 0.014),
        (0.125, 0.107, 0.047, 0.282),
        (0.250, 0.325, 0.063, 0.427),
        (0.375, 0.529, 0.122, 0.427),
        (0.500, 0.736, 0.216, 0.330),
        (0.625, 0.914, 0.345, 0.176),
        (0.750, 0.988, 0.565, 0.063),
        (0.875, 0.973, 0.807, 0.255),
        (1.000, 0.988, 0.998, 0.645)
    ]

    /// Perceptually uniform Inferno sample for normalized disparity `t` in `[0, 1]`.
    static func infernoColor(at t: Double) -> SIMD3<Float> {
        let clamped = Float(min(max(t.isFinite ? t : 0, 0), 1))
        let stops = infernoStops
        for index in 0..<(stops.count - 1) {
            let lower = stops[index]
            let upper = stops[index + 1]
            if clamped <= upper.t {
                let span = max(upper.t - lower.t, 1e-6)
                let f = min(max((clamped - lower.t) / span, 0), 1)
                return SIMD3<Float>(
                    lower.r + (upper.r - lower.r) * f,
                    lower.g + (upper.g - lower.g) * f,
                    lower.b + (upper.b - lower.b) * f
                )
            }
        }
        let last = stops[stops.count - 1]
        return SIMD3<Float>(last.r, last.g, last.b)
    }

    /// `true` when `depthMeters` belongs to the active focus plane band (inverse-depth tolerance).
    static func isInFocusBand(
        depthMeters: Double,
        focusDistanceMeters: Double?,
        relativeHalfWidth: Double = DepthMapVisualizer.focusBandRelativeHalfWidth
    ) -> Bool {
        guard let focus = focusDistanceMeters, focus.isFinite, focus > 1e-3,
              depthMeters.isFinite, depthMeters > 1e-3 else {
            return false
        }
        let invDepth = 1.0 / depthMeters
        let invFocus = 1.0 / focus
        let halfWidth = max(relativeHalfWidth, 0) * invFocus
        return abs(invDepth - invFocus) <= halfWidth
    }

    /// Depth meters at a normalized pixel coordinate inside `map` (bilinear inverse-depth).
    private static func depthMeters(
        in map: MetricDepthMap,
        u: Double,
        v: Double
    ) -> Float {
        let srcW = map.width
        let srcH = map.height
        guard srcW > 0, srcH > 0, map.inverseDepth.count >= srcW * srcH else { return 0 }
        let sx = min(max(u * Double(srcW) - 0.5, 0), Double(srcW - 1))
        let sy = min(max(v * Double(srcH) - 0.5, 0), Double(srcH - 1))
        let x0 = Int(sx)
        let y0 = Int(sy)
        let x1 = min(x0 + 1, srcW - 1)
        let y1 = min(y0 + 1, srcH - 1)
        let fx = Float(sx - Double(x0))
        let fy = Float(sy - Double(y0))
        let v00 = map.inverseDepth[y0 * srcW + x0]
        let v10 = map.inverseDepth[y0 * srcW + x1]
        let v01 = map.inverseDepth[y1 * srcW + x0]
        let v11 = map.inverseDepth[y1 * srcW + x1]
        let top = v00 * (1 - fx) + v10 * fx
        let bottom = v01 * (1 - fx) + v11 * fx
        let sample = top * (1 - fy) + bottom * fy
        guard sample.isFinite, sample > 1e-6 else { return 0 }
        return 1.0 / sample
    }

    /// Builds the false-color depth image aligned 1:1 with the rendered crop's aspect ratio.
    static func makeImage(
        from map: MetricDepthMap,
        targetLongEdge: Int = DepthMapVisualizer.maximumLongEdge,
        focusDistanceMeters: Double?
    ) -> UIImage? {
        guard map.width > 0, map.height > 0, map.inverseDepth.count >= map.width * map.height else {
            return nil
        }
        let withinCap = min(max(map.width, map.height), max(targetLongEdge, 1))
        let scale = Double(withinCap) / Double(max(map.width, map.height))
        let width = max(Int((Double(map.width) * scale).rounded()), 1)
        let height = max(Int((Double(map.height) * scale).rounded()), 1)
        let pixelCount = width * height

        // 1. Resample inverse depth once and build robust percentiles from a 512-bin histogram.
        var inverse = [Float](repeating: 0, count: pixelCount)
        var maxInverse: Float = 0
        for y in 0..<height {
            let v = (Double(y) + 0.5) / Double(height)
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let meters = depthMeters(in: map, u: u, v: v)
                let inv = meters > 1e-4 ? Float(1.0 / Double(meters)) : 0
                inverse[y * width + x] = inv
                if inv > maxInverse { maxInverse = inv }
            }
        }
        guard maxInverse > 0 else { return nil }

        let binCount = 512
        var histogram = [Int](repeating: 0, count: binCount)
        var validCount = 0
        for inv in inverse where inv > 0 {
            let bin = min(Int(inv / maxInverse * Float(binCount)), binCount - 1)
            histogram[bin] += 1
            validCount += 1
        }
        guard validCount > 0 else { return nil }
        func percentile(_ fraction: Double) -> Float {
            let target = Int(Double(validCount) * min(max(fraction, 0), 1))
            var running = 0
            for (bin, count) in histogram.enumerated() {
                running += count
                if running >= max(target, 1) {
                    return Float(bin + 1) / Float(binCount) * maxInverse
                }
            }
            return maxInverse
        }
        let lower = percentile(0.02)
        let upper = max(percentile(0.98), lower + 1e-4)
        let span = upper - lower

        // 2. Colormap + focus-plane band mask.
        var band = [Bool](repeating: false, count: pixelCount)
        var rgb = [UInt8](repeating: 0, count: pixelCount * 4)
        let amber = SIMD3<Float>(232.0 / 255.0, 130.0 / 255.0, 30.0 / 255.0) // #E8821E signalAmber
        let boundaryColor = SIMD3<Float>(1.0, 0.90, 0.66)
        for index in 0..<pixelCount {
            let inv = inverse[index]
            guard inv > 0 else {
                rgb[index * 4] = 10
                rgb[index * 4 + 1] = 10
                rgb[index * 4 + 2] = 11
                rgb[index * 4 + 3] = 255
                continue
            }
            let normalized = Double(min(max((inv - lower) / span, 0), 1))
            var color = infernoColor(at: normalized)
            let depth = 1.0 / Double(inv)
            let inBand = isInFocusBand(depthMeters: depth, focusDistanceMeters: focusDistanceMeters)
            band[index] = inBand
            if inBand {
                color = mix(color, amber, t: 0.42)
            }
            rgb[index * 4] = UInt8(min(max(color.x * 255.0, 0), 255).rounded())
            rgb[index * 4 + 1] = UInt8(min(max(color.y * 255.0, 0), 255).rounded())
            rgb[index * 4 + 2] = UInt8(min(max(color.z * 255.0, 0), 255).rounded())
            rgb[index * 4 + 3] = 255
        }

        // 3. Brighten the band contour so the active focus plane reads clearly.
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                guard band[index] else { continue }
                let left = x > 0 ? band[index - 1] : true
                let right = x + 1 < width ? band[index + 1] : true
                let up = y > 0 ? band[index - width] : true
                let down = y + 1 < height ? band[index + width] : true
                guard !(left && right && up && down) else { continue }
                let base = SIMD3<Float>(
                    Float(rgb[index * 4]) / 255.0,
                    Float(rgb[index * 4 + 1]) / 255.0,
                    Float(rgb[index * 4 + 2]) / 255.0
                )
                let edge = mix(base, boundaryColor, t: 0.80)
                rgb[index * 4] = UInt8(min(max(edge.x * 255.0, 0), 255).rounded())
                rgb[index * 4 + 1] = UInt8(min(max(edge.y * 255.0, 0), 255).rounded())
                rgb[index * 4 + 2] = UInt8(min(max(edge.z * 255.0, 0), 255).rounded())
            }
        }

        // 4. Encode RGBA8 → CGImage → UIImage.
        let data = Data(rgb)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, t: Float) -> SIMD3<Float> {
        a * (1 - t) + b * t
    }
}
