import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 9B Workstream 3 tests — 20 Surface & Stop patent lens profiles, paraxial cardinal math,
/// `LensCharacterOverrides`, and the real-Metal 3D skew-ray PSF baker (energy conservation,
/// cat's-eye corner clipping, anamorphic oval elongation, Stage 23 distortion / Stage 21
/// relative-illumination export, automatic `PSFBaker` routing, and a backlit-doorway bokeh
/// regression with zero neon magenta / oval halo).
@Suite("Stage 9B patent lens ray-trace PSF baker")
struct PatentRayTraceOpticalTests {
    private static let patentIDs = [
        "laowa_12_f28_zerod", "zeiss_biogon_21_f45", "leica_summilux_28_f17_patent", "nikon_afs_28_f14e",
        "nikon_w_nikkor_35_f18", "zeiss_biogon_35_f28", "voigtlander_nokton_35_f12", "fujinon_gw690_90_f35",
        "schneider_supersymmar_110_f56", "leica_elcan_50_f2", "zeiss_planar_50_f14", "nikon_nikkor_50_f14",
        "canon_rf_50_f12l", "nikon_z_58_f095_noct", "nikon_af_85_f14d", "fujinon_85_f4_sf",
        "cooke_100_f15", "canon_rf_100_f28l_macro", "canon_rf_135_f18l", "vivitar_s1_200_f3"
    ]

    private static func patentLens(_ id: String) throws -> LensProfile {
        let all = LensProfileLoader.loadPatentProfiles(from: .main)
        return try #require(all.first(where: { $0.id == id }), "missing patent lens \(id)")
    }

    /// Extracts one 49×49×3 RGB cell from an RGBA atlas float readback (row-major origin top-left).
    private static func cellRGB(_ rgba: [Float], col: Int, row: Int) -> [Float] {
        let cell = PSFAtlasLayout.cellSize
        let atlasWidth = PSFAtlasLayout.width
        var rgb = [Float]()
        rgb.reserveCapacity(cell * cell * 3)
        for y in 0..<cell {
            for x in 0..<cell {
                let gx = col * cell + x
                let gy = row * cell + y
                let offset = (gy * atlasWidth + gx) * 4
                rgb.append(rgba[offset])
                rgb.append(rgba[offset + 1])
                rgb.append(rgba[offset + 2])
            }
        }
        return rgb
    }

    /// Per-channel energy sums for every 49×49 cell of an RGBA atlas readback.
    private static func cellEnergySums(_ rgba: [Float]) -> [SIMD3<Double>] {
        let cell = PSFAtlasLayout.cellSize
        let atlasWidth = PSFAtlasLayout.width
        var sums: [SIMD3<Double>] = []
        sums.reserveCapacity(PSFAtlasLayout.cols * PSFAtlasLayout.rows)
        for row in 0..<PSFAtlasLayout.rows {
            for col in 0..<PSFAtlasLayout.cols {
                var sum = SIMD3<Double>(0, 0, 0)
                for y in 0..<cell {
                    for x in 0..<cell {
                        let gx = col * cell + x
                        let gy = row * cell + y
                        let offset = (gy * atlasWidth + gx) * 4
                        sum.x += Double(rgba[offset])
                        sum.y += Double(rgba[offset + 1])
                        sum.z += Double(rgba[offset + 2])
                    }
                }
                sums.append(sum)
            }
        }
        return sums
    }

    /// Second moments of one channel of a 49×49 kernel (pixel coordinates).
    private static func secondMoments(_ kernel: [Float], channel: Int) -> (varX: Double, varY: Double, sum: Double) {
        let cell = PSFAtlasLayout.cellSize
        var sum = 0.0
        var meanX = 0.0
        var meanY = 0.0
        for y in 0..<cell {
            for x in 0..<cell {
                let w = Double(kernel[(y * cell + x) * 3 + channel])
                sum += w
                meanX += w * Double(x)
                meanY += w * Double(y)
            }
        }
        guard sum > 1e-12 else { return (0, 0, 0) }
        meanX /= sum
        meanY /= sum
        var varX = 0.0
        var varY = 0.0
        for y in 0..<cell {
            for x in 0..<cell {
                let w = Double(kernel[(y * cell + x) * 3 + channel])
                varX += w * (Double(x) - meanX) * (Double(x) - meanX)
                varY += w * (Double(y) - meanY) * (Double(y) - meanY)
            }
        }
        return (varX / sum, varY / sum, sum)
    }

    // MARK: - 1. Catalog of 20 patent lenses

    @Test("All 20 Surface & Stop patent lens JSONs decode; legacy 6 + patent 20 = 26-lens catalog")
    func patentCatalogDecodes() throws {
        let legacy = LensProfileLoader.loadAll(from: .main)
        #expect(legacy.count == 6)
        #expect(legacy.allSatisfy { $0.prescription == nil && $0.characterOverrides == nil })
        let patent = LensProfileLoader.loadPatentProfiles(from: .main)
        #expect(patent.count == 20)
        #expect(Set(patent.map(\.id)) == Set(Self.patentIDs))
        #expect(LensProfileLoader.patentProfileFileNames == Self.patentIDs)
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        #expect(catalog.count == 26)
        #expect(Set(catalog.map(\.id)) == Set(Self.patentIDs + LensProfileLoader.profileFileNames))
        // Deterministic sorting by 35mm-equivalent focal length.
        let sorted = LensProfileLoader.sorted(Array(catalog.reversed()))
        #expect(sorted.map(\.id) == catalog.map(\.id))

        for id in Self.patentIDs {
            let url = try #require(LensProfileLoader.profileURL(named: id, from: .main), "missing \(id).json")
            let data = try Data(contentsOf: url)
            let lens = try JSONDecoder().decode(LensProfile.self, from: data)
            #expect(lens.id == id)
            let rx = try #require(lens.prescription, "prescription missing on \(id)")
            #expect(rx.isValidForRayTracing)
            #expect(rx.surfaces.count >= 8)
            #expect(rx.surfaces.indices.contains(rx.resolvedStopIndex))
            #expect(rx.surfaces[rx.resolvedStopIndex].stopFlag)
            #expect(rx.surfaces.filter { $0.stopFlag }.count == 1)
            #expect(rx.patentId.count >= 5)
            #expect(rx.provenance.contains("LensVisualizer"))
            #expect(rx.provenance.contains("license"))
            #expect(rx.designEFLMm > 10 && rx.designEFLMm < 220)
            #expect(rx.designFNumber >= 0.9 && rx.designFNumber <= 8)
            #expect(rx.formatWidthMM >= 24 && rx.formatHeightMM >= 18)
            #expect(rx.focusMode == "unit" || rx.focusMode == "floating" || rx.focusMode == "infinityOnly")
            // At least one glass surface carries (nd, vd) for chromatic dispersion.
            let glasses = rx.surfaces.filter { ($0.nd ?? 1.0) > 1.01 }
            #expect(glasses.count >= 4)
            #expect(glasses.allSatisfy { ($0.vd ?? 0) > 15 && ($0.vd ?? 0) < 100 })
            #expect(glasses.allSatisfy { ($0.nd ?? 0) > 1.3 && ($0.nd ?? 0) < 2.1 })
            // Aspheric coefficients are finite where present.
            for surface in rx.surfaces {
                for coefficient in [surface.conicK, surface.a4, surface.a6, surface.a8, surface.a10, surface.a12, surface.a14] {
                    if let coefficient { #expect(coefficient.isFinite) }
                }
                #expect(surface.semiDiameterMM > 0)
                #expect(surface.thicknessMM >= 0)
                #expect(surface.radiusMM.isFinite)
            }
            // Character overrides present and clamped to valid ranges.
            let overrides = try #require(lens.characterOverrides, "characterOverrides missing on \(id)")
            #expect(overrides.resolvedCharacter >= 0 && overrides.resolvedCharacter <= 100)
            #expect(overrides.resolvedAnamorphicOval >= 1.0 && overrides.resolvedAnamorphicOval <= 2.0)
            #expect(overrides.resolvedFringing >= 0 && overrides.resolvedFringing <= 100)
            #expect(overrides.resolvedVignette >= 0 && overrides.resolvedVignette <= 100)
            #expect(overrides.resolvedFlare >= 0 && overrides.resolvedFlare <= 100)
            // Codable round-trip preserves the prescription and overrides.
            let round = try JSONDecoder().decode(LensProfile.self, from: try JSONEncoder().encode(lens))
            #expect(round == lens)
        }

        // Specific prescription facts.
        let laowa = try Self.patentLens("laowa_12_f28_zerod")
        #expect(laowa.prescription?.surfaces.contains(where: { $0.isAspheric }) == true)
        let fujinon = try Self.patentLens("fujinon_gw690_90_f35")
        #expect(fujinon.prescription?.formatWidthMM == 84 && fujinon.prescription?.formatHeightMM == 56)
        #expect(fujinon.format == .mediumFormat)
        let schneider = try Self.patentLens("schneider_supersymmar_110_f56")
        #expect(schneider.prescription?.formatWidthMM == 127 && schneider.prescription?.formatHeightMM == 101.6)
        let noct = try Self.patentLens("nikon_z_58_f095_noct")
        #expect(abs((noct.prescription?.designEFLMm ?? 0) - 59.62) < 0.05)
        #expect(abs((noct.prescription?.designFNumber ?? 0) - 0.95) < 0.05)
        // Fallback lenses record the exact substituted source file and patent in provenance.
        let nikon28 = try Self.patentLens("nikon_afs_28_f14e")
        #expect(nikon28.prescription?.provenance.contains("FALLBACK") == true)
        #expect(nikon28.prescription?.provenance.contains("NikonNikkorN28mmf2") == true)
        let cooke = try Self.patentLens("cooke_100_f15")
        #expect(cooke.prescription?.provenance.contains("FALLBACK") == true)
        #expect(cooke.prescription?.provenance.contains("CookeSpeedPanchroSeriesII75mmf2") == true)
        // Direct-prescription lenses are not marked fallback.
        #expect(laowa.prescription?.provenance.contains("FALLBACK") == false)
        #expect(noct.prescription?.provenance.contains("FALLBACK") == false)
    }

    // MARK: - 2. Paraxial cardinals, dispersion, distortion

    @Test("Paraxial thick-lens EFL matches design EFL within 5% for all 20 patent prescriptions")
    func paraxialCardinalsMatchDesign() throws {
        let lenses = LensProfileLoader.loadPatentProfiles(from: .main)
        #expect(lenses.count == 20)
        for lens in lenses {
            let rx = try #require(lens.prescription)
            let geometry = try #require(PatentCardinalMath.cardinals(for: rx, apertureN: rx.designFNumber), "cardinals failed \(lens.id)")
            let error = abs(geometry.eflMM - rx.designEFLMm) / rx.designEFLMm
            #expect(error < 0.05, "\(lens.id) paraxial EFL \(geometry.eflMM) vs design \(rx.designEFLMm) err \(error * 100)%")
            #expect(error < 0.01, "tight touchstone: \(lens.id) err \(error)")
            #expect(geometry.eflMM > 0)
            #expect(geometry.bfdMM > 0)
            #expect(geometry.entrancePupilScale > 0.1 && geometry.entrancePupilScale < 10)
            // Entrance pupil radius equals EFL / (2N) by definition of f-number.
            let expectedPupilRadius = geometry.eflMM / (2.0 * rx.designFNumber)
            #expect(abs(geometry.entrancePupilRadiusMM - expectedPupilRadius) / expectedPupilRadius < 1e-4, "\(lens.id) EP radius")
            #expect(abs(geometry.stopRadiusMM * geometry.entrancePupilScale - geometry.entrancePupilRadiusMM) < 1e-6)
            // Symplectic system matrix (det = 1).
            let det = geometry.matrixA * geometry.matrixD - geometry.matrixB * geometry.matrixC
            #expect(abs(det - 1.0) < 1e-6, "\(lens.id) det \(det)")
            // Focal / principal-plane identities.
            #expect(abs(geometry.matrixC + 1.0 / geometry.eflMM) < 1e-9)
            #expect(abs(geometry.ffdMM - (-geometry.matrixD / geometry.matrixC)) < 1e-9)
            #expect(abs(geometry.bfdMM - (-geometry.matrixA / geometry.matrixC)) < 1e-9)
            #expect(abs(geometry.frontPrincipalMM - (geometry.matrixD - 1.0) / geometry.matrixC) < 1e-9)
            #expect(abs(geometry.rearPrincipalMM - (1.0 - geometry.matrixA) / geometry.matrixC) < 1e-9)
            // Back focal distance is physical: positive and bounded by the lens geometry
            // (raw last-surface air gaps exclude cover-glass plates on some prescriptions).
            #expect(geometry.bfdMM > 0 && geometry.bfdMM < rx.designEFLMm * 3.0 + rx.formatDiagonalMM, "\(lens.id) BFD \(geometry.bfdMM)")
            // Format-derived 35mm target agrees with HardwareFocalMatcher.
            #expect(abs(HardwareFocalMatcher.targetFocalLength35mm(for: rx) - rx.equivalentFocalLength35mm) < 1e-9)
            // Field angle helpers.
            #expect(PatentCardinalMath.fieldAngleRadians(fieldFraction: 0.0, prescription: rx, eflMM: geometry.eflMM) == 0)
            let cornerAngle = PatentCardinalMath.fieldAngleRadians(fieldFraction: 1.0, prescription: rx, eflMM: geometry.eflMM)
            let cornerHeight = PatentCardinalMath.paraxialImageHeight(fieldFraction: 1.0, prescription: rx, eflMM: geometry.eflMM)
            #expect(abs(cornerHeight - 0.5 * rx.formatDiagonalMM) < 1e-9)
            #expect(abs(geometry.eflMM * tan(cornerAngle) - cornerHeight) / cornerHeight < 1e-9)
        }

        // Named touchstones from the import report.
        let laowa = try #require(try Self.patentLens("laowa_12_f28_zerod").prescription)
        let laowaGeo = try #require(PatentCardinalMath.cardinals(for: laowa, apertureN: 2.87))
        #expect(abs(laowaGeo.eflMM - 12.49993) < 0.01)
        let noct = try #require(try Self.patentLens("nikon_z_58_f095_noct").prescription)
        let noctGeo = try #require(PatentCardinalMath.cardinals(for: noct, apertureN: 0.95))
        #expect(abs(noctGeo.eflMM - 59.62) < 0.05)
        #expect(noctGeo.entrancePupilRadiusMM > 25.0, "f/0.95 Noct entrance pupil \(noctGeo.entrancePupilRadiusMM)")
        let elcan = try #require(try Self.patentLens("leica_elcan_50_f2").prescription)
        let elcanGeo = try #require(PatentCardinalMath.cardinals(for: elcan, apertureN: 2.0))
        #expect(abs(elcanGeo.eflMM - 50.0) < 0.02)
        #expect(elcanGeo.stopIndex == elcan.resolvedStopIndex)
        let fujinon = try #require(try Self.patentLens("fujinon_gw690_90_f35").prescription)
        let fujinonGeo = try #require(PatentCardinalMath.cardinals(for: fujinon))
        #expect(abs(fujinonGeo.eflMM - 89.99) < 0.05)
        #expect(abs(fujinon.equivalentFocalLength35mm - 38.6) < 0.2)
        // Opaque aperture scaling: closing down multiplies the stop radius proportionally.
        let wideOpen = try #require(PatentCardinalMath.cardinals(for: elcan, apertureN: 2.0))
        let stoppedDown = try #require(PatentCardinalMath.cardinals(for: elcan, apertureN: 8.0))
        #expect(abs(wideOpen.stopRadiusMM / stoppedDown.stopRadiusMM - 4.0) < 1e-9)
        #expect(abs(wideOpen.entrancePupilRadiusMM / stoppedDown.entrancePupilRadiusMM - 4.0) < 1e-9)
        #expect(PatentCardinalMath.cardinals(for: OpticalPrescription(
            patentId: "bad", provenance: "-", formatWidthMM: 36, formatHeightMM: 24,
            designEFLMm: 0, designFNumber: 2, stopSurfaceIndex: 0, focusMode: "unit", surfaces: []
        )) == nil)
    }

    @Test("Fraunhofer C/d/F dispersion from (nd, vd) satisfies the Abbe number and splits chromatic EFL")
    func fraunhoferDispersion() throws {
        let (nC, nd, nF) = PatentCardinalMath.fraunhoferIndices(nd: 1.5168, vd: 64.17)
        #expect(nC < nd && nd < nF)
        #expect(abs((nF - nC) - (nd - 1.0) / 64.17) < 1e-10)
        #expect(PatentCardinalMath.refractiveIndex(nd: 1.5, vd: 0, wavelengthNm: 486.1) == 1.5, "vd = 0 -> no dispersion")
        #expect(PatentCardinalMath.refractiveIndex(nd: 1.0, vd: 60, wavelengthNm: 486.1) == 1.0, "air -> 1.0")
        let noct = try #require(try Self.patentLens("nikon_z_58_f095_noct").prescription)
        let r = try #require(PatentCardinalMath.cardinals(for: noct, wavelengthNm: PatentCardinalMath.wavelengthRNm))
        let g = try #require(PatentCardinalMath.cardinals(for: noct, wavelengthNm: PatentCardinalMath.wavelengthGNm))
        let b = try #require(PatentCardinalMath.cardinals(for: noct, wavelengthNm: PatentCardinalMath.wavelengthBNm))
        #expect(abs(g.eflMM - 59.62) < 0.05)
        // Real glass dispersion moves the blue focus (LoCA sign is corrected by the ray tracer).
        #expect(abs(b.eflMM - g.eflMM) > 0.005)
        #expect(abs(r.eflMM - g.eflMM) > 0.005)
        #expect(abs((r.eflMM - g.eflMM) + (b.eflMM - g.eflMM)) < abs(b.eflMM - g.eflMM) + 1e-6)
        // Two-term Cauchy monotonic: shorter wavelength refracts more.
        #expect(PatentCardinalMath.refractiveIndex(nd: 1.62, vd: 36.0, wavelengthNm: 486.1) > PatentCardinalMath.refractiveIndex(nd: 1.62, vd: 36.0, wavelengthNm: 656.3))
    }

    // MARK: - 3. Real-Metal PSF baker

    @Test("PatentSurfaceGPU / PatentRayBakeUniforms mirror the 64-byte / 128-byte Metal ABI")
    func bakerABI() {
        #expect(MemoryLayout<PatentSurfaceGPU>.stride == 64)
        #expect(MemoryLayout<PatentSurfaceGPU>.alignment == 16)
        #expect(MemoryLayout<PatentSurfaceGPU>.offset(of: \.geometry) == 0)
        #expect(MemoryLayout<PatentSurfaceGPU>.offset(of: \.shape) == 16)
        #expect(MemoryLayout<PatentSurfaceGPU>.offset(of: \.asphereA) == 32)
        #expect(MemoryLayout<PatentSurfaceGPU>.offset(of: \.asphereB) == 48)
        #expect(MemoryLayout<PatentRayBakeUniforms>.stride == 128)
        #expect(MemoryLayout<PatentRayBakeUniforms>.alignment == 16)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.camera) == 0)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.field) == 16)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.character) == 32)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.grid) == 48)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.atlas) == 64)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.wavelengths) == 80)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.counts) == 96)
        #expect(MemoryLayout<PatentRayBakeUniforms>.offset(of: \.extras) == 112)
        #expect(PatentRayTracePSFBaker.fieldCount == 13 && PatentRayTracePSFBaker.defocusCount == 8)
        #expect(PatentRayTracePSFBaker.atlasWidth == 637 && PatentRayTracePSFBaker.atlasHeight == 392)
        #expect(PatentRayTracePSFBaker.kernelNames.count == 5)
    }

    @Test("Real-Metal patent bake: per-channel energy 1.0 ± 1e-4, cat's-eye corners, distortion & RI export")
    func realMetalRayTraceBake() async throws {
        let baker = try #require(PatentRayTracePSFBaker.shared)
        let elcan = try Self.patentLens("leica_elcan_50_f2")
        let baked = try await baker.bake(for: elcan, aperture: 2.0, rayGrid: 8)
        #expect(baked.pair.lensID == "leica_elcan_50_f2")
        #expect(baked.pair.aperture == 2.0)
        #expect(baked.pair.width == 637 && baked.pair.height == 392)
        #expect(baked.pair.frontAtlas.pixelFormat == .rgba16Float)
        #expect(baked.pair.rearAtlas.pixelFormat == .rgba16Float)
        #expect(baked.pair.frontAtlas.width == 637 && baked.pair.rearAtlas.height == 392)
        #expect(baked.rayGrid == 8)
        #expect(abs(baked.geometry.eflMM - 50.0) < 0.05)
        #expect(baked.mmPerAtlasPixel > 0.01 && baked.mmPerAtlasPixel < 0.2)
        #expect(baked.anamorphicOval == 1.0)

        // Per-channel energy = 1.0 ± 1e-4 across all 104 cells of BOTH atlases.
        for sign in [PSFSign.front, PSFSign.rear] {
            let atlas = baked.pair.atlas(for: sign)
            let rgba = try #require(PSFBaker.readAtlasRGBA(from: atlas), "atlas readback \(sign)")
            #expect(rgba.count == 637 * 392 * 4)
            let sums = Self.cellEnergySums(rgba)
            #expect(sums.count == 104)
            var worst = 0.0
            for sum in sums {
                worst = max(worst, abs(sum.x - 1.0))
                worst = max(worst, abs(sum.y - 1.0))
                worst = max(worst, abs(sum.z - 1.0))
            }
            #expect(worst <= 1e-4, "\(sign) worst energy deviation \(worst)")
        }
        let front = baked.frontDiagnostics
        let rear = baked.rearDiagnostics
        print("STAGE9B_DEBUG geom efl=\(baked.geometry.eflMM) bfd=\(baked.geometry.bfdMM) zEP=\(baked.geometry.entrancePupilOffsetMM) epR=\(baked.geometry.entrancePupilRadiusMM) stopR=\(baked.geometry.stopRadiusMM) lastZ=\(baked.geometry.lastVertexZMM) mmPerPx=\(baked.mmPerAtlasPixel) grid=\(baked.rayGrid)")
        print("STAGE9B_DEBUG frontRI=\(front.relativeIllumination.map { String(format: "%.2f", $0) })")
        print("STAGE9B_DEBUG frontDist=\(front.distortionPercent.map { String(format: "%.2f", $0) })")
        print("STAGE9B_DEBUG energy0=\(front.rgbEnergySums.first ?? .zero) energy1=\(front.rgbEnergySums[1])")
        let debugFrontRGBA = PSFBaker.readAtlasRGBA(from: baked.pair.frontAtlas) ?? []
        if debugFrontRGBA.count > 4 * (24 * 637 + 24 + 6 * 49) {
            let idx0 = (24 * 637 + 24) * 4
            let idx1 = (24 * 637 + 75) * 4
            print("STAGE9B_DEBUG cell(0,0) center=\(debugFrontRGBA[idx0]) \(debugFrontRGBA[idx0 + 1]) cell(1,0) center=\(debugFrontRGBA[idx1])")
        }
        #expect(front.rgbEnergySums.count == 104 && rear.rgbEnergySums.count == 104)
        #expect(front.maxEnergyDeviation <= 1e-4, "front diagnostics energy dev \(front.maxEnergyDeviation)")
        #expect(rear.maxEnergyDeviation <= 1e-4, "rear diagnostics energy dev \(rear.maxEnergyDeviation)")
        #expect(front.relativeIllumination.count == 13 && front.distortionPercent.count == 13)
        #expect(rear.relativeIllumination.count == 13 && rear.distortionPercent.count == 13)

        // Cat's-eye / mechanical clipping: relative illumination falls toward the corner.
        for diagnostics in [front, rear] {
            #expect(diagnostics.relativeIllumination.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 })
            #expect(diagnostics.relativeIllumination[0] >= 0.6, "on-axis pupil transmission \(diagnostics.relativeIllumination[0])")
            #expect(diagnostics.relativeIllumination[12] < diagnostics.relativeIllumination[0], "corner clipping \(diagnostics.relativeIllumination)")
            #expect(diagnostics.relativeIllumination[12] < 0.98, "corner cat's-eye clips \(diagnostics.relativeIllumination[12])")
            #expect(diagnostics.minimumRelativeIllumination > 0.05)
            // Radial distortion exported for Stage 23: finite, zero on axis, non-trivial at the corner.
            #expect(diagnostics.distortionPercent.allSatisfy { $0.isFinite && abs($0) < 40 })
            #expect(abs(diagnostics.distortionPercent[0]) < 1e-6)
            #expect(abs(diagnostics.distortionPercent[12]) > 1e-3, "corner distortion \(diagnostics.distortionPercent[12])%")
        }
        // Every atlas row of a field column carries the same PSF, and the corner cell is clipped
        // (lower peak energy / wider shape than the on-axis cell).
        let frontRGBA = try #require(PSFBaker.readAtlasRGBA(from: baked.pair.frontAtlas))
        let centerCell = Self.cellRGB(frontRGBA, col: 0, row: 3)
        let centerCellRow4 = Self.cellRGB(frontRGBA, col: 0, row: 4)
        var rowDiff: Float = 0
        for i in 0..<centerCell.count { rowDiff = max(rowDiff, abs(centerCell[i] - centerCellRow4[i])) }
        #expect(rowDiff < 1e-5, "atlas rows share the field PSF (row diff \(rowDiff))")
        let cornerCell = Self.cellRGB(frontRGBA, col: 12, row: 3)
        var peakCenter: Float = 0
        var peakCorner: Float = 0
        var kernelDelta = 0.0
        for i in stride(from: 0, to: centerCell.count, by: 3) {
            peakCenter = max(peakCenter, centerCell[i] + centerCell[i + 1] + centerCell[i + 2])
            peakCorner = max(peakCorner, cornerCell[i] + cornerCell[i + 1] + cornerCell[i + 2])
            kernelDelta += Double(abs(centerCell[i] - cornerCell[i]))
        }
        #expect(peakCenter > 0 && peakCorner > 0)
        // The mechanically clipped corner bundle produces a genuinely different PSF kernel
        // (cat's-eye / oblique astigmatism) from the circular on-axis kernel.
        #expect(kernelDelta > 0.01, "corner vs on-axis kernel difference \(kernelDelta)")
        let cornerMoments = Self.secondMoments(cornerCell, channel: 0)
        let centerMoments = Self.secondMoments(centerCell, channel: 0)
        #expect(cornerMoments.sum > 0.99 && centerMoments.sum > 0.99)
        #expect(abs(cornerMoments.varX - centerMoments.varX) + abs(cornerMoments.varY - centerMoments.varY) > 1e-3, "corner PSF shape differs from on-axis")
    }

    @Test("Anamorphic oval 2.0× squeezes the pupil horizontally and elongates the bokeh vertically (> 1.5×)")
    func anamorphicOvalElongation() async throws {
        let baker = try #require(PatentRayTracePSFBaker.shared)
        let elcan = try Self.patentLens("leica_elcan_50_f2")
        let spherical = try await baker.bake(for: elcan, aperture: 2.0, rayGrid: 8)
        var anamorphicLens = elcan
        anamorphicLens.characterOverrides = LensCharacterOverrides(
            character: 55,
            anamorphicOval: 2.0,
            fringing: 30,
            vignette: 50,
            flare: 35
        )
        let anamorphic = try await baker.bake(for: anamorphicLens, aperture: 2.0, rayGrid: 8)
        #expect(anamorphic.anamorphicOval == 2.0)
        let sphericalRGBA = try #require(PSFBaker.readAtlasRGBA(from: spherical.pair.frontAtlas))
        let anamorphicRGBA = try #require(PSFBaker.readAtlasRGBA(from: anamorphic.pair.frontAtlas))
        // On-axis green channel (col 0, central row).
        let sphericalCell = Self.cellRGB(sphericalRGBA, col: 0, row: 3)
        let anamorphicCell = Self.cellRGB(anamorphicRGBA, col: 0, row: 3)
        let momentsSpherical = Self.secondMoments(sphericalCell, channel: 1)
        let momentsAnamorphic = Self.secondMoments(anamorphicCell, channel: 1)
        #expect(momentsSpherical.sum > 0.99 && momentsAnamorphic.sum > 0.99)
        let ratioSpherical = (momentsSpherical.varY / max(momentsSpherical.varX, 1e-9)).squareRoot()
        let ratioAnamorphic = (momentsAnamorphic.varY / max(momentsAnamorphic.varX, 1e-9)).squareRoot()
        #expect(ratioAnamorphic > 1.5, "anamorphic sigma_y / sigma_x = \(ratioAnamorphic) (spherical \(ratioSpherical))")
        #expect(ratioSpherical > 0.72 && ratioSpherical < 1.38, "spherical pupil stays circular (ratio \(ratioSpherical))")
        #expect(ratioAnamorphic / max(ratioSpherical, 1e-6) > 1.55, "oval 2.0× roughly doubles vertical elongation (×\(ratioAnamorphic / ratioSpherical))")
        // Horizontal extent shrinks while vertical extent grows.
        #expect(momentsAnamorphic.varX < momentsSpherical.varX)
        // Energy is still normalized to 1.0 ± 1e-4 per channel on the anamorphic atlas.
        for sum in Self.cellEnergySums(anamorphicRGBA) {
            #expect(abs(sum.x - 1.0) <= 1e-4 && abs(sum.y - 1.0) <= 1e-4 && abs(sum.z - 1.0) <= 1e-4)
        }
    }

    @Test("PSFBaker routes patent-prescription lenses to the real 3D ray-trace baker automatically")
    func psfBakerRoutesPatentLenses() async throws {
        let routing = try #require(PSFBaker.shared)
        let elcan = try Self.patentLens("leica_elcan_50_f2")
        let legacy = try #require(LensProfileLoader.loadAll(from: .main).first)
        #expect(legacy.prescription == nil && elcan.prescription != nil)
        let pair = try await routing.bakeDualSignAtlases(for: elcan, aperture: 2.0)
        #expect(pair.lensID == elcan.id)
        #expect(pair.width == 637 && pair.height == 392)
        #expect(pair.frontAtlas.width == 637 && pair.rearAtlas.height == 392)
        let rgba = try #require(PSFBaker.readAtlasRGBA(from: pair.frontAtlas))
        let sums = Self.cellEnergySums(rgba)
        #expect(sums.count == 104)
        for sum in sums {
            #expect(abs(sum.x - 1.0) <= 1e-4 && abs(sum.y - 1.0) <= 1e-4 && abs(sum.z - 1.0) <= 1e-4)
        }
        let cachedAfterPatent = await routing.cachedAtlasCount()
        #expect(cachedAfterPatent >= 1)
        // Second call hits the cache with the same texture objects.
        let again = try await routing.bakeDualSignAtlases(for: elcan, aperture: 2.0)
        #expect(again.frontAtlas === pair.frontAtlas)
        // Canonical 49×49 kernel path works for patent lenses too.
        let kernel = try await routing.bakeCanonicalKernel(for: elcan, sign: .front, fieldHeight: 0.0, aperture: 2.0)
        #expect(kernel.count == 49 * 49 * 3)
        var energy = SIMD3<Double>(0, 0, 0)
        for index in stride(from: 0, to: kernel.count, by: 3) {
            energy.x += Double(kernel[index])
            energy.y += Double(kernel[index + 1])
            energy.z += Double(kernel[index + 2])
        }
        #expect(abs(energy.x - 1.0) <= 1e-4 && abs(energy.y - 1.0) <= 1e-4 && abs(energy.z - 1.0) <= 1e-4)
        // Legacy lens still goes through the Stage 5 analytic baker unchanged (dims + energy).
        let legacyPair = try await routing.bakeDualSignAtlases(for: legacy, aperture: legacy.defaultAperture)
        #expect(legacyPair.lensID == legacy.id && legacyPair.width == 637)
        let cachedAfterLegacy = await routing.cachedAtlasCount()
        #expect(cachedAfterLegacy >= cachedAfterPatent)
    }

    @Test("Backlit doorway far-focus regression: patent bokeh kernel stays convex, isotropic and magenta-free")
    func backlitDoorwayFarFocusRegression() async throws {
        let baker = try #require(PatentRayTracePSFBaker.shared)
        let elcan = try Self.patentLens("leica_elcan_50_f2")
        let baked = try await baker.bake(for: elcan, aperture: 2.0, rayGrid: 8)
        let frontRGBA = try #require(PSFBaker.readAtlasRGBA(from: baked.pair.frontAtlas))
        // Far-focus foreground bokeh uses the corner field kernel (col 12).
        let cornerKernel = Self.cellRGB(frontRGBA, col: 12, row: 3)
        let cell = PSFAtlasLayout.cellSize

        // Kernel is a convex, per-channel normalized PSF; horizontal/vertical spreads isotropic
        // (no giant vertical oval at far focus for a spherical full-frame prime).
        let momentsG = Self.secondMoments(cornerKernel, channel: 1)
        let momentsR = Self.secondMoments(cornerKernel, channel: 0)
        let momentsB = Self.secondMoments(cornerKernel, channel: 2)
        #expect(abs(momentsG.sum - 1.0) <= 1e-4 && abs(momentsR.sum - 1.0) <= 1e-4 && abs(momentsB.sum - 1.0) <= 1e-4)
        let spreadG = (momentsG.varX + momentsG.varY) * 0.5
        #expect(spreadG > 0.2 && spreadG < 450.0, "corner kernel physical spread \(spreadG) px² (bounded by 49×49 cell)")
        let anisotropy = (momentsG.varY / max(momentsG.varX, 1e-9)).squareRoot()
        #expect(anisotropy > 0.70 && anisotropy < 1.45, "corner far-focus bokeh anisotropy \(anisotropy) (no giant vertical oval)")
        // Bokeh radius capped at the 49×49 cell (<< 6% of a 768px short edge = 46px radius).
        #expect(momentsG.varX + momentsG.varY < 2.0 * 24.0 * 24.0)

        // Simulated backlit doorway at far focus: bright warm window background + a warm wood
        // door-frame/furniture silhouette composited at full resolution with the real corner
        // bokeh PSF (convex gather). This is the PSF-level regression behind the full optical
        // pipeline's backlit-doorway test.
        let sceneWidth = 96
        let sceneHeight = 96
        let patchX = 48
        let patchY = 40
        let patchSize = 20
        let furniture = SIMD3<Float>(0.10, 0.052, 0.022) // warm wood silhouette
        let windowLight = SIMD3<Float>(6.0, 5.3, 4.3)     // heavily backlit warm window
        var alpha = [Float](repeating: 0, count: sceneWidth * sceneHeight)
        for y in 0..<sceneHeight {
            for x in 0..<sceneWidth {
                var coverage = 0.0
                for ky in 0..<cell {
                    for kx in 0..<cell {
                        let sx = x - (kx - cell / 2)
                        let sy = y - (ky - cell / 2)
                        guard sx >= 0, sx < sceneWidth, sy >= 0, sy < sceneHeight else { continue }
                        guard sx >= patchX, sx < patchX + patchSize, sy >= patchY, sy < patchY + patchSize else { continue }
                        coverage += Double(cornerKernel[(ky * cell + kx) * 3 + 1])
                    }
                }
                alpha[y * sceneWidth + x] = Float(min(max(coverage, 0.0), 1.0))
            }
        }
        // Composite premultiplied foreground over the bright backlit window.
        var composite = [Float](repeating: 0, count: sceneWidth * sceneHeight * 3)
        var alphaSum = 0.0
        var peakAlpha: Float = 0
        var leakPixels = 0
        for y in 0..<sceneHeight {
            for x in 0..<sceneWidth {
                let a = alpha[y * sceneWidth + x]
                alphaSum += Double(a)
                peakAlpha = max(peakAlpha, a)
                let index = (y * sceneWidth + x) * 3
                composite[index] = furniture.x * a + windowLight.x * (1 - a)
                composite[index + 1] = furniture.y * a + windowLight.y * (1 - a)
                composite[index + 2] = furniture.z * a + windowLight.z * (1 - a)
                let farFromPatch = x < patchX - cell || x >= patchX + patchSize + cell || y < patchY - cell || y >= patchY + patchSize + cell
                if farFromPatch, a > 0.002 { leakPixels += 1 }
            }
        }
        // Regression assertions: convex energy-preserving bokeh, no bloom into the window, no magenta.
        var anyNaN = false
        for y in 0..<sceneHeight {
            for x in 0..<sceneWidth {
                let index = (y * sceneWidth + x) * 3
                let r = composite[index]
                let g = composite[index + 1]
                let b = composite[index + 2]
                if !r.isFinite || !g.isFinite || !b.isFinite { anyNaN = true }
                // Every pixel is a convex combination of furniture and window radiance.
                #expect(r >= furniture.x - 1e-4 && r <= windowLight.x + 1e-4, "R inside convex hull (\(r))")
                #expect(g >= furniture.y - 1e-4 && g <= windowLight.y + 1e-4, "G inside convex hull (\(g))")
                #expect(b >= furniture.z - 1e-4 && b <= windowLight.z + 1e-4, "B inside convex hull (\(b))")
                // Warm wood over warm window never inverts G/B ordering -> zero magenta/neon halo.
                #expect(r >= g - 1e-4, "no magenta inversion (R \(r), G \(g))")
                #expect(g >= b - 1e-4, "no blue/magenta bleed (G \(g), B \(b))")
            }
        }
        #expect(!anyNaN)
        // Pixel-locked energy: the PSF redistributes exactly the silhouette area (no giant oval gain).
        let patchArea = Double(patchSize * patchSize)
        #expect(abs(alphaSum - patchArea) / patchArea < 0.03, "bokeh energy \(alphaSum) vs patch area \(patchArea)")
        #expect(peakAlpha > 0.12, "foreground core keeps meaningful coverage \(peakAlpha)")
        // Outside one PSF cell of the silhouette the bright window is untouched (no halo flare).
        #expect(leakPixels == 0, "PSF leaked \(leakPixels) pixels beyond its 49×49 support")
        // Physical corner illumination: clipped cat's-eye but still transmits light.
        #expect(baked.frontDiagnostics.relativeIllumination[12] > 0.05)
        #expect(baked.frontDiagnostics.relativeIllumination[12] < 1.0)
    }
}
