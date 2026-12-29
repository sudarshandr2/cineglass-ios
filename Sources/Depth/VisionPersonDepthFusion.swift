import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Normalized top-left-origin rectangle in image coordinates (`0...1`).
struct VisionPersonRect: Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    func contains(normalizedX: Double, normalizedY: Double) -> Bool {
        normalizedX >= x && normalizedX <= x + width && normalizedY >= y && normalizedY <= y + height
    }
}

/// Continuous `[0, 1]` person alpha matte produced by Apple Vision person segmentation.
///
/// Face rectangles are optional anchors (normalized, top-left origin) from
/// `VNDetectFaceRectanglesRequest`.
struct VisionPersonMatte: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Row-major alpha in `[0, 1]` (`width * height` samples).
    let alpha: [Float]
    let faceRects: [VisionPersonRect]
    let personCount: Int

    var pixelCount: Int { max(width * height, 0) }
}

/// Summary of one hybrid Depth Pro 2 + Apple Vision person/hair matting pass.
struct VisionDepthFusionSummary: Sendable, Equatable {
    /// Fused metric depth in meters at the depth-map grid (`nil` when no matte was available).
    let depthMeters: [Double]?
    let matte: VisionPersonMatte?
    let personCount: Int
    /// Fraction of depth pixels inside the person mask (`alpha >= 0.5`).
    let coverage: Double
    /// Fraction of in-mask pixels repaired from a dropped-to-background prediction.
    let repairedFraction: Double
    let faceDepthMeters: Double?
    let elapsedMilliseconds: Double

    static let skipped = VisionDepthFusionSummary(
        depthMeters: nil,
        matte: nil,
        personCount: 0,
        coverage: 0,
        repairedFraction: 0,
        faceDepthMeters: nil,
        elapsedMilliseconds: 0
    )
}

/// Hybrid Depth Pro 2 + Apple Vision person/hair matting for Darkroom edit & export.
///
/// 1. Runs `VNGeneratePersonSegmentationRequest` (`qualityLevel = .accurate`,
///    `outputPixelFormat = kCVPixelFormatType_OneComponent8`) and
///    `VNDetectFaceRectanglesRequest` on the upright sRGB frame (0 MB download, runs on ANE).
/// 2. Performs physically plausible **in-mask depth repair** instead of flattening the person
///    to a single plane: confident person core pixels (high mask `>= 0.85` anchored by the face
///    bbox, or the near-quartile of masked disparity) seed a distance transform inside the
///    silhouette; masked pixels whose disparity dropped far behind that local confident person
///    depth (`< 0.65x` or depth `> 1.45x` face depth, e.g. black hair predicted at 1.5 m) are
///    repaired with a harmonic (distance-weighted) interpolation of the surrounding confident
///    person depth. Shoulders and other valid person regions keep their own depth curvature.
/// 3. Keeps the continuous `[0, 1]` alpha matte so `GuidedDepthUpsampler` can use the outer
///    hairline perimeter instead of colour affinity alone.
enum VisionPersonDepthFusion {
    /// UserDefaults key for the Settings → Edit Depth → Vision Person/Hair Matting toggle.
    static let visionMattingDefaultsKey = "cineglass.editDepth.visionPersonMatting"
    /// Minimum share of depth pixels inside the person mask required to run repair (1%).
    static let minimumCoverage: Double = 0.01
    /// Mask alpha threshold separating person silhouette from background.
    static let silhouetteAlphaThreshold: Float = 0.50
    /// Mask alpha threshold for confident person core pixels.
    static let coreAlphaThreshold: Float = 0.85
    /// Disparity ratio below which a masked pixel is treated as dropped to background.
    static let droppedDisparityRatio: Double = 0.65
    /// Depth ratio above the face/head depth treated as a dropped prediction.
    static let droppedDepthRatio: Double = 1.45
    /// Harmonic relaxation sweeps for smooth in-mask curvature.
    static let relaxationIterations = 24

    // MARK: - Edit Depth toggle (persisted, default ON)

    /// Default ON; reads `UserDefaults` so Darkroom edit & export depth inference share the toggle.
    static func isVisionPersonMattingEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: visionMattingDefaultsKey) != nil else { return true }
        return defaults.bool(forKey: visionMattingDefaultsKey)
    }

    static func setVisionPersonMattingEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: visionMattingDefaultsKey)
    }

    // MARK: - Vision person matte

    /// Runs Apple Vision person segmentation + face rectangle detection on an upright linear RGB
    /// frame (display-encoded to sRGB for Vision; production probes are ≤ 768 px long edge).
    /// Returns `nil` when Vision finds no person or the request fails (Simulator / unsupported
    /// hardware) — callers keep the unmodified depth.
    static func segmentPersonMatte(
        rgbLinear: [Float],
        width: Int,
        height: Int
    ) -> VisionPersonMatte? {
        guard width > 0, height > 0, rgbLinear.count >= width * height * 3 else { return nil }
        guard let cgImage = makeUprightSRGBImage(rgbLinear: rgbLinear, width: width, height: height) else {
            return nil
        }
        let segmentation = VNGeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .accurate
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try autoreleasepool {
                try handler.perform([segmentation, faces])
            }
        } catch {
            return nil
        }
        guard let observation = segmentation.results?.first,
              let alpha = readAlphaMask(observation.pixelBuffer) else {
            return nil
        }
        var covered = 0
        for value in alpha.values where value >= silhouetteAlphaThreshold {
            covered += 1
        }
        guard covered > 0 else { return nil }
        let faceRects: [VisionPersonRect] = (faces.results ?? []).compactMap { face in
            let box = face.boundingBox
            guard box.width > 0, box.height > 0 else { return nil }
            // Vision boundingBox uses bottom-left origin; convert to top-left normalized.
            return VisionPersonRect(
                x: Double(box.minX),
                y: Double(1.0 - box.minY - box.height),
                width: Double(box.width),
                height: Double(box.height)
            )
        }
        return VisionPersonMatte(
            width: alpha.width,
            height: alpha.height,
            alpha: alpha.values,
            faceRects: faceRects,
            // Vision returns one combined person mask; detected faces are the per-person proxy.
            personCount: max(1, faceRects.count)
        )
    }

    // MARK: - End-to-end enhance (Vision + in-mask repair)

    /// Runs Vision segmentation on the upright RGB frame and fuses it into `depthMeters`
    /// (`width × height`). Returns `.skipped` when Vision finds no person.
    static func enhance(
        depthMeters: [Double],
        width: Int,
        height: Int,
        rgbLinear: [Float],
        rgbWidth: Int,
        rgbHeight: Int
    ) -> VisionDepthFusionSummary {
        let started = ContinuousClock.now
        guard width > 0, height > 0, depthMeters.count >= width * height,
              let matte = segmentPersonMatte(rgbLinear: rgbLinear, width: rgbWidth, height: rgbHeight) else {
            return VisionDepthFusionSummary(
                depthMeters: nil,
                matte: nil,
                personCount: 0,
                coverage: 0,
                repairedFraction: 0,
                faceDepthMeters: nil,
                elapsedMilliseconds: elapsedMilliseconds(since: started)
            )
        }
        let outcome = fuse(depthMeters: depthMeters, width: width, height: height, matte: matte)
        return VisionDepthFusionSummary(
            depthMeters: outcome.depthMeters,
            matte: outcome.matte,
            personCount: matte.personCount,
            coverage: outcome.coverage,
            repairedFraction: outcome.repairedFraction,
            faceDepthMeters: outcome.faceDepthMeters,
            elapsedMilliseconds: elapsedMilliseconds(since: started)
        )
    }

    /// Pure in-mask depth repair (no Vision dependency; unit-testable with synthetic mattes).
    static func fuse(
        depthMeters: [Double],
        width: Int,
        height: Int,
        matte: VisionPersonMatte
    ) -> VisionDepthFusionSummary {
        let count = width * height
        guard width > 0, height > 0, depthMeters.count >= count,
              matte.width > 0, matte.height > 0, matte.alpha.count >= matte.width * matte.height else {
            return VisionDepthFusionSummary.skipped
        }
        let alpha = resampleAlpha(matte, targetWidth: width, targetHeight: height)
        let faceRects = matte.faceRects
        let resampledMatte = VisionPersonMatte(
            width: width,
            height: height,
            alpha: alpha,
            faceRects: matte.faceRects,
            personCount: matte.personCount
        )

        var maskedIndices: [Int] = []
        maskedIndices.reserveCapacity(count / 4)
        for index in 0..<count where alpha[index] >= silhouetteAlphaThreshold {
            maskedIndices.append(index)
        }
        let coverage = Double(maskedIndices.count) / Double(max(count, 1))
        guard coverage >= minimumCoverage else {
            return VisionDepthFusionSummary(
                depthMeters: depthMeters,
                matte: resampledMatte,
                personCount: matte.personCount,
                coverage: coverage,
                repairedFraction: 0,
                faceDepthMeters: nil,
                elapsedMilliseconds: 0
            )
        }

        var disparity = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let depth = depthMeters[index]
            if depth.isFinite, depth > 0 {
                disparity[index] = 1.0 / depth
            }
        }

        var maskedDisparities: [Double] = []
        maskedDisparities.reserveCapacity(maskedIndices.count)
        for index in maskedIndices where disparity[index] > 0 {
            maskedDisparities.append(disparity[index])
        }
        guard !maskedDisparities.isEmpty else {
            return VisionDepthFusionSummary(
                depthMeters: depthMeters,
                matte: resampledMatte,
                personCount: matte.personCount,
                coverage: coverage,
                repairedFraction: 0,
                faceDepthMeters: nil,
                elapsedMilliseconds: 0
            )
        }
        maskedDisparities.sort()
        // Near-mode quartile: the nearest 25% of masked disparity (75th percentile).
        let quartileIndex = min(
            maskedDisparities.count - 1,
            Int((Double(maskedDisparities.count - 1) * 0.75).rounded())
        )
        let nearQuartileDisparity = maskedDisparities[quartileIndex]

        // 1. Confident foreground person core: high-alpha pixels inside the face bbox when
        //    present, plus high-alpha pixels in the near-mode quartile of masked disparity.
        var confident = [Bool](repeating: false, count: count)
        var faceDisparities: [Double] = []
        let hasFaceRect = !faceRects.isEmpty
        for index in maskedIndices where alpha[index] >= coreAlphaThreshold && disparity[index] > 0 {
            let px = Double(index % width) / Double(width)
            let py = Double(index / width) / Double(height)
            let inFace = faceRects.contains { $0.contains(normalizedX: px, normalizedY: py) }
            if inFace {
                confident[index] = true
                faceDisparities.append(disparity[index])
            } else if disparity[index] >= nearQuartileDisparity {
                confident[index] = true
            }
        }
        if !confident.contains(true) {
            // Soft matte fallback: use the near quartile of the silhouette without the 0.85 gate.
            for index in maskedIndices where disparity[index] >= nearQuartileDisparity {
                confident[index] = true
            }
        }
        guard confident.contains(true) else {
            return VisionDepthFusionSummary(
                depthMeters: depthMeters,
                matte: resampledMatte,
                personCount: matte.personCount,
                coverage: coverage,
                repairedFraction: 0,
                faceDepthMeters: nil,
                elapsedMilliseconds: 0
            )
        }

        // Face/head depth anchor: median disparity inside face boxes when present, otherwise the
        // median of all confident core pixels.
        var confidentDisparities: [Double] = []
        confidentDisparities.reserveCapacity(maskedIndices.count / 4)
        for index in 0..<count where confident[index] {
            confidentDisparities.append(disparity[index])
        }
        let anchorDisparities = (hasFaceRect && !faceDisparities.isEmpty) ? faceDisparities : confidentDisparities
        let faceDisparity = median(anchorDisparities)
        let faceDepthMeters = faceDisparity > 0 ? 1.0 / faceDisparity : nil

        // 2. Multi-source 4-connected BFS from confident core pixels through the mask, carrying
        //    the nearest confident person disparity.
        var nearestDisparity = [Double](repeating: -1, count: count)
        var queue = [Int]()
        queue.reserveCapacity(maskedIndices.count)
        for index in 0..<count where confident[index] {
            nearestDisparity[index] = disparity[index]
            queue.append(index)
        }
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            let x = current % width
            let y = current / width
            let sourceDisparity = nearestDisparity[current]
            let neighbours = [
                x > 0 ? current - 1 : -1,
                x + 1 < width ? current + 1 : -1,
                y > 0 ? current - width : -1,
                y + 1 < height ? current + width : -1
            ]
            for neighbour in neighbours where neighbour >= 0 {
                if nearestDisparity[neighbour] < 0, alpha[neighbour] >= silhouetteAlphaThreshold {
                    nearestDisparity[neighbour] = sourceDisparity
                    queue.append(neighbour)
                }
            }
        }

        // 3. Dropped-to-background failure pixels inside the silhouette (black hair / dark cloth).
        var droppedIndices: [Int] = []
        for index in maskedIndices where !confident[index] {
            let value = disparity[index]
            guard value > 0 else { continue }
            let local = nearestDisparity[index]
            var isDropped = false
            if local > 0, value < local * droppedDisparityRatio {
                isDropped = true
            }
            if faceDisparity > 0, value < faceDisparity / droppedDepthRatio {
                isDropped = true
            }
            if isDropped {
                droppedIndices.append(index)
            }
        }
        guard !droppedIndices.isEmpty else {
            return VisionDepthFusionSummary(
                depthMeters: depthMeters,
                matte: resampledMatte,
                personCount: matte.personCount,
                coverage: coverage,
                repairedFraction: 0,
                faceDepthMeters: faceDepthMeters,
                elapsedMilliseconds: 0
            )
        }

        // 4. Seed dropped pixels from the nearest confident person disparity, then harmonically
        //    relax inside the dropped region so natural head-to-shoulder curvature is preserved
        //    while hair locks onto the head plane.
        var repairedDisparity = disparity
        let fallbackDisparity = faceDisparity > 0 ? faceDisparity : nearQuartileDisparity
        for index in droppedIndices {
            let local = nearestDisparity[index]
            repairedDisparity[index] = local > 0 ? local : fallbackDisparity
        }
        for _ in 0..<relaxationIterations {
            for index in droppedIndices {
                let x = index % width
                let y = index / width
                var sum = 0.0
                var weight = 0.0
                if x > 0, alpha[index - 1] >= silhouetteAlphaThreshold, repairedDisparity[index - 1] > 0 {
                    sum += repairedDisparity[index - 1]
                    weight += 1.0
                }
                if x + 1 < width, alpha[index + 1] >= silhouetteAlphaThreshold, repairedDisparity[index + 1] > 0 {
                    sum += repairedDisparity[index + 1]
                    weight += 1.0
                }
                if y > 0, alpha[index - width] >= silhouetteAlphaThreshold, repairedDisparity[index - width] > 0 {
                    sum += repairedDisparity[index - width]
                    weight += 1.0
                }
                if y + 1 < height, alpha[index + width] >= silhouetteAlphaThreshold, repairedDisparity[index + width] > 0 {
                    sum += repairedDisparity[index + width]
                    weight += 1.0
                }
                if weight > 0 {
                    repairedDisparity[index] = sum / weight
                }
            }
        }

        var repairedDepth = depthMeters
        for index in droppedIndices {
            let value = repairedDisparity[index]
            if value.isFinite, value > 0 {
                repairedDepth[index] = 1.0 / value
            }
        }
        let repairedFraction = Double(droppedIndices.count) / Double(max(maskedIndices.count, 1))
        return VisionDepthFusionSummary(
            depthMeters: repairedDepth,
            matte: resampledMatte,
            personCount: matte.personCount,
            coverage: coverage,
            repairedFraction: repairedFraction,
            faceDepthMeters: faceDepthMeters,
            elapsedMilliseconds: 0
        )
    }

    // MARK: - Helpers

    private static func resampleAlpha(
        _ matte: VisionPersonMatte,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Float] {
        if matte.width == targetWidth, matte.height == targetHeight {
            return Array(matte.alpha.prefix(targetWidth * targetHeight))
        }
        var output = [Float](repeating: 0, count: targetWidth * targetHeight)
        let scaleX = Double(matte.width) / Double(targetWidth)
        let scaleY = Double(matte.height) / Double(targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(max((Double(y) + 0.5) * scaleY - 0.5, 0.0), Double(matte.height - 1))
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, matte.height - 1)
            let fy = Float(sourceY - Double(y0))
            for x in 0..<targetWidth {
                let sourceX = min(max((Double(x) + 0.5) * scaleX - 0.5, 0.0), Double(matte.width - 1))
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, matte.width - 1)
                let fx = Float(sourceX - Double(x0))
                let top = matte.alpha[y0 * matte.width + x0] * (1 - fx)
                    + matte.alpha[y0 * matte.width + x1] * fx
                let bottom = matte.alpha[y1 * matte.width + x0] * (1 - fx)
                    + matte.alpha[y1 * matte.width + x1] * fx
                let value = top * (1 - fy) + bottom * fy
                output[y * targetWidth + x] = min(max(value, 0), 1)
            }
        }
        return output
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return 0.5 * (sorted[mid - 1] + sorted[mid])
        }
        return sorted[mid]
    }

    private static func readAlphaMask(_ buffer: CVPixelBuffer) -> (width: Int, height: Int, values: [Float])? {
        _ = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var values = [Float](repeating: 0, count: width * height)
        if format == kCVPixelFormatType_OneComponent32Float {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    values[y * width + x] = min(max(row[x], 0), 1)
                }
            }
        } else {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    values[y * width + x] = Float(row[x]) / 255.0
                }
            }
        }
        return (width, height, values)
    }

    /// Builds an upright display-referred sRGB `CGImage` from linear RGB for Vision.
    private static func makeUprightSRGBImage(
        rgbLinear: [Float],
        width: Int,
        height: Int
    ) -> CGImage? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 255, count: bytesPerRow * height)
        let count = width * height
        for index in 0..<count {
            let source = index * 3
            let r = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source])
            let g = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source + 1])
            let b = DepthPro2CoreMLEstimator.srgbEncodeLinear(rgbLinear[source + 2])
            let destination = index * 4
            bytes[destination] = UInt8(min(max(r, 0), 1) * 255.0 + 0.5)
            bytes[destination + 1] = UInt8(min(max(g, 0), 1) * 255.0 + 0.5)
            bytes[destination + 2] = UInt8(min(max(b, 0), 1) * 255.0 + 0.5)
            bytes[destination + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Double {
        DepthPro2CoreMLEstimator.milliseconds(from: start, to: ContinuousClock.now)
    }
}
