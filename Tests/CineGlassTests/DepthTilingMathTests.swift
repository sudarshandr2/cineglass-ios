import Foundation
import Testing
@testable import CineGlass

@Suite("Observed depth tiling math (Stages 1-5)")
struct DepthTilingMathTests {
    private final class BundleToken: NSObject {}

    private struct GoldenRoot: Decodable {
        let optical: GoldenOptical
    }

    private struct GoldenOptical: Decodable {
        let huberIrls: GoldenHuber
    }

    private struct GoldenHuber: Decodable {
        let delta: Double
        let dTile: [[Double]]
        let dGlobalCorrupt: [[Double]]
        let expectedA: Double
        let expectedB: Double
        let expectedR2: Double
        let expectedInlierRmse: Double
        let expectedValid: Bool

        enum CodingKeys: String, CodingKey {
            case delta
            case dTile = "d_tile"
            case dGlobalCorrupt = "d_global_corrupt"
            case expectedA = "expected_a"
            case expectedB = "expected_b"
            case expectedR2 = "expected_r2"
            case expectedInlierRmse = "expected_inlier_rmse"
            case expectedValid = "expected_valid"
        }
    }

    private static func loadGoldenHuber() throws -> GoldenHuber {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "golden_parity_v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GoldenRoot.self, from: data).optical.huberIrls
    }

    private static func lens(_ id: String) throws -> LensProfile {
        let profiles = LensProfileLoader.loadAll(from: .main)
        guard let profile = profiles.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return profile
    }

    // MARK: - Stage 3: Huber IRLS

    @Test("Huber IRLS recovers affine alignment against golden vectors with 15% outliers")
    func huberIRLSParityAndOutlierRobustness() throws {
        let golden = try Self.loadGoldenHuber()
        let dTile = golden.dTile.flatMap { $0 }
        let dGlobal = golden.dGlobalCorrupt.flatMap { $0 }
        #expect(dTile.count == 100)
        #expect(dGlobal.count == 100)

        let result = TiledDepthFusion.huberIRLSAffine(
            dTile: dTile,
            dGlobal: dGlobal,
            delta: golden.delta
        )
        #expect(result.valid == golden.expectedValid)
        #expect(result.valid)
        #expect(abs(result.a - golden.expectedA) < 1e-5)
        #expect(abs(result.b - golden.expectedB) < 1e-5)
        #expect(abs(result.r2 - golden.expectedR2) < 1e-4)
        #expect(abs(result.inlierRMSE - golden.expectedInlierRmse) < 1e-3)
        #expect(result.r2 > 0.95)
        #expect(result.inlierRMSE < 0.01)

        // Plain least squares is badly biased by the 15 corrupted samples.
        let count = Double(dTile.count)
        let meanX = dTile.reduce(0, +) / count
        let meanY = dGlobal.reduce(0, +) / count
        var numerator = 0.0
        var denominator = 0.0
        for index in dTile.indices {
            numerator += (dTile[index] - meanX) * (dGlobal[index] - meanY)
            denominator += (dTile[index] - meanX) * (dTile[index] - meanX)
        }
        let plainSlope = numerator / denominator
        #expect(abs(plainSlope - golden.expectedA) > 5.0 * abs(result.a - golden.expectedA))

        // Alignment helper applies the solved affine transform.
        let aligned = TiledDepthFusion.alignDepthTile(dTile: dTile, dGlobal: dGlobal, delta: golden.delta)
        #expect(aligned.result.valid)
        for index in dTile.indices {
            let expected = result.a * dTile[index] + result.b
            #expect(abs(aligned.aligned[index] - expected) < 1e-9)
        }
    }

    @Test("Huber IRLS rejects negative-slope, uncorrelated and flat tiles back to D_global")
    func huberIRLSRejectsPathologicalTiles() {
        let x = (0..<100).map { 0.5 + 12.0 * Double($0) / 99.0 }
        let inverted = x.map { -0.8 * $0 + 2.0 }
        let bad = TiledDepthFusion.huberIRLSAffine(dTile: x, dGlobal: inverted, delta: 0.05)
        #expect(!bad.valid)
        #expect(bad.a == 1.0 && bad.b == 0.0)
        let aligned = TiledDepthFusion.alignDepthTile(dTile: x, dGlobal: inverted, delta: 0.05)
        #expect(!aligned.result.valid)
        #expect(aligned.aligned == inverted)

        // Deterministic noise with low R² is rejected.
        var rngState: UInt64 = 0x5DEECE66D
        var noise = [Double]()
        noise.reserveCapacity(x.count)
        for _ in x.indices {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            let unit = Double((rngState >> 11) & 0x1F_FFFF_FFFF_FFFF) / Double(0x1F_FFFF_FFFF_FFFF)
            noise.append(5.0 + 2.0 * (unit * 4.0 - 2.0))
        }
        let noisy = TiledDepthFusion.huberIRLSAffine(dTile: x, dGlobal: noise, delta: 0.05)
        #expect(!noisy.valid)
        #expect(noisy.a == 1.0 && noisy.b == 0.0)

        // Near-zero variance tile is rejected.
        let flat = [Double](repeating: 3.0, count: 64)
        let flatResult = TiledDepthFusion.huberIRLSAffine(dTile: flat, dGlobal: flat, delta: 0.05)
        #expect(!flatResult.valid)
        #expect(flatResult.r2 == 0.0)
    }

    // MARK: - Stage 4: raised-cosine blending

    @Test("Separable raised-cosine blending removes seams with zero jump")
    func raisedCosineBlendZeroSeamJump() {
        let sharedValues = [Double](repeating: 2.5, count: 40 * 28)
        let identical = [
            DepthTile(
                values: sharedValues,
                width: 28,
                height: 40,
                y0: 0,
                x0: 0,
                taper: TileTaper(top: false, left: false, bottom: false, right: true)
            ),
            DepthTile(
                values: sharedValues,
                width: 28,
                height: 40,
                y0: 0,
                x0: 20,
                taper: TileTaper(top: false, left: true, bottom: false, right: false)
            )
        ]
        let composited = TiledDepthFusion.raisedCosineBlend(
            tiles: identical,
            canvasWidth: 48,
            canvasHeight: 40,
            overlap: 8
        )
        #expect(composited.count == 48 * 40)
        for value in composited {
            #expect(abs(value - 2.5) < 1e-12)
        }
        for y in 0..<40 {
            for x in 1..<48 {
                #expect(abs(composited[y * 48 + x] - composited[y * 48 + x - 1]) < 1e-9)
            }
        }

        // Two different constant tiles blend smoothly across the overlap band.
        let different = [
            DepthTile(
                values: [Double](repeating: 0.0, count: 40 * 28),
                width: 28,
                height: 40,
                y0: 0,
                x0: 0,
                taper: TileTaper(top: false, left: false, bottom: false, right: true)
            ),
            DepthTile(
                values: [Double](repeating: 1.0, count: 40 * 28),
                width: 28,
                height: 40,
                y0: 0,
                x0: 20,
                taper: TileTaper(top: false, left: true, bottom: false, right: false)
            )
        ]
        let blended = TiledDepthFusion.raisedCosineBlend(
            tiles: different,
            canvasWidth: 48,
            canvasHeight: 40,
            overlap: 8
        )
        let row = (0..<48).map { blended[20 * 48 + $0] }
        for index in 1..<48 {
            #expect(row[index] >= row[index - 1] - 1e-12)
            #expect(abs(row[index] - row[index - 1]) < 0.25)
        }
        #expect(abs(row[0] - 0.0) < 1e-12)
        #expect(abs(row[47] - 1.0) < 1e-12)
        #expect(abs(row[23] + row[24] - 1.0) < 1e-9)
        #expect(abs(row[23] - 0.5) < 0.1)
        #expect(abs(row[24] - 0.5) < 0.1)

        // 3×3 tiled constant field with outer borders untapered.
        var tiles3: [DepthTile] = []
        for ty in 0..<3 {
            for tx in 0..<3 {
                tiles3.append(
                    DepthTile(
                        values: [Double](repeating: 1.75, count: 24 * 24),
                        width: 24,
                        height: 24,
                        y0: ty * 16,
                        x0: tx * 16,
                        taper: TileTaper(top: ty > 0, left: tx > 0, bottom: ty < 2, right: tx < 2)
                    )
                )
            }
        }
        let composited3 = TiledDepthFusion.raisedCosineBlend(
            tiles: tiles3,
            canvasWidth: 56,
            canvasHeight: 56,
            overlap: 8
        )
        for value in composited3 {
            #expect(abs(value - 1.75) < 1e-12)
        }
    }

    // MARK: - Stage 5: high-frequency contour fusion

    @Test("High-frequency contour fusion retains sharp contours and strips low-frequency drift")
    func highFrequencyContourFusion() {
        let width = 64
        let height = 48
        var base = [Double](repeating: 0, count: width * height)
        var bump = [Double](repeating: 0, count: width * height)
        var tiled = [Double](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                base[index] = 8.0 + 0.02 * Double(x)
                let dx = (Double(x) - 44.0) / 2.2
                bump[index] = 0.6 * exp(-(dx * dx))
                let drift = 0.04 * (Double(x) - 32.0)
                tiled[index] = base[index] + bump[index] + drift
            }
        }
        let fused = TiledDepthFusion.highFrequencyContourFusion(
            dTiled: tiled,
            dGlobalUp: base,
            width: width,
            height: height,
            sigmaPx: 10.0
        )
        let center = 24 * width + 44
        let residual = fused[center] - base[center]
        #expect(residual > 0.35)
        #expect(residual > 0.70 * bump[center])
        // Low-frequency drift is stripped far from the contour.
        #expect(abs((fused[24 * width + 56] - base[24 * width + 56]) - 0.0) < 0.05)
        #expect(abs((tiled[24 * width + 56] - base[24 * width + 56]) - 0.0) > 0.8)
        // Interior flat region stays clean.
        for x in 14..<30 {
            #expect(abs(fused[24 * width + x] - base[24 * width + x]) < 0.05)
        }
        // Contour stands clearly above its neighborhood.
        #expect(fused[center] - fused[24 * width + 34] > 0.30)
        // Global metric mean is preserved while retaining the local contour.
        let meanBase = base.reduce(0, +) / Double(base.count)
        let meanFused = fused.reduce(0, +) / Double(fused.count)
        #expect(abs(meanFused - meanBase) < 0.01)
    }

    // MARK: - Memory budget & SHA-256

    @Test("MemoryBudgetMonitor selects 3x3, 2x2 and single-pass tiers with gather counts")
    func memoryBudgetTierSelection() {
        #expect(MemoryBudgetMonitor.tier(forAvailableBytes: 2_000_000_000) == .full3x3)
        #expect(MemoryBudgetMonitor.tier(forAvailableBytes: 1_200_000_000) == .full3x3)
        #expect(MemoryBudgetMonitor.tier(forAvailableBytes: 1_199_999_999) == .reduced2x2)
        #expect(MemoryBudgetMonitor.tier(forAvailableBytes: 512_000_000) == .reduced2x2)
        #expect(MemoryBudgetMonitor.tier(forAvailableBytes: 511_999_999) == .singlePass)

        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .full3x3).background == 448)
        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .full3x3).foreground == 384)
        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .reduced2x2).background == 256)
        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .reduced2x2).foreground == 192)
        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .singlePass).background < 256)
        #expect(MemoryBudgetMonitor.recommendedGatherSamples(for: .singlePass).foreground < 192)

        let snapshot = MemoryBudgetMonitor.snapshot(
            forAvailableBytes: 900_000_000,
            totalPhysicalBytes: 6_000_000_000
        )
        #expect(snapshot.tier == .reduced2x2)
        #expect(snapshot.tileGridSide == 2)
        #expect(snapshot.backgroundGatherSamples == 256)
        #expect(snapshot.foregroundGatherSamples == 192)
        #expect(MemoryBudgetMonitor.current().tileGridSide >= 1)
    }

    @Test("SHA256Verifier streams and verifies data/file digests")
    func sha256VerifierBehavior() throws {
        // NIST test vectors.
        #expect(
            SHA256Verifier.hashHex(Data())
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        let abc = Data("abc".utf8)
        let abcDigest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        #expect(SHA256Verifier.hashHex(abc) == abcDigest)
        #expect(SHA256Verifier.verify(abc, expectedHex: abcDigest))
        #expect(SHA256Verifier.verify(abc, expectedHex: abcDigest.uppercased()))
        #expect(!SHA256Verifier.verify(abc, expectedHex: String(repeating: "0", count: 64)))

        // Incremental streaming matches one-shot.
        var incremental = SHA256Verifier()
        incremental.update(Data("a".utf8))
        incremental.update(Data("b".utf8))
        incremental.update(Data("c".utf8))
        #expect(incremental.finalize() == abcDigest)

        // Chunked file verification.
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-sha-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        var payload = Data()
        for index in 0..<20_000 {
            payload.append(UInt8((index * 37) & 0xFF))
        }
        let digest = SHA256Verifier.hashHex(payload)
        try payload.write(to: tempURL)
        let good = try SHA256Verifier.verify(fileAt: tempURL, expectedHex: digest, chunkSize: 1024)
        #expect(good.matches)
        #expect(good.byteCount == Int64(payload.count))
        #expect(good.actualHex == digest)
        let bad = try SHA256Verifier.verify(
            fileAt: tempURL,
            expectedHex: String(repeating: "f", count: 64),
            chunkSize: 1024
        )
        #expect(!bad.matches)
        #expect(bad.byteCount == Int64(payload.count))
    }

    // MARK: - NativeDepthFallback

    @Test("NativeDepthFallback converts DepthMapArchive meters/disparity and offline plane")
    func nativeDepthFallbackConversion() throws {
        // Metric depth archive (meters) -> inverse depth, focalLengthPx from EXIF.
        let metersArchive = DepthMapArchive(
            width: 2,
            height: 2,
            isDisparity: false,
            depthDataAccuracyRawValue: 1,
            isFiltered: true,
            values: [1.0, 2.0, 4.0, 0.0]
        )
        let metersMap = try #require(
            NativeDepthFallback.convertArchive(metersArchive, exifFocalLength35mm: 50.0)
        )
        #expect(metersMap.source == .avDepthData)
        #expect(metersMap.width == 2 && metersMap.height == 2)
        #expect(abs(metersMap.inverseDepth[0] - 1.0) < 1e-6)
        #expect(abs(metersMap.inverseDepth[1] - 0.5) < 1e-6)
        #expect(abs(metersMap.inverseDepth[2] - 0.25) < 1e-6)
        #expect(metersMap.inverseDepth[3] == 0.0)
        #expect(abs(metersMap.focalLengthPx - (50.0 / 36.0 * 2.0)) < 1e-9)
        #expect(abs((metersMap.depthMeters(atX: 1, y: 0) ?? 0) - 2.0) < 1e-6)
        #expect(metersMap.depthMeters(atX: 9, y: 0) == nil)

        // Disparity archive already carries 1/meters; focalLengthPx scales with EXIF.
        let disparityArchive = DepthMapArchive(
            width: 2,
            height: 2,
            isDisparity: true,
            depthDataAccuracyRawValue: 0,
            isFiltered: false,
            values: [0.5, 0.25, 0.0, -1.0]
        )
        let disparityMap = try #require(
            NativeDepthFallback.convertArchive(disparityArchive, exifFocalLength35mm: 85.0)
        )
        #expect(disparityMap.source == .avDepthData)
        #expect(abs(disparityMap.inverseDepth[0] - 0.5) < 1e-6)
        #expect(abs(disparityMap.inverseDepth[1] - 0.25) < 1e-6)
        #expect(disparityMap.inverseDepth[2] == 0.0)
        #expect(disparityMap.inverseDepth[3] == 0.0)
        #expect(abs(disparityMap.focalLengthPx - (85.0 / 36.0 * 2.0)) < 1e-9)

        // EXIF focal length scaling is linear.
        let wideMap = try #require(
            NativeDepthFallback.convertArchive(metersArchive, exifFocalLength35mm: 28.0)
        )
        #expect(abs(wideMap.focalLengthPx / metersMap.focalLengthPx - 28.0 / 50.0) < 1e-9)

        // No archive -> smooth, finite, positive metric depth plane.
        let offlineInput = DepthEstimationInput(
            width: 4,
            height: 3,
            rgbLinear: nil,
            exifFocalLength35mm: 28.0,
            depthArchive: nil
        )
        let offlineMap = NativeDepthFallback.makeMetricDepthMap(for: offlineInput)
        #expect(offlineMap.source == .heuristicFallback)
        #expect(offlineMap.width == 4 && offlineMap.height == 3)
        #expect(offlineMap.inverseDepth.count == 12)
        #expect(offlineMap.inverseDepth.allSatisfy { $0.isFinite && $0 > 0 })
        #expect(abs(offlineMap.focalLengthPx - (28.0 / 36.0 * 4.0)) < 1e-9)
        for value in offlineMap.inverseDepth {
            #expect(value > Float(1.0 / 4.5) && value < Float(1.0 / 2.9))
        }

        // Adversarial zero-sized request is clamped to a 1×1 finite plane.
        let zeroMap = NativeDepthFallback.heuristicPlane(
            width: 0,
            height: 0,
            exifFocalLength35mm: nil
        )
        #expect(zeroMap.width == 1 && zeroMap.height == 1)
        #expect(zeroMap.focalLengthPx > 0)
        #expect(zeroMap.inverseDepth.allSatisfy { $0.isFinite && $0 > 0 })
        #expect(zeroMap.source == .heuristicFallback)

        // Invalid archive content falls back cleanly to the heuristic plane.
        let invalidArchive = DepthMapArchive(
            width: 2,
            height: 2,
            isDisparity: false,
            depthDataAccuracyRawValue: 0,
            isFiltered: false,
            values: [0, -1, 0, 0]
        )
        let invalidInput = DepthEstimationInput(
            width: 2,
            height: 2,
            exifFocalLength35mm: 50.0,
            depthArchive: invalidArchive
        )
        let invalidMap = NativeDepthFallback.makeMetricDepthMap(for: invalidInput)
        #expect(invalidMap.source == .heuristicFallback)
        #expect(invalidMap.inverseDepth.allSatisfy { $0.isFinite && $0 > 0 })

        let archiveInput = DepthEstimationInput(
            width: 2,
            height: 2,
            exifFocalLength35mm: 50.0,
            depthArchive: metersArchive
        )
        let archiveMap = NativeDepthFallback.makeMetricDepthMap(for: archiveInput)
        #expect(archiveMap.source == .avDepthData)
        #expect(abs(archiveMap.inverseDepth[0] - 1.0) < 1e-6)
    }

    @Test("DepthPro2CoreMLEstimator falls back cleanly before model download")
    func depthProEngineOfflineFallback() async throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-missing-\(UUID().uuidString).mlmodelc")
        let estimator = DepthPro2CoreMLEstimator(modelURL: missingURL)
        let available = await estimator.isModelAvailable
        #expect(available == false)

        let archive = DepthMapArchive(
            width: 2,
            height: 2,
            isDisparity: false,
            depthDataAccuracyRawValue: 1,
            isFiltered: true,
            values: [2.0, 2.0, 4.0, 4.0]
        )
        let input = DepthEstimationInput(
            width: 2,
            height: 2,
            rgbLinear: nil,
            exifFocalLength35mm: 50.0,
            depthArchive: archive
        )
        let map = try await estimator.estimateMetricDepth(for: input)
        #expect(map.source == .avDepthData)
        #expect(abs(map.inverseDepth[0] - 0.5) < 1e-6)
        #expect(abs(map.focalLengthPx - (50.0 / 36.0 * 2.0)) < 1e-9)

        let planeInput = DepthEstimationInput(
            width: 4,
            height: 3,
            rgbLinear: nil,
            exifFocalLength35mm: 43.0,
            depthArchive: nil
        )
        let planeMap = try await estimator.estimateMetricDepth(for: planeInput)
        #expect(planeMap.source == .heuristicFallback)
        #expect(planeMap.inverseDepth.allSatisfy { $0.isFinite && $0 > 0 })
        #expect(abs(planeMap.focalLengthPx - (43.0 / 36.0 * 4.0)) < 1e-9)
    }
}
