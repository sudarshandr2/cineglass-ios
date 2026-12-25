import CoreGraphics
import Foundation

/// Pure luminance-histogram math for the throttled live viewfinder waveform.
///
/// The camera tap samples the 8-bit Y plane of 420 bi-planar frames on a downsampled grid and
/// folds it into 64 normalized bins (tallest bin = 1.0). Everything here is Foundation-only so the
/// exact same code runs on the iOS Simulator, on device, and in the Windows logic harness.
enum LiveHistogramMath {
    /// Number of luminance bins published to `AppState.liveHistogramBins`.
    static let binCount = 64
    /// Hard ceiling for histogram samples per second (the preview layer keeps its full cadence).
    static let maximumFramesPerSecond = 6.0
    /// Minimum elapsed time between two luma samples (`1 / 6` s).
    static let minimumSampleInterval: TimeInterval = 1.0 / maximumFramesPerSecond
    /// Downsample grid resolution read from each Y plane.
    static let sampleColumns = 64
    static let sampleRows = 48

    // MARK: - Frame pacing

    /// `true` when a new sample may be taken at `now`. The first sample (`lastSampleTime <= 0`)
    /// always passes; later samples are gated to at most `1 / minimumInterval` per second.
    static func shouldSample(
        now: TimeInterval,
        lastSampleTime: TimeInterval,
        minimumInterval: TimeInterval = minimumSampleInterval
    ) -> Bool {
        guard now.isFinite else { return false }
        guard lastSampleTime > 0 else { return true }
        guard minimumInterval.isFinite else { return true }
        return now - lastSampleTime >= max(minimumInterval, 0)
    }

    // MARK: - Histogram

    /// Histograms a strided 8-bit luma plane (`bytesPerRow >= width`) into exactly 64 bins in
    /// `0...1`, normalized so the tallest bin is `1.0`.
    static func histogram(
        yPlane: UnsafeRawPointer,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        sampleColumns: Int = sampleColumns,
        sampleRows: Int = sampleRows
    ) -> [Float] {
        guard width > 0, height > 0, bytesPerRow >= width else { return placeholderBins() }
        let bytes = yPlane.assumingMemoryBound(to: UInt8.self)
        let columns = max(1, min(sampleColumns, width))
        let rows = max(1, min(sampleRows, height))
        var counts = [Int](repeating: 0, count: binCount)
        for row in 0..<rows {
            let y = min(height - 1, (row * height + height / 2) / rows)
            let rowStart = y * bytesPerRow
            for column in 0..<columns {
                let x = min(width - 1, (column * width + width / 2) / columns)
                let luma = Int(bytes[rowStart + x])
                let bin = min(binCount - 1, (luma * binCount) / 256)
                counts[bin] += 1
            }
        }
        return normalized(counts)
    }

    /// Convenience overload over a contiguous luma byte array (used by the unit tests and the
    /// Windows harness).
    static func histogram(
        yBytes: [UInt8],
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        sampleColumns: Int = sampleColumns,
        sampleRows: Int = sampleRows
    ) -> [Float] {
        let stride = bytesPerRow ?? width
        guard width > 0, height > 0, stride >= width, yBytes.count >= stride * height else {
            return placeholderBins()
        }
        return yBytes.withUnsafeBytes { raw -> [Float] in
            guard let baseAddress = raw.baseAddress else { return placeholderBins() }
            return histogram(
                yPlane: baseAddress,
                width: width,
                height: height,
                bytesPerRow: stride,
                sampleColumns: sampleColumns,
                sampleRows: sampleRows
            )
        }
    }

    /// Divides every bin by the tallest bin (`0` counts stay `0`; all-zero input returns zeros).
    static func normalized(_ counts: [Int]) -> [Float] {
        guard !counts.isEmpty else { return [Float](repeating: 0, count: binCount) }
        let peak = counts.max() ?? 0
        var bins = [Float](repeating: 0, count: binCount)
        guard peak > 0 else { return bins }
        let scale = Float(peak)
        for index in 0..<binCount {
            let value = index < counts.count ? counts[index] : 0
            bins[index] = min(max(Float(value) / scale, 0), 1)
        }
        return bins
    }

    /// Largest bin value (`0...1`) for accessibility announcements.
    static func peakFraction(_ bins: [Float]) -> Double {
        guard let peak = bins.max(), peak.isFinite else { return 0 }
        return Double(min(max(peak, 0), 1))
    }

    /// Index of the tallest bin (`0...63`), or `0` for an empty histogram.
    static func peakBinIndex(_ bins: [Float]) -> Int {
        guard !bins.isEmpty else { return 0 }
        var bestIndex = 0
        var bestValue = -Float.greatestFiniteMagnitude
        for (index, value) in bins.enumerated() where value.isFinite && value > bestValue {
            bestValue = value
            bestIndex = index
        }
        return bestIndex
    }

    // MARK: - Simulator placeholder

    /// Realistic mountain-curve placeholder used on the Simulator (and as a safe fallback while
    /// the first real frame is pending): a shadow toe, a midtone peak around bin 28, and a soft
    /// highlight shoulder, normalized to a peak of `1.0`.
    static func placeholderBins() -> [Float] {
        var values = [Double](repeating: 0, count: binCount)
        for index in 0..<binCount {
            let x = Double(index) / Double(binCount - 1)
            let shadows = 0.20 * gaussian(x, mean: 0.15, sigma: 0.085)
            let midtones = 1.00 * gaussian(x, mean: 0.44, sigma: 0.145)
            let shoulder = 0.36 * gaussian(x, mean: 0.72, sigma: 0.115)
            let toe = 0.05 * gaussian(x, mean: 0.95, sigma: 0.05)
            values[index] = shadows + midtones + shoulder + toe
        }
        let peak = values.max() ?? 1
        let divisor = peak > 0 ? peak : 1
        return values.map { Float(min(max($0 / divisor, 0), 1)) }
    }

    private static func gaussian(_ x: Double, mean: Double, sigma: Double) -> Double {
        let delta = (x - mean) / sigma
        return exp(-0.5 * delta * delta)
    }
}
