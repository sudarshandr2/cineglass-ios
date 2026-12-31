import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 11B Cinema Lens Pack V2 verification:
/// 1. Catalog integrity (4 new lenses, 30-lens catalog, neutral defaults on all existing 26).
/// 2. Real-Metal anamorphic oval bokeh (vertical/horizontal extent ratio > 1.45, energy = 1.0).
/// 3. Real-Metal two-circle cat's-eye clipping + stop-down cleanup (f/2.0 vs f/8.0).
/// 4. Real-Metal tangential swirl orientation on Petzval 85 (tangential corner, sharp center).
/// 5. HDR-gated anamorphic horizontal streak (0 change spherical / diffuse; tinted streak on HDR).
@Suite("Stage 11B Cinema Lens Pack V2")
struct Stage11BCinemaLensPackTests {
    // MARK: - Helpers

    private static let cinemaIDs: Set<String> = [
        "panavision_c_40_t2",
        "cooke_ana_50_t23",
        "helios_44_2_58_f2",
        "petzval_85_f17"
    ]

    private struct SpotMoments {
        let weight: Double
        let varX: Double
        let varY: Double
        let covXY: Double
    }

    private static func makeOpticalPipeline() throws -> OpticalPipeline {
        do {
            return try OpticalPipeline(depthEstimator: NativeDepthFallback())
        } catch OpticalPipelineError.metalUnavailable {
            throw CocoaError(.featureUnsupported)
        } catch OpticalPipelineError.libraryUnavailable {
            throw CocoaError(.featureUnsupported)
        }
    }

    private static func lens(_ id: String, in catalog: [LensProfile]) throws -> LensProfile {
        try #require(catalog.first { $0.id == id }, "missing lens \(id)")
    }

    private static func luma(_ rgb: [Float], x: Int, y: Int, width: Int) -> Double {
        let base = (y * width + x) * 3
        return 0.2126 * Double(rgb[base]) + 0.7152 * Double(rgb[base + 1]) + 0.0722 * Double(rgb[base + 2])
    }

    private static func spotMoments(
        rgb: [Float],
        width: Int,
        height: Int,
        cx: Int,
        cy: Int,
        half: Int,
        baseline: Double = 0.02
    ) -> SpotMoments {
        var total = 0.0
        var sumX = 0.0
        var sumY = 0.0
        var sumXX = 0.0
        var sumYY = 0.0
        var sumXY = 0.0
        for y in (cy - half)...(cy + half) where y >= 0 && y < height {
            for x in (cx - half)...(cx + half) where x >= 0 && x < width {
                let weight = max(luma(rgb, x: x, y: y, width: width) - baseline, 0.0)
                let dx = Double(x - cx)
                let dy = Double(y - cy)
                total += weight
                sumX += weight * dx
                sumY += weight * dy
                sumXX += weight * dx * dx
                sumYY += weight * dy * dy
                sumXY += weight * dx * dy
            }
        }
        guard total > 1e-12 else {
            return SpotMoments(weight: 0, varX: 0, varY: 0, covXY: 0)
        }
        let mx = sumX / total
        let my = sumY / total
        return SpotMoments(
            weight: total,
            varX: max(sumXX / total - mx * mx, 0),
            varY: max(sumYY / total - my * my, 0),
            covXY: sumXY / total - mx * my
        )
    }

    private static func directionalVariance(_ moments: SpotMoments, tx: Double, ty: Double) -> Double {
        tx * tx * moments.varX + 2.0 * tx * ty * moments.covXY + ty * ty * moments.varY
    }

    private static func makeBokehScene(
        width: Int,
        height: Int,
        points: [(x: Int, y: Int, peak: Double)]
    ) -> [Float] {
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            rgb[index * 3] = 0.001
            rgb[index * 3 + 1] = 0.001
            rgb[index * 3 + 2] = 0.001
        }
        for point in points {
            for y in 0..<height {
                for x in 0..<width {
                    let dx = Double(x - point.x)
                    let dy = Double(y - point.y)
                    let weight = exp(-(dx * dx + dy * dy) / (2.0 * 1.4 * 1.4))
                    let value = Float(point.peak * weight)
                    let base = (y * width + x) * 3
                    rgb[base] += value
                    rgb[base + 1] += value
                    rgb[base + 2] += value
                }
            }
        }
        return rgb
    }

    private static func bokehOutput(
        pipeline: OpticalPipeline,
        rgb: [Float],
        coc: Float,
        width: Int,
        height: Int,
        lens: LensProfile,
        aperture: Double? = nil
    ) async throws -> [Float] {
        let result = try await pipeline.debugBackgroundBokeh(
            rgb: rgb,
            cocPx: [Float](repeating: coc, count: width * height),
            width: width,
            height: height,
            lens: lens,
            aperture: aperture,
            samples: 64,
            rlIterations: 2
        )
        return result.output
    }

    // MARK: - 1. Catalog integrity & schema defaults

    @Test("Catalog adds 4 cinema lenses; all existing 26 keep strictly neutral Stage 11B defaults")
    func catalogIntegrityAndNeutralDefaults() throws {
        let legacy = LensProfileLoader.loadAll(from: .main)
        let patent = LensProfileLoader.loadPatentProfiles(from: .main)
        let cinema = LensProfileLoader.loadCinemaPackProfiles(from: .main)
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        #expect(legacy.count == 6)
        #expect(patent.count == 20)
        #expect(cinema.count == 4)
        #expect(catalog.count == 30)
        #expect(Set(cinema.map(\.id)) == Self.cinemaIDs)
        #expect(Set(catalog.map(\.id)).count == 30)
        #expect(!catalog.contains { CameraNoneSelection.isNone($0.id) })

        // Deterministic sorting by 35mm-equivalent focal length.
        let sorted = LensProfileLoader.sorted(Array(catalog.reversed()))
        #expect(sorted.map(\.id) == catalog.map(\.id))

        // Existing 26 spherical lenses keep strictly neutral new fields (bit-identical math).
        for lens in legacy + patent {
            #expect(lens.anamorphicSqueeze == 1.0, "\(lens.id) squeeze \(lens.anamorphicSqueeze)")
            #expect(lens.catsEyeStrength == 0.0)
            #expect(lens.tangentialSwirl == 0.0)
            #expect(lens.anamorphicStreakStrength == 0.0)
            #expect(lens.resolvedAnamorphicSqueeze == 1.0)
            #expect(lens.resolvedCatsEyeStrength == 0.0)
            #expect(lens.resolvedTangentialSwirl == 0.0)
            #expect(lens.resolvedAnamorphicStreakStrength == 0.0)
            #expect(lens.anamorphicStreakTint == SIMD3<Float>(0.35, 0.72, 1.0))
        }

        let panavision = try Self.lens("panavision_c_40_t2", in: catalog)
        #expect(panavision.physicalFocalLengthMM == 40)
        #expect(panavision.physicalMinAperture == 2.0)
        #expect(panavision.resolvedAnamorphicSqueeze == 2.0)
        #expect(panavision.resolvedCatsEyeStrength > 0 && panavision.resolvedCatsEyeStrength <= 1)
        #expect(panavision.resolvedTangentialSwirl == 0)
        #expect(panavision.resolvedAnamorphicStreakStrength > 0.2)
        #expect(panavision.resolvedAnamorphicStreakTint.z > panavision.resolvedAnamorphicStreakTint.y)
        #expect(panavision.resolvedAnamorphicStreakTint.y > panavision.resolvedAnamorphicStreakTint.x)

        let cooke = try Self.lens("cooke_ana_50_t23", in: catalog)
        #expect(cooke.physicalFocalLengthMM == 50)
        #expect(cooke.physicalMinAperture == 2.3)
        #expect(abs(cooke.resolvedAnamorphicSqueeze - 1.8) < 1e-5)
        #expect(cooke.resolvedCatsEyeStrength > 0 && cooke.resolvedCatsEyeStrength <= 1)
        #expect(cooke.resolvedAnamorphicStreakStrength > 0.1)
        #expect(cooke.resolvedAnamorphicStreakTint.x > cooke.resolvedAnamorphicStreakTint.z)

        let helios = try Self.lens("helios_44_2_58_f2", in: catalog)
        #expect(helios.physicalFocalLengthMM == 58)
        #expect(helios.physicalMinAperture == 2.0)
        #expect(helios.bladeCount == 8)
        #expect(helios.resolvedAnamorphicSqueeze == 1.0)
        #expect(helios.resolvedTangentialSwirl > 0.5)
        #expect(helios.resolvedCatsEyeStrength > 0.5)
        #expect(helios.resolvedAnamorphicStreakStrength == 0.0)

        let petzval = try Self.lens("petzval_85_f17", in: catalog)
        #expect(petzval.physicalFocalLengthMM == 85)
        #expect(petzval.physicalMinAperture == 1.7)
        #expect(petzval.resolvedAnamorphicSqueeze == 1.0)
        #expect(petzval.resolvedTangentialSwirl > 0.8)
        #expect(petzval.resolvedCatsEyeStrength > 0.7)
        #expect(petzval.resolvedAnamorphicStreakStrength == 0.0)

        // Codable round-trip preserves the new cinema-lens fields.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for lens in cinema {
            let decoded = try decoder.decode(LensProfile.self, from: try encoder.encode(lens))
            #expect(decoded == lens)
        }

        // Concise Rams card metadata + barrel style entries.
        #expect(LensBarrelStyle.cinemaCardPrimaryLabel(for: panavision) == "40mm")
        #expect(LensBarrelStyle.cinemaCardSubtitle(for: panavision) == "T2.0 · 2× ANA")
        #expect(LensBarrelStyle.cinemaCardPrimaryLabel(for: cooke) == "50mm")
        #expect(LensBarrelStyle.cinemaCardSubtitle(for: cooke) == "T2.3 · 1.8× ANA")
        #expect(LensBarrelStyle.cinemaCardPrimaryLabel(for: helios) == "58mm")
        #expect(LensBarrelStyle.cinemaCardSubtitle(for: helios) == "f/2 · SWIRL")
        #expect(LensBarrelStyle.cinemaCardPrimaryLabel(for: petzval) == "85mm")
        #expect(LensBarrelStyle.cinemaCardSubtitle(for: petzval) == "f/1.7 · PETZVAL")
        for lens in cinema {
            #expect(LensBarrelStyle.entry(forID: lens.id) != nil)
        }
        let hc50 = try Self.lens("hc_50_f35", in: catalog)
        #expect(LensBarrelStyle.cinemaCardSubtitle(for: hc50) == nil)
    }

    @Test("Selecting an anamorphic lens preserves the user's chosen aspect ratio including 2.39:1")
    @MainActor
    func anamorphicSelectionPreservesAspect() throws {
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let state = DarkroomState(lensCatalog: catalog, coordinator: nil)
        let panavision = try Self.lens("panavision_c_40_t2", in: catalog)
        state.selectedAspectRatio = .ratio239
        state.selectLens(panavision)
        #expect(state.selectedLensId == panavision.id)
        #expect(state.selectedAspectRatio == .ratio239)
        #expect(abs((state.selectedAspectRatio.landscapeRatio ?? 0) - 2.39) < 1e-9)
        state.selectLensNone()
        #expect(CameraNoneSelection.isNone(state.selectedLensId))
        #expect(state.selectedLens == nil)
    }

    // MARK: - 2. Real-Metal anamorphic PSF / bokeh

    @Test("Real-Metal Panavision anamorphic bokeh is a tall vertical oval with energy conserved")
    func anamorphicOvalBokehAndEnergy() async throws {
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let panavision = try Self.lens("panavision_c_40_t2", in: catalog)
        let spherical = try Self.lens("hc_50_f35", in: catalog)

        // Atlas energy conservation: every cell/channel sums to 1.0 ± 1e-4.
        let baker = try PSFBaker()
        let pair = try await baker.bakeDualSignAtlases(for: panavision, aperture: nil)
        let rgba = try #require(PSFBaker.readAtlasRGBA(from: pair.rearAtlas))
        let cell = PSFAtlasLayout.cellSize
        var maxEnergyError: Float = 0
        for row in 0..<PSFAtlasLayout.rows {
            for col in 0..<PSFAtlasLayout.cols {
                var sums = [Float](repeating: 0, count: 3)
                for py in 0..<cell {
                    for px in 0..<cell {
                        let offset = ((row * cell + py) * pair.width + (col * cell + px)) * 4
                        sums[0] += rgba[offset]
                        sums[1] += rgba[offset + 1]
                        sums[2] += rgba[offset + 2]
                    }
                }
                for channel in 0..<3 {
                    maxEnergyError = max(maxEnergyError, abs(sums[channel] - 1.0))
                }
            }
        }
        #expect(maxEnergyError <= 1.0e-4, "Panavision atlas energy error \(maxEnergyError)")

        // Point-light bokeh: vertical extent / horizontal extent > 1.45 vs spherical 0.90...1.10.
        let pipeline = try Self.makeOpticalPipeline()
        let width = 160
        let height = 160
        let scene = Self.makeBokehScene(width: width, height: height, points: [(x: 80, y: 80, peak: 30.0)])
        let anamorphicOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: scene, coc: 40.0, width: width, height: height, lens: panavision
        )
        let sphericalOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: scene, coc: 40.0, width: width, height: height, lens: spherical
        )
        #expect(anamorphicOutput.allSatisfy { $0.isFinite && $0 >= 0 })
        let anamorphicMoments = Self.spotMoments(rgb: anamorphicOutput, width: width, height: height, cx: 80, cy: 80, half: 24)
        let sphericalMoments = Self.spotMoments(rgb: sphericalOutput, width: width, height: height, cx: 80, cy: 80, half: 24)
        let anamorphicRatio = (anamorphicMoments.varY / max(anamorphicMoments.varX, 1e-9)).squareRoot()
        let sphericalRatio = (sphericalMoments.varY / max(sphericalMoments.varX, 1e-9)).squareRoot()
        #expect(anamorphicRatio > 1.45, "Panavision vertical/horizontal extent ratio \(anamorphicRatio)")
        #expect(sphericalRatio > 0.90 && sphericalRatio < 1.10, "spherical bokeh ratio \(sphericalRatio)")
        #expect(anamorphicMoments.weight > 0 && sphericalMoments.weight > 0)
    }

    // MARK: - 3. Real-Metal cat's-eye & stop-down

    @Test("Real-Metal Helios cat's-eye clips corners wide open and cleans up by f/8")
    func catsEyeAndStopDown() async throws {
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let helios = try Self.lens("helios_44_2_58_f2", in: catalog)
        let pipeline = try Self.makeOpticalPipeline()
        let width = 160
        let height = 160
        let centerPoint = (x: 80, y: 80)
        let cornerPoint = (x: 132, y: 32)

        let cornerScene = Self.makeBokehScene(width: width, height: height, points: [(x: cornerPoint.x, y: cornerPoint.y, peak: 30.0)])
        let openOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: cornerScene, coc: 40.0, width: width, height: height, lens: helios, aperture: 2.0
        )
        let stoppedOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: cornerScene, coc: 40.0, width: width, height: height, lens: helios, aperture: 8.0
        )
        let centerScene = Self.makeBokehScene(width: width, height: height, points: [(x: centerPoint.x, y: centerPoint.y, peak: 30.0)])
        let centerOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: centerScene, coc: 40.0, width: width, height: height, lens: helios, aperture: 2.0
        )

        // Radial / tangential unit vectors at the corner relative to the optical center.
        let rx = Double(cornerPoint.x - centerPoint.x)
        let ry = Double(cornerPoint.y - centerPoint.y)
        let rho = max((rx * rx + ry * ry).squareRoot(), 1e-9)
        let ex = rx / rho
        let ey = ry / rho
        let tx = -ey
        let ty = ex

        func elongation(_ rgb: [Float], cx: Int, cy: Int) -> Double {
            let moments = Self.spotMoments(rgb: rgb, width: width, height: height, cx: cx, cy: cy, half: 24)
            let tangential = Self.directionalVariance(moments, tx: tx, ty: ty)
            let radial = Self.directionalVariance(moments, tx: ex, ty: ey)
            return (tangential / max(radial, 1e-9)).squareRoot()
        }

        let openElongation = elongation(openOutput, cx: cornerPoint.x, cy: cornerPoint.y)
        let stoppedElongation = elongation(stoppedOutput, cx: cornerPoint.x, cy: cornerPoint.y)
        let centerMoments = Self.spotMoments(rgb: centerOutput, width: width, height: height, cx: centerPoint.x, cy: centerPoint.y, half: 24)
        let centerRatio = (centerMoments.varY / max(centerMoments.varX, 1e-9)).squareRoot()

        #expect(openElongation > 1.15, "Helios wide-open corner not cat's-eye/tangential: \(openElongation)")
        #expect(
            abs(stoppedElongation - 1.0) < abs(openElongation - 1.0) * 0.6,
            "Helios f/8 did not clean up cat's-eye: open \(openElongation), f/8 \(stoppedElongation)"
        )
        #expect(centerRatio > 0.85 && centerRatio < 1.18, "Helios center clipped: ratio \(centerRatio)")
    }

    // MARK: - 4. Real-Metal tangential swirl

    @Test("Real-Metal Petzval corner bokeh aligns tangentially while the center stays circular/sharp")
    func tangentialSwirlOrientation() async throws {
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let petzval = try Self.lens("petzval_85_f17", in: catalog)
        let pipeline = try Self.makeOpticalPipeline()
        let width = 160
        let height = 160
        let centerPoint = (x: 80, y: 80)
        let cornerPoint = (x: 132, y: 32)

        let cornerScene = Self.makeBokehScene(width: width, height: height, points: [(x: cornerPoint.x, y: cornerPoint.y, peak: 30.0)])
        let cornerOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: cornerScene, coc: 40.0, width: width, height: height, lens: petzval
        )
        let centerScene = Self.makeBokehScene(width: width, height: height, points: [(x: centerPoint.x, y: centerPoint.y, peak: 30.0)])
        let centerOutput = try await Self.bokehOutput(
            pipeline: pipeline, rgb: centerScene, coc: 40.0, width: width, height: height, lens: petzval
        )

        let rx = Double(cornerPoint.x - centerPoint.x)
        let ry = Double(cornerPoint.y - centerPoint.y)
        let rho = max((rx * rx + ry * ry).squareRoot(), 1e-9)
        let ex = rx / rho
        let ey = ry / rho
        let tx = -ey
        let ty = ex
        let cornerMoments = Self.spotMoments(rgb: cornerOutput, width: width, height: height, cx: cornerPoint.x, cy: cornerPoint.y, half: 24)
        let varT = Self.directionalVariance(cornerMoments, tx: tx, ty: ty)
        let varR = Self.directionalVariance(cornerMoments, tx: ex, ty: ey)
        #expect((varT / max(varR, 1e-9)).squareRoot() > 1.2, "Petzval corner not tangential: \(varT / max(varR, 1e-9))")

        // Major covariance eigenvector should align with the tangential direction (perpendicular to radial).
        let trace = cornerMoments.varX + cornerMoments.varY
        let diff = cornerMoments.varX - cornerMoments.varY
        let disc = (diff * diff + 4.0 * cornerMoments.covXY * cornerMoments.covXY).squareRoot()
        let lambdaMax = 0.5 * (trace + disc)
        var majorX = cornerMoments.covXY
        var majorY = lambdaMax - cornerMoments.varX
        if abs(majorX) + abs(majorY) < 1e-9 {
            majorX = 1
            majorY = 0
        }
        let majorLength = max((majorX * majorX + majorY * majorY).squareRoot(), 1e-9)
        let alignment = abs((majorX / majorLength) * tx + (majorY / majorLength) * ty)
        #expect(alignment > 0.72, "Petzval corner major axis not tangential: alignment \(alignment)")

        // Central subject stays circular (swirl ramp starts outside the sweet spot).
        let centerMoments = Self.spotMoments(rgb: centerOutput, width: width, height: height, cx: centerPoint.x, cy: centerPoint.y, half: 24)
        let centerRatio = (centerMoments.varY / max(centerMoments.varX, 1e-9)).squareRoot()
        #expect(centerRatio > 0.85 && centerRatio < 1.18, "Petzval center swirl leaked: ratio \(centerRatio)")
    }

    // MARK: - 5. HDR-gated anamorphic streak

    @Test("Anamorphic streak is strictly bypassed for spherical/diffuse scenes and horizontal/tinted on HDR")
    func anamorphicStreakGatingAndTint() async throws {
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let panavision = try Self.lens("panavision_c_40_t2", in: catalog)
        let spherical = try Self.lens("hc_50_f35", in: catalog)
        let pipeline = try Self.makeOpticalPipeline()
        let width = 256
        let height = 64

        var noStreakPanavision = panavision
        noStreakPanavision.anamorphicStreakStrength = 0
        var forcedSpherical = spherical
        forcedSpherical.anamorphicStreakStrength = 1.0
        forcedSpherical.anamorphicStreakTint = SIMD3<Float>(1, 0, 0)

        // Diffuse scene (< 1.0 linear): zero change from the anamorphic streak pass.
        var diffuse = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height * 3) {
            diffuse[index] = 0.45
        }
        let diffuseActive = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: panavision, applyGlare: true, applyDistortion: false
        )
        let diffuseDisabled = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: noStreakPanavision, applyGlare: true, applyDistortion: false
        )
        let diffuseMaxDiff = zip(diffuseActive, diffuseDisabled).map { abs($0.0 - $0.1) }.max() ?? 0
        #expect(diffuseMaxDiff < 1.0e-6, "diffuse scene streak leaked: \(diffuseMaxDiff)")

        // Spherical lens ignores streak fields entirely (strictly 0.0 change).
        let sphericalBase = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: spherical, applyGlare: true, applyDistortion: false
        )
        let sphericalForced = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: forcedSpherical, applyGlare: true, applyDistortion: false
        )
        let sphericalMaxDiff = zip(sphericalBase, sphericalForced).map { abs($0.0 - $0.1) }.max() ?? 0
        #expect(sphericalMaxDiff < 1.0e-6, "spherical lens changed by streak fields: \(sphericalMaxDiff)")

        // Explicit strict bypass: applyGlare == false and strength <= 0.001 both skip the streak pass.
        let glareOffActive = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: panavision, applyGlare: false, applyDistortion: false
        )
        let glareOffDisabled = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: noStreakPanavision, applyGlare: false, applyDistortion: false
        )
        let glareOffMaxDiff = zip(glareOffActive, glareOffDisabled).map { abs($0.0 - $0.1) }.max() ?? 0
        #expect(glareOffMaxDiff < 1.0e-6, "applyGlare=false did not bypass streak: \(glareOffMaxDiff)")
        var tinyStreak = panavision
        tinyStreak.anamorphicStreakStrength = 0.0005
        let tinyActive = try await pipeline.debugFinishing(
            rgb: diffuse, width: width, height: height, lens: tinyStreak, applyGlare: true, applyDistortion: false
        )
        let tinyMaxDiff = zip(tinyActive, diffuseDisabled).map { abs($0.0 - $0.1) }.max() ?? 0
        #expect(tinyMaxDiff < 1.0e-6, "strength <= 0.001 did not bypass streak: \(tinyMaxDiff)")

        // HDR point (> 2.5 linear): horizontal tint-weighted streak on Panavision only.
        var hdr = [Float](repeating: 0.02, count: width * height * 3)
        let pointX = 128
        let pointY = 32
        for y in (pointY - 1)...(pointY + 1) {
            for x in (pointX - 1)...(pointX + 1) {
                let base = (y * width + x) * 3
                hdr[base] = 4.0
                hdr[base + 1] = 4.0
                hdr[base + 2] = 4.0
            }
        }
        let hdrActive = try await pipeline.debugFinishing(
            rgb: hdr, width: width, height: height, lens: panavision, applyGlare: true, applyDistortion: false
        )
        let hdrDisabled = try await pipeline.debugFinishing(
            rgb: hdr, width: width, height: height, lens: noStreakPanavision, applyGlare: true, applyDistortion: false
        )
        var maxDiff = 0.0
        var horizontalMoment = 0.0
        var verticalMoment = 0.0
        var deltaR = 0.0
        var deltaG = 0.0
        var deltaB = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let base = (y * width + x) * 3
                let dr = Double(hdrActive[base] - hdrDisabled[base])
                let dg = Double(hdrActive[base + 1] - hdrDisabled[base + 1])
                let db = Double(hdrActive[base + 2] - hdrDisabled[base + 2])
                let magnitude = max(abs(dr), max(abs(dg), abs(db)))
                maxDiff = max(maxDiff, magnitude)
                let weight = max(dr, max(dg, db))
                if weight > 1e-5 {
                    let dx = Double(x - pointX)
                    let dy = Double(y - pointY)
                    horizontalMoment += weight * dx * dx
                    verticalMoment += weight * dy * dy
                    deltaR += max(dr, 0)
                    deltaG += max(dg, 0)
                    deltaB += max(db, 0)
                }
            }
        }
        #expect(maxDiff > 1.0e-4, "HDR streak missing: \(maxDiff)")
        #expect(horizontalMoment > verticalMoment * 4.0, "streak not horizontal: h=\(horizontalMoment) v=\(verticalMoment)")
        #expect(deltaB > deltaG && deltaG > deltaR, "streak tint not cool-cyan: \(deltaR), \(deltaG), \(deltaB)")
        let tint = panavision.resolvedAnamorphicStreakTint
        let expectedRG = Double(tint.x / max(tint.y, 1e-6))
        let actualRG = deltaR / max(deltaG, 1e-9)
        #expect(abs(actualRG - expectedRG) < 0.15, "streak tint ratio R/G \(actualRG) vs \(expectedRG)")
    }
}
