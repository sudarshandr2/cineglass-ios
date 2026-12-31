import CoreGraphics
import Foundation
@preconcurrency import Photos
import UIKit
#if canImport(Vision)
import Vision
#endif

/// Deterministic per-frame Smart Pick score.
struct SmartCullScore: Equatable, Sendable, Identifiable {
    let id: String
    let score: Double
    let sharpness: Double
    let faceQuality: Double
    let aesthetics: Double
}

/// Keeper / reject partition. Rejects are only suggested — callers must explicitly confirm before
/// deleting or exporting anything; the engine never auto-deletes.
struct SmartCullPartition: Equatable, Sendable {
    let keepers: [String]
    let rejects: [String]
    let autoDeletes: Bool = false
}

/// Pure, unit-testable scoring math shared by the Vision-backed engine.
enum SmartCullMath {
    static func combinedScore(sharpness: Double, faceQuality: Double, aesthetics: Double) -> Double {
        let s = min(max(sharpness.isFinite ? sharpness : 0, 0), 1)
        let f = min(max(faceQuality.isFinite ? faceQuality : 0, 0), 1)
        let a = min(max(aesthetics.isFinite ? aesthetics : 0, 0), 1)
        return 0.45 * s + 0.30 * f + 0.25 * a
    }

    /// Deterministic ranking: descending score, then ascending id for stable ties.
    static func rank(_ scores: [SmartCullScore]) -> [SmartCullScore] {
        scores.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.id < rhs.id
        }
    }

    /// Top `topCount` frames become keepers; all others are suggested rejects (never deleted here).
    static func partition(_ scores: [SmartCullScore], topCount: Int) -> SmartCullPartition {
        let ranked = rank(scores)
        let count = min(max(topCount, 0), ranked.count)
        return SmartCullPartition(
            keepers: ranked.prefix(count).map(\.id),
            rejects: ranked.dropFirst(count).map(\.id)
        )
    }

    /// Laplacian variance of a normalized luma buffer (`0...1`), used for sharpness ranking.
    static func laplacianVariance(luma: [Float], width: Int, height: Int) -> Double {
        guard width >= 3, height >= 3, luma.count >= width * height else { return 0 }
        var sum = 0.0
        var sumSquares = 0.0
        var count = 0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let center = luma[y * width + x]
                let neighbors = luma[(y - 1) * width + x]
                    + luma[(y + 1) * width + x]
                    + luma[y * width + x - 1]
                    + luma[y * width + x + 1]
                let value = Double(4 * center - neighbors)
                sum += value
                sumSquares += value * value
                count += 1
            }
        }
        guard count > 0 else { return 0 }
        let mean = sum / Double(count)
        return max(sumSquares / Double(count) - mean * mean, 0)
    }

    static func normalizedSharpness(variance: Double) -> Double {
        guard variance.isFinite, variance > 0 else { return 0 }
        return 1.0 - exp(-variance * 18.0)
    }
}

/// Zero-download native Vision Smart Best-Frame Picker. Scoring runs off the main actor; frames
/// are downsampled to ≤ 512 px so thumbnail memory stays well under 30 MB.
actor SmartCullEngine {
    static let shared = SmartCullEngine()
    static let maximumScoreDimension = 512
    static let maximumBatchCount = 30

    func score(cgImage: CGImage, id: String) async -> SmartCullScore {
        let sharpness = Self.sharpness(of: cgImage)
        let faceQuality = Self.faceQuality(of: cgImage)
        let aesthetics = await Self.aestheticsScore(of: cgImage)
        let combined = SmartCullMath.combinedScore(
            sharpness: sharpness,
            faceQuality: faceQuality,
            aesthetics: aesthetics
        )
        return SmartCullScore(
            id: id,
            score: combined,
            sharpness: sharpness,
            faceQuality: faceQuality,
            aesthetics: aesthetics
        )
    }

    static func sharpness(of cgImage: CGImage) -> Double {
        guard let luma = downsampledLuma(of: cgImage) else { return 0 }
        let variance = SmartCullMath.laplacianVariance(
            luma: luma.pixels,
            width: luma.width,
            height: luma.height
        )
        return SmartCullMath.normalizedSharpness(variance: variance)
    }

    static func downsampledLuma(of cgImage: CGImage) -> (pixels: [Float], width: Int, height: Int)? {
        let sourceW = cgImage.width
        let sourceH = cgImage.height
        guard sourceW > 0, sourceH > 0 else { return nil }
        let longEdge = max(sourceW, sourceH)
        let scale = longEdge > maximumScoreDimension
            ? Double(maximumScoreDimension) / Double(longEdge)
            : 1.0
        let width = max(Int((Double(sourceW) * scale).rounded()), 1)
        let height = max(Int((Double(sourceH) * scale).rounded()), 1)
        var bytes = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        return (bytes.map { Float($0) / 255.0 }, width, height)
    }

    private static func faceQuality(of cgImage: CGImage) -> Double {
        #if canImport(Vision)
        let request = VNDetectFaceCaptureQualityRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return 0
        }
        let qualities = (request.results ?? []).compactMap { observation -> Double? in
            guard let quality = observation.faceCaptureQuality else { return nil }
            return Double(quality)
        }
        guard !qualities.isEmpty else { return 0 }
        return min(max(qualities.reduce(0, +) / Double(qualities.count), 0), 1)
        #else
        return 0
        #endif
    }

    private static func aestheticsScore(of cgImage: CGImage) async -> Double {
        #if canImport(Vision)
        if #available(iOS 18.0, *) {
            do {
                let request = CalculateImageAestheticsScoresRequest()
                let observation = try await request.perform(on: cgImage)
                let raw = Double(observation.overallScore)
                return min(max((raw + 1.0) * 0.5, 0), 1)
            } catch {
                return 0
            }
        }
        #endif
        return 0
    }
}

extension SmartCullEngine {
    /// Scores up to `maximumBatchCount` assets off the main actor. Thumbnails are requested at
    /// ≤ 512 px via `GalleryPhotoLibrary` and scored sequentially to keep RAM low.
    @MainActor
    func scoreAssets(_ assets: [PHAsset], library: GalleryPhotoLibrary = .shared) async -> [SmartCullScore] {
        let batch = Array(assets.prefix(Self.maximumBatchCount))
        var results: [SmartCullScore] = []
        results.reserveCapacity(batch.count)
        for asset in batch {
            if Task.isCancelled { break }
            guard let image = await library.requestThumbnail(
                for: asset,
                maxPixel: Self.maximumScoreDimension
            ), let cgImage = image.cgImage else {
                continue
            }
            let score = await self.score(cgImage: cgImage, id: asset.localIdentifier)
            results.append(score)
        }
        return SmartCullMath.rank(results)
    }
}
