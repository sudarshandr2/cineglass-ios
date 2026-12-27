import Foundation
import Metal
import Testing
@testable import CineGlass

@Suite("CoC signed math and dual-sign chromatic PSF (Stages 6-9)")
struct CoCAndPSFTests {
    private final class BundleToken: NSObject {}

    // MARK: - Focus-plane median reference (CPU mirror for Stage 6)

    private enum FocusPlaneReference {
        /// Returns the median of valid positive finite values in a `(2r+1)` window around `(x, y)`.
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
            guard !samples.isEmpty else { return nil }
            let sorted = samples.sorted()
            let middle = sorted.count / 2
            if sorted.count % 2 == 1 {
                return sorted[middle]
            }
            return 0.5 * (sorted[middle - 1] + sorted[middle])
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

    // MARK: - Golden vector schema

    private struct GoldenRoot: Decodable {
        let optical: GoldenOptical
    }

    private struct GoldenOptical: Decodable {
        let signedCoc: GoldenSignedCoC
        let centerBokeh40x: GoldenCenterBokeh
        let psfCanonical49: GoldenPSFCanonical
        let cocFormula: GoldenCoCFormula
    }

    private struct GoldenSignedCoC: Decodable {
        let lenses: [String: GoldenSignedCoCLens]
    }

    private struct GoldenSignedCoCLens: Decodable {
        let widthPx: Int
        let distancesM: [Double]
        let cocPx: [Double]
        let cocMm: [Double]
        let equivalentAperture: Double
        let infinityCocPx: Double
        let manualFocus1p5mCocPxAt8m: Double
        let stoppedDown1StopCocPxAt8m: Double
        let zFocusM: Double

        enum CodingKeys: String, CodingKey {
            case widthPx = "width_px"
            case distancesM = "distances_m"
            case cocPx = "coc_px"
            case cocMm = "coc_mm"
            case equivalentAperture = "equivalent_aperture"
            case infinityCocPx = "infinity_coc_px"
            case manualFocus1p5mCocPxAt8m = "manual_focus_1p5m_coc_px_at_8m"
            case stoppedDown1StopCocPxAt8m = "stopped_down_1_stop_coc_px_at_8m"
            case zFocusM = "z_focus_m"
        }
    }

    private struct GoldenCenterBokeh: Decodable {
        let orderedSmallestToLargest: [GoldenCenterRow]

        enum CodingKeys: String, CodingKey {
            case orderedSmallestToLargest = "ordered_smallest_to_largest"
        }
    }

    private struct GoldenCenterRow: Decodable {
        let id: String
        let engravingLabel: String
        let equivalentFocalLength35mm: Double
        let equivalentMinAperture: Double
        let entrancePupilDiameterMM: Double
        let centerBokehDiameterMM: Double
        let centerBokehDiameterAtWidth3000Px: Double
        let relativeToSmallest: Double
    }

    private struct GoldenPSFCanonical: Decodable {
        let radialBins: Int
        let lenses: [String: GoldenCanonicalLens]

        enum CodingKeys: String, CodingKey {
            case radialBins = "radial_bins"
            case lenses
        }
    }

    private struct GoldenCanonicalLens: Decodable {
        let front: GoldenCanonicalSign
        let rear: GoldenCanonicalSign
    }

    private struct GoldenCanonicalSign: Decodable {
        let fields: [String: GoldenPSFField]
    }

    private struct GoldenPSFField: Decodable {
        let rmsRgb: [Double]
        let centroidVuRgb: [[Double]]
        let radialBinsRgb: [[Double]]

        enum CodingKeys: String, CodingKey {
            case rmsRgb = "rms_rgb"
            case centroidVuRgb = "centroid_vu_rgb"
            case radialBinsRgb = "radial_bins_rgb"
        }
    }

    private struct GoldenCoCFormula: Decodable {
        let equivalentFocalMM: Double
        let equivalentAperture: Double
        let zFocusM: Double
        let zM: Double
        let widthPx: Double
        let cocMm: Double
        let cocPx: Double

        enum CodingKeys: String, CodingKey {
            case equivalentFocalMM = "equivalent_focal_mm"
            case equivalentAperture = "equivalent_aperture"
            case zFocusM = "z_focus_m"
            case zM = "z_m"
            case widthPx = "width_px"
            case cocMm = "coc_mm"
            case cocPx = "coc_px"
        }
    }

    // MARK: - Helpers

    private static func loadGoldenOptical() throws -> GoldenOptical {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "golden_parity_v1", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(GoldenRoot.self, from: data).optical
    }

    private static func lens(_ id: String) throws -> LensProfile {
        let profiles = LensProfileLoader.loadAll(from: .main)
        guard let profile = profiles.first(where: { $0.id == id }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return profile
    }

    private static func makeBaker() throws -> PSFBaker {
        do {
            return try PSFBaker()
        } catch PSFBakerError.metalUnavailable {
            throw CocoaError(.featureUnsupported)
        }
    }

    private static func requireCoCEngine() throws -> CoCAndTileEngine {
        guard let engine = CoCAndTileEngine.shared else {
            throw CocoaError(.featureUnsupported)
        }
        return engine
    }

    private struct KernelMoments {
        let rms: [Double]
        let centroid: [[Double]]
    }

    private static func kernelMoments(_ kernel: [Float]) -> KernelMoments {
        let size = 49
        let center = 24.0
        let radiusPx = 23.5
        var totals = [Double](repeating: 0, count: 3)
        var centroids = [[Double]](repeating: [0, 0], count: 3)
        for y in 0..<size {
            let u = -(Double(y) - center) / radiusPx
            for x in 0..<size {
                let v = (Double(x) - center) / radiusPx
                let base = (y * size + x) * 3
                for channel in 0..<3 {
                    let value = Double(kernel[base + channel])
                    totals[channel] += value
                    centroids[channel][0] += value * v
                    centroids[channel][1] += value * u
                }
            }
        }
        for channel in 0..<3 {
            let total = max(totals[channel], 1e-12)
            centroids[channel][0] /= total
            centroids[channel][1] /= total
        }
        var rms = [Double](repeating: 0, count: 3)
        for y in 0..<size {
            let u = -(Double(y) - center) / radiusPx
            for x in 0..<size {
                let v = (Double(x) - center) / radiusPx
                let base = (y * size + x) * 3
                for channel in 0..<3 {
                    let value = Double(kernel[base + channel])
                    let dv = v - centroids[channel][0]
                    let du = u - centroids[channel][1]
                    rms[channel] += value * (dv * dv + du * du)
                }
            }
        }
        for channel in 0..<3 {
            let total = max(totals[channel], 1e-12)
            rms[channel] = sqrt(max(rms[channel] / total, 0))
        }
        return KernelMoments(rms: rms, centroid: centroids)
    }

    private static func radialBins(_ kernel: [Float], bins: Int = 18) -> [Double] {
        let size = 49
        let center = 24.0
        let radiusPx = 23.5
        var out = [Double](repeating: 0, count: bins * 3)
        for y in 0..<size {
            for x in 0..<size {
                let rr = hypot(Double(x) - center, Double(y) - center) / radiusPx
                let bin = min(max(Int(floor(rr * Double(bins))), 0), bins - 1)
                let base = (y * size + x) * 3
                for channel in 0..<3 {
                    out[bin * 3 + channel] += Double(kernel[base + channel])
                }
            }
        }
        return out
    }

    private static func channelSums(_ kernel: [Float]) -> [Double] {
        var sums = [Double](repeating: 0, count: 3)
        let pixelCount = kernel.count / 3
        for index in 0..<pixelCount {
            sums[0] += Double(kernel[index * 3])
            sums[1] += Double(kernel[index * 3 + 1])
            sums[2] += Double(kernel[index * 3 + 2])
        }
        return sums
    }

    private static func psnr(_ reference: [Double], _ candidate: [Double]) -> Double {
        guard reference.count == candidate.count, !reference.isEmpty else { return -Double.infinity }
        var sumSquared = 0.0
        for index in reference.indices {
            let delta = reference[index] - candidate[index]
            guard delta.isFinite else { return -Double.infinity }
            sumSquared += delta * delta
        }
        let mse = sumSquared / Double(reference.count)
        if mse <= 1e-20 { return 200.0 }
        return 10.0 * log10(1.0 / mse)
    }

    private static func correlation(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 0 }
        let n = Double(lhs.count)
        let meanL = lhs.reduce(0, +) / n
        let meanR = rhs.reduce(0, +) / n
        var covariance = 0.0
        var varianceL = 0.0
        var varianceR = 0.0
        for index in lhs.indices {
            let dl = lhs[index] - meanL
            let dr = rhs[index] - meanR
            covariance += dl * dr
            varianceL += dl * dl
            varianceR += dr * dr
        }
        let denominator = sqrt(varianceL * varianceR)
        return denominator > 1e-15 ? covariance / denominator : 0
    }

    private static let canonicalFields: [(height: Double, key: String)] = [
        (0.0, "0.00"),
        (0.5, "0.50"),
        (0.97, "0.97")
    ]

    private static func standardDeviation(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        var variance = 0.0
        for value in values {
            let d = value - mean
            variance += d * d
        }
        return sqrt(variance / Double(values.count))
    }

    // MARK: - 1. Shared Metal ABI

    @Test("Optical Shader uniform mirrors match the 16-byte-aligned Metal ABI")
    func opticalShaderUniformLayouts() {
        #expect(MemoryLayout<SIMD4<Float>>.stride == 16)
        #expect(MemoryLayout<SIMD4<UInt32>>.stride == 16)

        #expect(MemoryLayout<PSFBakerUniforms>.size == 240)
        #expect(MemoryLayout<PSFBakerUniforms>.stride == 240)
        #expect(MemoryLayout<PSFBakerUniforms>.alignment == 16)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.dimensions) == 0)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.cell) == 16)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.lens) == 32)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.lens2) == 48)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeA) == 64)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeB) == 80)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeC) == 96)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeD) == 112)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeE) == 128)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeF) == 144)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeG) == 160)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.shapeH) == 176)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.locaScaleRGB) == 192)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.chromaShiftU) == 208)
        #expect(MemoryLayout<PSFBakerUniforms>.offset(of: \.chromaShiftV) == 224)

        #expect(MemoryLayout<CoCUniforms>.size == 96)
        #expect(MemoryLayout<CoCUniforms>.stride == 96)
        #expect(MemoryLayout<CoCUniforms>.alignment == 16)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.image) == 0)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.tap) == 16)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.focus) == 32)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.lens) == 48)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.options) == 64)
        #expect(MemoryLayout<CoCUniforms>.offset(of: \.extra) == 80)

        #expect(MemoryLayout<TileBoundsRecord>.size == 16)
        #expect(MemoryLayout<TileBoundsRecord>.stride == 16)
        #expect(MemoryLayout<TileBoundsRecord>.alignment == 16)
        #expect(MemoryLayout<TileBoundsRecord>.offset(of: \.bounds) == 0)
        #expect(MemoryLayout<FocusResult>.size == 16)
        #expect(MemoryLayout<FocusResult>.alignment == 16)
        #expect(MemoryLayout<FocusResult>.offset(of: \.focus) == 0)

        let record = TileBoundsRecord(
            maxBgRadius: 10.0,
            maxFgRadius: 6.0,
            minCoC: -12.0,
            maxCoC: 20.0
        )
        #expect(record.bounds == SIMD4<Float>(10.0, 6.0, -12.0, 20.0))
        #expect(record.maxBgRadius == 10.0)
        #expect(record.maxFgRadius == 6.0)
        #expect(record.minCoC == -12.0)
        #expect(record.maxCoC == 20.0)

        if let hc50 = try? Self.lens("hc_50_f35") {
            let uniforms = PSFBakerUniforms.make(
                lens: hc50,
                sign: .front,
                apertureFactor: 1.0,
                clipStrength: Float(hc50.opticalPSF.frontBaffleClip)
            )
            #expect(uniforms.dimensions == SIMD4<UInt32>(49, 13, 8, 128))
            #expect(uniforms.cell == SIMD4<Float>(1.0, -1.0, Float(hc50.opticalPSF.frontBaffleClip), -1.0))
            #expect(uniforms.locaScaleRGB == SIMD4<Float>(0.55, 0.0, 1.0, 0.0))
        }
    }

    // MARK: - 2. Stage 8 pure signed CoC

    @Test("SignedCoCMath matches golden vectors across all six lenses")
    func signedCoCMatchesGoldenTables() throws {
        let golden = try Self.loadGoldenOptical()
        for lensID in ["hc_50_f35", "hc_80_f28", "hc_150_f32", "leica_q_28_f17", "leica_q3_43_f2", "batis_85_f18"] {
            let profile = try Self.lens(lensID)
            let row = try #require(golden.signedCoc.lenses[lensID])
            let widthPx = Double(row.widthPx)
            let nEq = try SignedCoCMath.equivalentAperture(lens: profile)
            #expect(abs(nEq - row.equivalentAperture) < 1e-12)
            for index in row.distancesM.indices {
                let z = row.distancesM[index]
                let px = try SignedCoCMath.signedCoCPx(
                    zM: z,
                    zFocusM: row.zFocusM,
                    lens: profile,
                    widthPx: widthPx
                )
                let mm = try SignedCoCMath.signedCoCMM(
                    zM: z,
                    zFocusM: row.zFocusM,
                    equivalentFocalMM: profile.equivalentFocalLength35mm,
                    equivalentAperture: nEq
                )
                #expect(abs(px - row.cocPx[index]) < 1e-4, "\(lensID) z=\(z) px \(px) vs \(row.cocPx[index])")
                #expect(abs(mm - row.cocMm[index]) < 1e-6, "\(lensID) z=\(z) mm \(mm) vs \(row.cocMm[index])")
            }
            let infinityPx = try SignedCoCMath.signedCoCPx(
                zM: .infinity,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx
            )
            #expect(abs(infinityPx - row.infinityCocPx) < 1e-4)
            let manualPx = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: 1.5,
                lens: profile,
                widthPx: widthPx
            )
            #expect(abs(manualPx - row.manualFocus1p5mCocPxAt8m) < 1e-3)
            let stoppedPx = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx,
                aperture: profile.physicalMinAperture * 2.0
            )
            #expect(abs(stoppedPx - row.stoppedDown1StopCocPxAt8m) < 1e-4)

            // Sign convention + zero at focus.
            let zero = try SignedCoCMath.signedCoCPx(
                zM: row.zFocusM,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx
            )
            #expect(abs(zero) < 1e-12)
            let near = try SignedCoCMath.signedCoCPx(
                zM: 1.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx
            )
            let far = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx
            )
            #expect(near < 0 && far > 0)

            // Stopping down one stop halves CoC; 2 stops quarters it.
            let openPx = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx
            )
            let oneStop = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx,
                aperture: profile.physicalMinAperture * 2.0
            )
            let twoStops = try SignedCoCMath.signedCoCPx(
                zM: 8.0,
                zFocusM: row.zFocusM,
                lens: profile,
                widthPx: widthPx,
                aperture: profile.physicalMinAperture * 4.0
            )
            #expect(abs(abs(oneStop) - abs(openPx) * 0.5) < 1e-9)
            #expect(abs(abs(twoStops) - abs(openPx) * 0.25) < 1e-9)
            #expect(abs(oneStop) < abs(openPx))
            #expect(abs(twoStops) < abs(oneStop))
        }

        let formula = golden.cocFormula
        let formulaMM = try SignedCoCMath.signedCoCMM(
            zM: formula.zM,
            zFocusM: formula.zFocusM,
            equivalentFocalMM: formula.equivalentFocalMM,
            equivalentAperture: formula.equivalentAperture
        )
        #expect(abs(formulaMM - formula.cocMm) < 1e-6)
        #expect(abs(formulaMM * formula.widthPx / 36.0 - formula.cocPx) < 1e-4)
    }

    @Test("1/40 magnification center bokeh ordering matches physical entrance pupil")
    func centerBokehOrderingAtFortyX() throws {
        let golden = try Self.loadGoldenOptical()
        let expectedOrder = [
            "hc_50_f35",
            "leica_q_28_f17",
            "leica_q3_43_f2",
            "hc_80_f28",
            "hc_150_f32",
            "batis_85_f18"
        ]
        let rows = golden.centerBokeh40x.orderedSmallestToLargest
        #expect(rows.map(\.id) == expectedOrder)
        var previous = 0.0
        let smallest = try #require(rows.first?.centerBokehDiameterMM)
        for row in rows {
            let profile = try Self.lens(row.id)
            let diameter = try SignedCoCMath.centerBokehDiameterMM(lens: profile, magnification: 0.025)
            #expect(abs(diameter - row.centerBokehDiameterMM) < 1e-6)
            #expect(diameter > previous)
            previous = diameter
            let pupil = try SignedCoCMath.entrancePupilDiameterMM(lens: profile)
            #expect(abs(pupil - row.entrancePupilDiameterMM) < 1e-6)
            #expect(abs(pupil / 40.0 - diameter) < 1e-9)
            #expect(abs(row.relativeToSmallest - row.centerBokehDiameterMM / smallest) < 1e-4)
            #expect(abs(row.centerBokehDiameterMM * 3000.0 / 36.0 - row.centerBokehDiameterAtWidth3000Px) < 1e-4)

            let stopped = try SignedCoCMath.centerBokehDiameterMM(
                lens: profile,
                magnification: 0.025,
                aperture: profile.physicalMinAperture * 4.0
            )
            #expect(abs(stopped - diameter / 4.0) < 1e-9)
        }
        // Error contracts for invalid inputs.
        let hc50 = try Self.lens("hc_50_f35")
        do {
            _ = try SignedCoCMath.equivalentAperture(lens: hc50, aperture: 0)
            Issue.record("Aperture 0 should throw invalidAperture")
        } catch let error as SignedCoCMathError {
            #expect(error == .invalidAperture)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        do {
            _ = try SignedCoCMath.signedCoCMM(
                zM: 8.0,
                zFocusM: 0.01,
                equivalentFocalMM: 93.0,
                equivalentAperture: 2.0
            )
            Issue.record("Focus distance shorter than focal length should throw")
        } catch let error as SignedCoCMathError {
            #expect(error == .invalidFocusDistance)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        do {
            _ = try SignedCoCMath.signedCoCMM(
                zM: 0.0,
                zFocusM: 3.0,
                equivalentFocalMM: 93.0,
                equivalentAperture: 2.0
            )
            Issue.record("Zero subject distance should throw")
        } catch let error as SignedCoCMathError {
            #expect(error == .nonPositiveSubjectDistance)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(
            SignedCoCMath.clampedCoCPx(
                depthM: 8.0,
                focusM: 3.0,
                focalMM: 93.0,
                equivalentAperture: 2.0,
                widthPx: 3000.0,
                maxCoCPx: 50.0
            ) == 50.0
        )
    }

    // MARK: - 3. Real Metal PSFBaker

    @Test("Metal PSFBaker bakes 13x8 atlases with strict per-cell RGB energy conservation")
    func psfBakerAtlasEnergyConservation() async throws {
        let baker = try Self.makeBaker()
        await baker.clearCache()
        let profiles = LensProfileLoader.loadAll(from: .main)
        #expect(profiles.count == 6)

        for profile in profiles {
            let pair = try await baker.bakeDualSignAtlases(for: profile)
            #expect(pair.lensID == profile.id)
            #expect(abs(pair.aperture - profile.physicalMinAperture) < 1e-9)
            #expect(abs(pair.apertureFactor - 1.0) < 1e-6)
            #expect(pair.width == 637 && pair.height == 392)
            #expect(pair.frontAtlas.pixelFormat == .rgba16Float)
            #expect(pair.rearAtlas.pixelFormat == .rgba16Float)
            #expect(pair.frontAtlas.width == 637 && pair.frontAtlas.height == 392)
            #expect(pair.rearAtlas.width == 637 && pair.rearAtlas.height == 392)

            var frontRGB = [Float]()
            var rearRGB = [Float]()
            for sign in [PSFSign.front, PSFSign.rear] {
                let atlas = pair.atlas(for: sign)
                let rgba = try #require(PSFBaker.readAtlasRGBA(from: atlas))
                #expect(rgba.count == 637 * 392 * 4)
                var finiteCount = 0
                var finiteAlphaCount = 0
                var minAlpha = Float.greatestFiniteMagnitude
                var maxEnergyError: Float = 0
                // 13 x 8 cells of 49 x 49 texels.
                for row in 0..<8 {
                    for col in 0..<13 {
                        var sums = [Float](repeating: 0, count: 3)
                        let originX = col * 49
                        let originY = row * 49
                        for py in 0..<49 {
                            for px in 0..<49 {
                                let pixel = ((originY + py) * 637 + (originX + px)) * 4
                                let r = rgba[pixel]
                                let g = rgba[pixel + 1]
                                let b = rgba[pixel + 2]
                                let a = rgba[pixel + 3]
                                if r.isFinite && g.isFinite && b.isFinite { finiteCount += 1 }
                                if a.isFinite {
                                    finiteAlphaCount += 1
                                    minAlpha = min(minAlpha, a)
                                }
                                sums[0] += r
                                sums[1] += g
                                sums[2] += b
                            }
                        }
                        for channel in 0..<3 {
                            maxEnergyError = max(maxEnergyError, abs(sums[channel] - 1.0))
                        }
                    }
                }
                #expect(finiteCount == 637 * 392)
                #expect(finiteAlphaCount == 637 * 392)
                #expect(minAlpha > 0)
                #expect(maxEnergyError <= 1.0e-4, "\(profile.id) \(sign.atlasKey) max energy error \(maxEnergyError)")

                // Strict nonnegativity and finite values across RGB texels.
                var rgbValues = [Float]()
                rgbValues.reserveCapacity(637 * 392 * 3)
                var nonFiniteRGB = 0
                var negativeRGB = 0
                var index = 0
                while index < rgba.count {
                    let r = rgba[index]
                    let g = rgba[index + 1]
                    let b = rgba[index + 2]
                    if !r.isFinite || !g.isFinite || !b.isFinite {
                        nonFiniteRGB += 1
                    }
                    if r < -1.0e-6 || g < -1.0e-6 || b < -1.0e-6 {
                        negativeRGB += 1
                    }
                    rgbValues.append(r)
                    rgbValues.append(g)
                    rgbValues.append(b)
                    index += 4
                }
                #expect(nonFiniteRGB == 0)
                #expect(negativeRGB == 0)
                if sign == .front {
                    frontRGB = rgbValues
                } else {
                    rearRGB = rgbValues
                }
            }
            // Front and rear dual-sign atlases must be physically distinct.
            var maxDifference: Float = 0
            for index in frontRGB.indices {
                maxDifference = max(maxDifference, abs(frontRGB[index] - rearRGB[index]))
            }
            #expect(maxDifference > 1.0e-4, "\(profile.id) front/rear atlases are too similar")
        }
        let cachedAfterAtlases = await baker.cachedAtlasCount()
        #expect(cachedAfterAtlases == 6)
    }

    @Test("Metal PSFBaker matches canonical 49x49 RGB PSF radial profiles against golden vectors")
    func psfCanonicalParityAgainstGolden() async throws {
        let golden = try Self.loadGoldenOptical()
        let baker = try Self.makeBaker()
        let profiles = LensProfileLoader.loadAll(from: .main)
        #expect(golden.psfCanonical49.radialBins == 18)

        for profile in profiles {
            let goldenLens = try #require(golden.psfCanonical49.lenses[profile.id])
            for sign in [PSFSign.front, PSFSign.rear] {
                let goldenSign = sign == .front ? goldenLens.front : goldenLens.rear
                for field in Self.canonicalFields {
                    let kernel = try await baker.bakeCanonicalKernel(
                        for: profile,
                        sign: sign,
                        fieldHeight: field.height
                    )
                    #expect(kernel.count == 49 * 49 * 3)
                    #expect(kernel.allSatisfy { $0.isFinite && $0 >= -1.0e-6 })
                    let sums = Self.channelSums(kernel)
                    for channel in 0..<3 {
                        #expect(abs(sums[channel] - 1.0) <= 1.0e-4, "\(profile.id) \(sign.atlasKey) h=\(field.height) sum[\(channel)]=\(sums[channel])")
                    }
                    let entry = try #require(goldenSign.fields[field.key])
                    let goldenBins = entry.radialBinsRgb.flatMap { $0 }
                    let bins = Self.radialBins(kernel, bins: 18)
                    let binsPSNR = Self.psnr(goldenBins, bins)
                    #expect(binsPSNR > 35.0, "\(profile.id) \(sign.atlasKey) h=\(field.height) radial PSNR \(binsPSNR)")
                    let binsCorrelation = Self.correlation(goldenBins, bins)
                    #expect(binsCorrelation > 0.995, "\(profile.id) \(sign.atlasKey) h=\(field.height) correlation \(binsCorrelation)")

                    let moments = Self.kernelMoments(kernel)
                    for channel in 0..<3 {
                        #expect(abs(moments.rms[channel] - entry.rmsRgb[channel]) < 0.01)
                        #expect(abs(moments.centroid[channel][0] - entry.centroidVuRgb[channel][0]) < 0.01)
                        #expect(abs(moments.centroid[channel][1] - entry.centroidVuRgb[channel][1]) < 0.01)
                    }
                    // Not a degenerate blob: peak above mean.
                    let maxValue = kernel.max() ?? 0
                    let meanValue = kernel.reduce(0, +) / Float(kernel.count)
                    #expect(maxValue > 1.2 * meanValue)
                }
            }
        }
    }

    @Test("Metal PSFBaker front/rear LoCA rim sign flips and Q3 43 APO stays low")
    func psfLoCASignFlipAndAPO() async throws {
        let baker = try Self.makeBaker()
        let hc50 = try Self.lens("hc_50_f35")
        let batis = try Self.lens("batis_85_f18")
        let q3 = try Self.lens("leica_q3_43_f2")

        func rmsDelta(_ lens: LensProfile, sign: PSFSign) async throws -> (rms: [Double], delta: Double) {
            let kernel = try await baker.bakeCanonicalKernel(for: lens, sign: sign, fieldHeight: 0.97)
            let moments = Self.kernelMoments(kernel)
            let delta = (moments.rms.max() ?? 0) - (moments.rms.min() ?? 0)
            return (moments.rms, delta)
        }

        for lens in [hc50, batis] {
            let front = try await rmsDelta(lens, sign: .front)
            let rear = try await rmsDelta(lens, sign: .rear)
            // Front bokeh: R/B rim extends beyond G (violet/magenta rim).
            #expect(front.rms[2] > front.rms[1], "\(lens.id) front blue rim must exceed green")
            #expect(front.rms[0] > front.rms[1], "\(lens.id) front red rim must exceed green")
            // Rear bokeh: G rim extends beyond B (green / yellow-green rim).
            #expect(rear.rms[1] > rear.rms[2], "\(lens.id) rear green rim must exceed blue")
        }

        let q3Front = try await rmsDelta(q3, sign: .front)
        let q3Rear = try await rmsDelta(q3, sign: .rear)
        let hc50Front = try await rmsDelta(hc50, sign: .front)
        let hc50Rear = try await rmsDelta(hc50, sign: .rear)
        // Q3 43 is APO: strongly suppressed LoCA delta relative to non-APO HC 50.
        #expect(q3Front.delta < 0.02)
        #expect(q3Rear.delta < 0.02)
        #expect(q3Front.delta < 0.35 * hc50Front.delta)
        #expect(q3Rear.delta < 0.35 * hc50Rear.delta)
    }

    @Test("Metal PSFBaker stops down corner cat's-eye clipping at 4x aperture")
    func psfApertureStopDownReducesClipping() async throws {
        let baker = try Self.makeBaker()
        let cases: [(lensID: String, sign: PSFSign)] = [
            ("hc_50_f35", .front),
            ("hc_50_f35", .rear),
            ("batis_85_f18", .rear),
            ("leica_q_28_f17", .front),
            ("hc_150_f32", .front)
        ]
        for item in cases {
            let profile = try Self.lens(item.lensID)
            let openKernel = try await baker.bakeCanonicalKernel(
                for: profile,
                sign: item.sign,
                fieldHeight: 0.97
            )
            let stoppedKernel = try await baker.bakeCanonicalKernel(
                for: profile,
                sign: item.sign,
                fieldHeight: 0.97,
                aperture: profile.physicalMinAperture * 4.0
            )
            let openMoments = Self.kernelMoments(openKernel)
            let stoppedMoments = Self.kernelMoments(stoppedKernel)
            let openShift = hypot(openMoments.centroid[1][0], openMoments.centroid[1][1])
            let stoppedShift = hypot(stoppedMoments.centroid[1][0], stoppedMoments.centroid[1][1])
            #expect(openShift > 0.05, "\(item.lensID) \(item.sign.atlasKey) open centroid shift \(openShift)")
            #expect(
                stoppedShift < 0.55 * openShift,
                "\(item.lensID) \(item.sign.atlasKey) stop4 shift \(stoppedShift) vs open \(openShift)"
            )
            // Both open and stopped-down kernels retain strict energy conservation.
            for kernel in [openKernel, stoppedKernel] {
                let sums = Self.channelSums(kernel)
                for channel in 0..<3 {
                    #expect(abs(sums[channel] - 1.0) <= 1.0e-4)
                }
            }
        }
    }

    @Test("PSFBaker caches atlases by (lens.id, quantized aperture)")
    func psfBakerCacheKeyedByLensAndAperture() async throws {
        let baker = try Self.makeBaker()
        await baker.clearCache()
        let hc50 = try Self.lens("hc_50_f35")
        #expect(
            PSFBaker.cacheKey(lens: hc50)
                == PSFBaker.cacheKey(lens: hc50, aperture: hc50.physicalMinAperture)
        )
        #expect(
            PSFBaker.cacheKey(lens: hc50, aperture: hc50.physicalMinAperture)
                != PSFBaker.cacheKey(lens: hc50, aperture: hc50.physicalMinAperture * 2.0)
        )

        let first = try await baker.bakeDualSignAtlases(for: hc50)
        let countAfterFirst = await baker.cachedAtlasCount()
        #expect(countAfterFirst == 1)
        let second = try await baker.bakeDualSignAtlases(for: hc50, aperture: hc50.physicalMinAperture)
        let countAfterSecond = await baker.cachedAtlasCount()
        #expect(countAfterSecond == 1)
        #expect(first.width == second.width && first.height == second.height)

        _ = try await baker.bakeDualSignAtlases(for: hc50, aperture: hc50.physicalMinAperture * 2.0)
        let countAfterStopped = await baker.cachedAtlasCount()
        #expect(countAfterStopped == 2)
        _ = try await baker.bakeDualSignAtlases(for: hc50, aperture: hc50.physicalMinAperture * 2.0 + 1e-5)
        let countAfterQuantized = await baker.cachedAtlasCount()
        #expect(countAfterQuantized == 2) // quantized to 1/1000 stop

        // Focus/film changes do not affect the cache key; aperture does.
        let q28 = try Self.lens("leica_q_28_f17")
        _ = try await baker.bakeDualSignAtlases(for: q28)
        let countAfterOtherLens = await baker.cachedAtlasCount()
        #expect(countAfterOtherLens == 3)
        await baker.clearCache()
        let countAfterClear = await baker.cachedAtlasCount()
        #expect(countAfterClear == 0)
    }

    // MARK: - 4. Real Metal CoCAndTileEngine

    @Test("Metal CoCAndTileEngine snaps depth to luma edges, reads 5x5 focus median and signs CoC")
    func cocEngineStepEdgeAndSignedCoC() async throws {
        let engine = try Self.requireCoCEngine()
        let lens = try Self.lens("hc_150_f32")
        let width = 64
        let height = 48
        let tapX = 20
        let tapY = 24
        var depth = [Float](repeating: 0, count: width * height)
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                var z: Float = x < 32 ? 1.5 : 6.0
                var luma: Float = x < 32 ? 0.8 : 0.05
                let isNearPatch = x >= 2 && x < 12 && y >= 2 && y < 14
                if isNearPatch {
                    z = 0.5
                    luma = 0.25
                }
                let inTapWindow = abs(x - tapX) <= 3 && abs(y - tapY) <= 3
                let nearDepthEdge = abs(x - 32) <= 2
                if !isNearPatch && !inTapWindow && !nearDepthEdge && y > 16 {
                    let noise: Float = ((x + y) % 2 == 0) ? 0.11 : -0.11
                    z += (x < 32) ? noise : noise * 2.0
                }
                depth[index] = z
                rgb[index * 3] = luma
                rgb[index * 3 + 1] = luma
                rgb[index * 3 + 2] = luma
            }
        }
        let request = CoCRequest(lens: lens, focusTapX: tapX, focusTapY: tapY)
        let result = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: request
        )

        // --- Stage 6 median 5x5 focus readout ----------------------------------
        #expect(result.width == 64 && result.height == 48)
        #expect(result.tileSize == 16 && result.tileCols == 4 && result.tileRows == 3)
        #expect(!result.usedManualFocus)
        #expect(result.focusSampleCount == 25)
        #expect(abs(result.focusDistanceMeters - 1.5) < 1e-4)
        let cpuMedian = try #require(
            FocusPlaneReference.medianFocusDistance(
                depthMeters: depth,
                width: width,
                height: height,
                x: tapX,
                y: tapY,
                radius: 2
            )
        )
        #expect(abs(result.focusDistanceMeters - cpuMedian) < 1e-4)
        #expect(abs(result.equivalentFocalLengthMM - lens.equivalentFocalLength35mm) < 1e-9)
        #expect(abs(result.equivalentAperture - lens.equivalentMinAperture) < 1e-9)

        // --- Stage 8 bilateral edge snap + smoothing ---------------------------
        let refined = result.inverseDepthValues()
        #expect(refined.count == width * height)
        #expect(refined.allSatisfy { $0.isFinite && $0 > 0 })
        var rawInverse = [Float](repeating: 0, count: width * height)
        for index in depth.indices {
            rawInverse[index] = 1.0 / max(depth[index], 1e-3)
        }
        let leftIndices = (18..<44).flatMap { y in (24..<29).map { x in y * width + x } }
        let rightIndices = (18..<44).flatMap { y in (38..<45).map { x in y * width + x } }
        let rawLeftStd = Self.standardDeviation(leftIndices.map { Double(rawInverse[$0]) })
        let refinedLeftStd = Self.standardDeviation(leftIndices.map { Double(refined[$0]) })
        let rawRightStd = Self.standardDeviation(rightIndices.map { Double(rawInverse[$0]) })
        let refinedRightStd = Self.standardDeviation(rightIndices.map { Double(refined[$0]) })
        #expect(refinedLeftStd < rawLeftStd * 0.5, "left flat region not denoised \(refinedLeftStd) vs \(rawLeftStd)")
        #expect(refinedRightStd < rawRightStd * 0.6, "right flat region not denoised \(refinedRightStd) vs \(rawRightStd)")
        let leftMean = leftIndices.map { Double(refined[$0]) }.reduce(0, +) / Double(leftIndices.count)
        let rightMean = rightIndices.map { Double(refined[$0]) }.reduce(0, +) / Double(rightIndices.count)
        #expect(abs(leftMean - 1.0 / 1.5) < 0.02)
        #expect(abs(rightMean - 1.0 / 6.0) < 0.01)
        // Luma-aligned depth discontinuity survives bilaterally.
        let leftEdge = Double(refined[tapY * width + 31])
        let rightEdge = Double(refined[tapY * width + 32])
        #expect(abs((leftEdge - rightEdge) - 0.5) < 0.08, "depth silhouette blurred: \(leftEdge) - \(rightEdge)")

        // --- Stage 8 signed CoC sign convention + kernel formula ----------------
        let coc = try #require(CoCAndTileEngine.readR32Float(from: result.cocPxTexture))
        #expect(coc.count == width * height)
        let nearPatchCoc = coc[7 * width + 6]
        let leftCoc = coc[tapY * width + 26]
        let rightCoc = coc[tapY * width + 40]
        #expect(nearPatchCoc < -1.0, "foreground CoC must be negative: \(nearPatchCoc)")
        #expect(rightCoc > 1.0, "background CoC must be positive: \(rightCoc)")
        #expect(abs(leftCoc) < 0.5, "in-focus left region CoC near zero: \(leftCoc)")
        for y in 18..<44 {
            for x in 38..<45 {
                #expect(coc[y * width + x] > 0)
            }
        }
        for y in 4..<12 {
            for x in 4..<10 {
                #expect(coc[y * width + x] < 0)
            }
        }
        for (x, y) in [(6, 7), (40, 24), (26, 24), (32, 24)] {
            let index = y * width + x
            let depthValue = 1.0 / Double(refined[index])
            // Stage 9B-Fix-3: the Stage 8 kernel applies the focus-plane deadzone and soft-knee
            // hyperbolic-tangent compression (`softMaxCoCPx` is the tanh asymptote, not a clamp).
            let linear = try SignedCoCMath.signedCoCPx(
                zM: depthValue,
                zFocusM: result.focusDistanceMeters,
                lens: lens,
                widthPx: Double(width),
                aperture: request.aperture
            )
            let expected = CoCAndTileEngine.softKneeCoCPx(
                linearPx: linear,
                softMaxPx: result.maxCoCPx,
                deadzonePx: CoCAndTileEngine.focusDeadzonePx(shortEdge: Double(min(width, height)))
            )
            #expect(abs(Double(coc[index]) - expected) < 0.05, "CoC mismatch at (\(x),\(y)): \(coc[index]) vs \(expected)")
        }
    }

    @Test("Metal CoCAndTileEngine honors manual focus and focal length overrides")
    func cocEngineManualOverrides() async throws {
        let engine = try Self.requireCoCEngine()
        let lens = try Self.lens("hc_80_f28")
        let width = 32
        let height = 24
        let depth = [Float](repeating: 6.0, count: width * height)
        let rgb = [Float](repeating: 0.5, count: width * height * 3)
        let request = CoCRequest(
            lens: lens,
            focusTapX: 0,
            focusTapY: 0,
            manualFocusDistanceMeters: 3.0,
            manualFocalLengthMM: 50.0,
            maxCoCPx: 64.0
        )
        let result = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: request
        )
        #expect(result.usedManualFocus)
        #expect(result.focusSampleCount == 0)
        #expect(abs(result.focusDistanceMeters - 3.0) < 1e-9)
        #expect(abs(result.equivalentFocalLengthMM - 50.0) < 1e-9)
        #expect(abs(result.equivalentAperture - lens.equivalentMinAperture) < 1e-9)
        let coc = try #require(CoCAndTileEngine.readR32Float(from: result.cocPxTexture))
        let centerIndex = (height / 2) * width + (width / 2)
        let linear = try SignedCoCMath.signedCoCMM(
            zM: 6.0,
            zFocusM: 3.0,
            equivalentFocalMM: 50.0,
            equivalentAperture: result.equivalentAperture
        ) * Double(width) / 36.0
        let expected = CoCAndTileEngine.softKneeCoCPx(
            linearPx: linear,
            softMaxPx: 64.0,
            deadzonePx: CoCAndTileEngine.focusDeadzonePx(shortEdge: Double(min(width, height)))
        )
        #expect(coc[centerIndex] > 0)
        #expect(abs(Double(coc[centerIndex]) - expected) < 0.02)

        // Invalid manual focus (<= focal length) throws cleanly.
        let badRequest = CoCRequest(
            lens: lens,
            manualFocusDistanceMeters: 0.005
        )
        do {
            _ = try await engine.process(
                rgbLinear: rgb,
                depthMeters: depth,
                width: width,
                height: height,
                request: badRequest
            )
            Issue.record("Expected invalidFocusDistance error")
        } catch let error as CoCAndTileError {
            #expect(error == .invalidFocusDistance)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Metal Stage 9 tile bounds dilate wide CoC by ceil(maxRadius/16) and skip sharp tiles")
    func cocTileBoundsDilation() async throws {
        let engine = try Self.requireCoCEngine()
        let lens = try Self.lens("hc_150_f32")
        let width = 160
        let height = 96
        let tileSize = 16
        var depth = [Float](repeating: 3.0, count: width * height)
        var rgb = [Float](repeating: 0.5, count: width * height * 3)
        // 16x16 ultra-near patch (0.03 m) centered across tiles (row 1-2, col 1-2).
        for y in 24..<40 {
            for x in 24..<40 {
                let index = y * width + x
                depth[index] = 0.03
                rgb[index * 3] = 0.9
                rgb[index * 3 + 1] = 0.9
                rgb[index * 3 + 2] = 0.9
            }
        }
        let request = CoCRequest(
            lens: lens,
            focusTapX: 80,
            focusTapY: 48,
            manualFocusDistanceMeters: 3.0,
            maxCoCPx: 48.0,
            tileSize: tileSize
        )
        let result = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: request
        )
        #expect(result.tileCols == 10 && result.tileRows == 6)
        #expect(result.rawTileBounds.count == 60)
        #expect(result.dilatedTileBounds.count == 60)
        #expect(result.usedManualFocus)

        // Source tile (row 1, col 1) contains near-patch interior -> clamped -48 px CoC -> 24 px radius.
        let sourceTile = result.rawTileBounds[1 * 10 + 1]
        #expect(abs(sourceTile.maxFgRadius - 24.0) < 0.5, "raw source fg radius \(sourceTile.maxFgRadius)")
        #expect(sourceTile.minCoC <= -47.5, "raw source minCoC \(sourceTile.minCoC)")
        #expect(sourceTile.maxBgRadius < 0.5)

        // Background tiles focused at 3.0 m have zero CoC and zero radius.
        let sharpTileIndex = 5 * 10 + 8
        #expect(abs(result.rawTileBounds[sharpTileIndex].maxBgRadius) < 0.01)
        #expect(abs(result.rawTileBounds[sharpTileIndex].maxFgRadius) < 0.01)
        #expect(abs(result.dilatedTileBounds[sharpTileIndex].maxBgRadius) < 0.01)
        #expect(abs(result.dilatedTileBounds[sharpTileIndex].maxFgRadius) < 0.01)

        // Dilation radius = ceil(24 / 16) = 2 tiles.
        // Tile (row 1, col 4) is distance 2 from source col 2 -> receives 24 px radius.
        let distanceTwo = result.dilatedTileBounds[1 * 10 + 4]
        #expect(distanceTwo.maxFgRadius > 23.5, "distance-2 tile fg radius \(distanceTwo.maxFgRadius)")
        #expect(distanceTwo.minCoC <= -47.0, "distance-2 tile minCoC \(distanceTwo.minCoC)")
        // Tile (row 3, col 1) is distance 2 from source row 1 -> receives 24 px radius.
        let distanceTwoVertical = result.dilatedTileBounds[3 * 10 + 1]
        #expect(distanceTwoVertical.maxFgRadius > 23.5)
        // Tile (row 1, col 5) is distance 3 from source col 2 -> stays sharp (skips gather).
        let distanceThree = result.dilatedTileBounds[1 * 10 + 5]
        #expect(distanceThree.maxFgRadius < 0.5, "distance-3 tile unexpectedly dilated: \(distanceThree.maxFgRadius)")
        #expect(abs(distanceThree.minCoC) < 0.5)
    }
}
