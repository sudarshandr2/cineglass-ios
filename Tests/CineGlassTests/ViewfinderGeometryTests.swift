import CoreGraphics
import Foundation
import Testing
@testable import CineGlass

@Suite("Viewfinder geometry & control state")
struct ViewfinderGeometryTests {
    private static let portraitContainers: [CGSize] = [
        CGSize(width: 375, height: 667), // iPhone SE (3rd gen)
        CGSize(width: 393, height: 852), // iPhone 16 Pro
        CGSize(width: 430, height: 932)  // iPhone 16 Pro Max
    ]

    private static let ratios: [(name: String, ratio: Double)] = [
        ("4:3", 4.0 / 3.0),
        ("3:2", 3.0 / 2.0),
        ("1.85:1", 1.85),
        ("2.39:1", 2.39)
    ]

    /// Independent reference calculation used to cross-check `FrameGuideGeometry`.
    private static func expectedFrameRect(container: CGSize, ratio: Double) -> CGRect {
        let widthLimitedHeight = container.width * ratio
        if widthLimitedHeight <= container.height {
            return CGRect(
                x: 0,
                y: (container.height - widthLimitedHeight) / 2,
                width: container.width,
                height: widthLimitedHeight
            )
        }
        let width = container.height / ratio
        return CGRect(
            x: (container.width - width) / 2,
            y: 0,
            width: width,
            height: container.height
        )
    }

    // MARK: - Aspect-ratio frame rects

    @Test("Aspect-ratio frame rects fit and center inside portrait iPhones (4:3, 3:2, 1.85:1, 2.39:1)")
    func frameRectsInPortraitContainers() {
        for container in Self.portraitContainers {
            for entry in Self.ratios {
                let rect = FrameGuideGeometry.frameRect(in: container, aspectRatio: entry.ratio)
                let expected = Self.expectedFrameRect(container: container, ratio: entry.ratio)

                #expect(abs(rect.minX - expected.minX) < 1e-9, "\(entry.name) minX in \(container)")
                #expect(abs(rect.minY - expected.minY) < 1e-9, "\(entry.name) minY in \(container)")
                #expect(abs(rect.width - expected.width) < 1e-9, "\(entry.name) width in \(container)")
                #expect(abs(rect.height - expected.height) < 1e-9, "\(entry.name) height in \(container)")

                // Always centered, inside the container, and carrying the portrait aspect ratio.
                #expect(abs(rect.midX - container.width / 2) < 1e-9)
                #expect(abs(rect.midY - container.height / 2) < 1e-9)
                #expect(rect.minX >= -1e-9 && rect.minY >= -1e-9)
                #expect(rect.maxX <= container.width + 1e-9 && rect.maxY <= container.height + 1e-9)
                #expect(abs(rect.height / rect.width - entry.ratio) < 1e-9)

                // At least one dimension fills the container.
                let fillsWidth = abs(rect.width - container.width) < 1e-9
                let fillsHeight = abs(rect.height - container.height) < 1e-9
                #expect(fillsWidth || fillsHeight)
            }
        }
    }

    @Test("Explicit reference rects on iPhone 16 Pro (393 × 852)")
    func explicitReferenceRects() {
        let container = CGSize(width: 393, height: 852)

        let r43 = FrameGuideGeometry.frameRect(in: container, aspectRatio: 4.0 / 3.0)
        #expect(abs(r43.width - 393) < 1e-9)
        #expect(abs(r43.height - 524) < 1e-9)
        #expect(abs(r43.minY - 164) < 1e-9)

        let r32 = FrameGuideGeometry.frameRect(in: container, aspectRatio: 3.0 / 2.0)
        #expect(abs(r32.width - 393) < 1e-9)
        #expect(abs(r32.height - 589.5) < 1e-9)
        #expect(abs(r32.minY - 131.25) < 1e-9)

        let r185 = FrameGuideGeometry.frameRect(in: container, aspectRatio: 1.85)
        #expect(abs(r185.width - 393) < 1e-9)
        #expect(abs(r185.height - 727.05) < 1e-9)
        #expect(abs(r185.minY - 62.475) < 1e-9)

        let r239 = FrameGuideGeometry.frameRect(in: container, aspectRatio: 2.39)
        #expect(abs(r239.height - 852) < 1e-9)
        #expect(abs(r239.width - 852.0 / 2.39) < 1e-9)
        #expect(abs(r239.minX - (393 - 852.0 / 2.39) / 2) < 1e-9)
        #expect(abs(r239.minY) < 1e-9)
    }

    @Test("Lens-native mode follows the lens guide string; mode ratios override it")
    func lensNativeResolution() {
        // Medium Format HC glass uses a 4:3 native guide.
        let nativeMF = FrameGuideGeometry.resolvedAspectRatio(for: .lensNative, lensNativeGuide: "4:3")
        #expect(abs(nativeMF - 4.0 / 3.0) < 1e-12)

        // Full Frame glass uses a 3:2 native guide.
        let nativeFF = FrameGuideGeometry.resolvedAspectRatio(for: .lensNative, lensNativeGuide: "3:2")
        #expect(abs(nativeFF - 3.0 / 2.0) < 1e-12)

        // Explicit modes ignore the lens guide.
        for mode in [FrameGuideMode.ratio4x3, .ratio3x2, .ratio185, .ratio239] {
            let resolved = FrameGuideGeometry.resolvedAspectRatio(for: mode, lensNativeGuide: "4:3")
            #expect(resolved == mode.aspectRatio)
        }

        // Malformed guide strings fall back to 3:2; parsing rejects non-positive ratios.
        #expect(FrameGuideGeometry.resolvedAspectRatio(for: .lensNative, lensNativeGuide: "not-a-ratio") == 3.0 / 2.0)
        #expect(FrameGuideGeometry.aspectRatio(from: "4:3") == 4.0 / 3.0)
        #expect(FrameGuideGeometry.aspectRatio(from: "2.39:1") == 2.39)
        #expect(FrameGuideGeometry.aspectRatio(from: "0:3") == nil)
        #expect(FrameGuideGeometry.aspectRatio(from: "4") == nil)
        #expect(FrameGuideGeometry.aspectRatio(from: "") == nil)

        let container = CGSize(width: 393, height: 852)
        let viaMode = FrameGuideGeometry.frameRect(in: container, mode: .lensNative, lensNativeGuide: "4:3")
        let direct = FrameGuideGeometry.frameRect(in: container, aspectRatio: 4.0 / 3.0)
        #expect(viaMode == direct)
    }

    @Test("Frame guides sanitize empty and invalid container sizes")
    func emptyContainer() {
        #expect(FrameGuideGeometry.frameRect(in: .zero, aspectRatio: 4.0 / 3.0) == .zero)
        #expect(FrameGuideGeometry.frameRect(in: CGSize(width: 393, height: 0), aspectRatio: 1.5) == .zero)
        #expect(FrameGuideGeometry.frameRect(in: CGSize(width: 393, height: 852), aspectRatio: 0) == .zero)
        #expect(FrameGuideGeometry.frameRect(in: CGSize(width: 393, height: 852), aspectRatio: .nan) == .zero)
    }

    // MARK: - Rangefinder brightline crop

    @Test("Rangefinder crop rect stays identical at 1.0 and scales by 1/factor for 1.5 and 2.0")
    func rangefinderCropScaling() {
        let frameRect = FrameGuideGeometry.frameRect(
            in: CGSize(width: 393, height: 852),
            aspectRatio: 4.0 / 3.0
        )
        #expect(abs(frameRect.width - 393) < 1e-9)
        #expect(abs(frameRect.height - 524) < 1e-9)

        // digitalCropFactor == 1.0 → no crop, identical rect.
        let optical = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: 1.0)
        #expect(optical == frameRect)
        #expect(!FrameGuideGeometry.hasRangefinderCrop(for: 1.0))

        // digitalCropFactor == 1.5 → 2/3 width and height, centered.
        let crop15 = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: 1.5)
        #expect(abs(crop15.width - 393.0 / 1.5) < 1e-9)
        #expect(abs(crop15.height - 524.0 / 1.5) < 1e-9)
        #expect(abs(crop15.midX - frameRect.midX) < 1e-9)
        #expect(abs(crop15.midY - frameRect.midY) < 1e-9)
        #expect(abs(crop15.minX - (frameRect.minX + (frameRect.width - 393.0 / 1.5) / 2)) < 1e-9)
        #expect(abs(crop15.minY - (frameRect.minY + (frameRect.height - 524.0 / 1.5) / 2)) < 1e-9)
        #expect(FrameGuideGeometry.hasRangefinderCrop(for: 1.5))

        // digitalCropFactor == 2.0 → half width and height, centered.
        let crop20 = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: 2.0)
        #expect(abs(crop20.width - 196.5) < 1e-9)
        #expect(abs(crop20.height - 262.0) < 1e-9)
        #expect(abs(crop20.midX - frameRect.midX) < 1e-9)
        #expect(abs(crop20.midY - frameRect.midY) < 1e-9)
        #expect(FrameGuideGeometry.hasRangefinderCrop(for: 2.0))

        // The crop area is 1 / factor² of the active frame and keeps the guide aspect ratio.
        let areaRatio = (crop15.width * crop15.height) / (frameRect.width * frameRect.height)
        #expect(abs(areaRatio - 1.0 / (1.5 * 1.5)) < 1e-9)
        #expect(abs(crop20.height / crop20.width - frameRect.height / frameRect.width) < 1e-9)

        // Sub-unity and invalid factors never produce a crop.
        #expect(FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: 0.8) == frameRect)
        #expect(!FrameGuideGeometry.hasRangefinderCrop(for: 0.8))
        #expect(!FrameGuideGeometry.hasRangefinderCrop(for: .nan))
        #expect(FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: .infinity) == frameRect)
    }

    @Test("Rangefinder crop matches the dual-wide iPhone 85mm and 93mm lens mapping")
    func rangefinderCropFromMapper() {
        let mapper = FocalLengthMapper(geometry: .iphoneDualWide)
        let frameRect = FrameGuideGeometry.frameRect(
            in: CGSize(width: 393, height: 852),
            aspectRatio: 3.0 / 2.0
        )

        let batis = mapper.map(targetFocalLength35mm: 85)
        #expect(batis.requiresRangefinderCrop)
        let batisCrop = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: batis.digitalCropFactor)
        #expect(abs(batisCrop.width - frameRect.width / (85.0 / 52.0)) < 1e-9)
        #expect(abs(batisCrop.height - frameRect.height / (85.0 / 52.0)) < 1e-9)

        let hc80 = mapper.map(targetFocalLength35mm: 51)
        #expect(!hc80.requiresRangefinderCrop)
        #expect(FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: hc80.digitalCropFactor) == frameRect)
    }

    // MARK: - CameraControlState Auto ↔ Manual transitions

    private static func makeHC80Lens() -> LensProfile {
        LensProfile(
            id: "hc_80_f28",
            displayName: "Hasselblad HC 80mm F2.8",
            engravingLabel: "HC 80mm F2.8",
            format: .mediumFormat,
            physicalFocalLengthMM: 80,
            physicalMinAperture: 2.8,
            equivalentFocalLength35mm: 51,
            equivalentMinAperture: 1.7,
            maxAperture: 32,
            defaultAperture: 2.8,
            aspectRatioGuide: "4:3",
            bladeCount: 9,
            opticalPSF: LensProfile.OpticalPSF(
                locaShiftDiopters: 0.45,
                lateralCACornerPx: 1.2,
                frontBaffleClip: 0.55,
                rearBaffleClip: 0.12,
                sphericalAberration: 0.35,
                comaStrength: 0.2,
                astigmatismRatio: 1.08
            ),
            finishing: LensProfile.Finishing(
                vignetteCos4Weight: 0.58,
                mechanicalVignetteK1: 0.3,
                mechanicalVignetteK2: 0.18,
                glassTintRGB: [1.01, 1.0, 0.97],
                veilingGlareStrength: 0.2,
                veilingGlareStreak: 0.05,
                distortionK1: 0.004,
                distortionK2: -0.001
            )
        )
    }

    @Test("Fresh lens mounts in full Auto with no manual overrides")
    func autoMountState() {
        let lens = Self.makeHC80Lens()
        var state = CameraControlState.auto(for: lens)

        #expect(state.lensID == "hc_80_f28")
        #expect(!state.hasManualOverrides)
        #expect(!state.isFocalLengthManual && !state.isApertureManual && !state.isExposureManual)
        #expect(state.whiteBalanceMode == .auto)
        #expect(state.focusMode == .auto)
        #expect(state.targetFocalLength35mm == 51)
        #expect(state.aperture == 2.8)
        #expect(state.shutterSeconds == CameraControlState.defaultShutterSeconds)
        #expect(state.iso == CameraControlState.defaultISO)
        #expect(state.whiteBalanceKelvin == CameraControlState.defaultWhiteBalanceKelvin)
        #expect(!state.hasManualOverrides)
    }

    @Test("Each manual override turns only its own flag on and clamps to legal bounds")
    func manualOverrides() {
        let lens = Self.makeHC80Lens()
        var state = CameraControlState.auto(for: lens)

        // Aperture: open stop ... f/16.
        #expect(state.setManualAperture(4.0, for: lens) == 4.0)
        #expect(state.aperture == 4.0)
        #expect(state.isApertureManual)
        #expect(state.hasManualOverrides)
        #expect(state.setManualAperture(1.0, for: lens) == 2.8)
        #expect(state.setManualAperture(64.0, for: lens) == 16.0)
        #expect(state.aperture == 16.0)

        // Focal length: clamped to the 13...120 mm mapper range.
        #expect(state.setManualFocal(62) == 62)
        #expect(state.targetFocalLength35mm == 62)
        #expect(state.isFocalLengthManual)
        #expect(state.setManualFocal(5) == 13)
        #expect(state.setManualFocal(500) == 120)

        // Shutter + ISO share the exposure override flag.
        #expect(state.setManualShutterSeconds(1.0 / 250.0) == 1.0 / 250.0)
        #expect(state.isExposureManual)
        #expect(state.setManualISO(400) == 400)
        #expect(state.iso == 400)
        #expect(state.shutterSeconds == 1.0 / 250.0)
        #expect(state.setManualShutterSeconds(0.000001) == CameraControlState.minimumManualShutterSeconds)

        // White balance: Kelvin clamped to 2500...9000 K, tint clamped to ±150.
        let wb = state.setManualWhiteBalance(kelvin: 3200, tint: 12)
        #expect(wb.kelvin == 3200)
        #expect(wb.tint == 12)
        #expect(state.whiteBalanceMode == .manual)
        #expect(state.whiteBalanceKelvin == 3200)
        #expect(state.whiteBalanceTint == 12)
        #expect(state.setManualWhiteBalance(kelvin: 1200, tint: 400).kelvin == 2500)
        #expect(state.whiteBalanceKelvin == 2500)
        #expect(state.whiteBalanceTint == 150)
        #expect(state.setManualWhiteBalance(kelvin: 12000, tint: -400).kelvin == 9000)
        #expect(state.whiteBalanceTint == -150)
    }

    @Test("Per-parameter reset-to-auto clears only the targeted override")
    func perParameterReset() {
        let lens = Self.makeHC80Lens()
        var state = CameraControlState.auto(for: lens)
        _ = state.setManualAperture(8.0, for: lens)
        _ = state.setManualFocal(62)
        state.setManualExposure(shutterSeconds: 1.0 / 60.0, iso: 800)
        _ = state.setManualWhiteBalance(kelvin: 3200, tint: 5)
        #expect(state.hasManualOverrides)

        state.resetApertureToAuto(for: lens)
        #expect(!state.isApertureManual)
        #expect(state.aperture == lens.defaultAperture)
        #expect(state.isFocalLengthManual && state.isExposureManual && state.whiteBalanceMode == .manual)

        state.resetFocalToAuto(for: lens)
        #expect(!state.isFocalLengthManual)
        #expect(state.targetFocalLength35mm == lens.equivalentFocalLength35mm)
        #expect(state.isExposureManual && state.whiteBalanceMode == .manual)

        state.resetExposureToAuto()
        #expect(!state.isExposureManual)
        #expect(state.shutterSeconds == CameraControlState.defaultShutterSeconds)
        #expect(state.iso == CameraControlState.defaultISO)
        #expect(state.whiteBalanceMode == .manual)

        state.resetWhiteBalanceToAuto()
        #expect(state.whiteBalanceMode == .auto)
        #expect(state.whiteBalanceKelvin == CameraControlState.defaultWhiteBalanceKelvin)
        #expect(state.whiteBalanceTint == 0)
        #expect(!state.hasManualOverrides)
    }

    @Test("Reset-all restores Lens Auto and clearing every override")
    func resetAllToAuto() {
        let lens = Self.makeHC80Lens()
        var state = CameraControlState.auto(for: lens)
        _ = state.setManualAperture(11.0, for: lens)
        _ = state.setManualFocal(85)
        state.setManualExposure(shutterSeconds: 1.0 / 30.0, iso: 1600)
        _ = state.setManualWhiteBalance(kelvin: 3200, tint: -20)
        state.focusMode = .manual
        state.focusLensPosition = 0.4
        state.focusDistanceMeters = 2.5
        state.exposureBiasEV = -1.0

        state.resetAllToAuto(for: lens)
        #expect(state == CameraControlState.auto(for: lens))
        #expect(!state.hasManualOverrides)

        // Mounting a different lens also yields clean Auto state for that lens.
        var other = state
        let q28 = LensProfile(
            id: "leica_q_28_f17",
            displayName: "Leica Q 28mm F1.7",
            engravingLabel: "Q 28mm F1.7",
            format: .fullFrame,
            physicalFocalLengthMM: 28,
            physicalMinAperture: 1.7,
            equivalentFocalLength35mm: 28,
            equivalentMinAperture: 1.7,
            maxAperture: 16,
            defaultAperture: 1.7,
            aspectRatioGuide: "3:2",
            bladeCount: 9,
            opticalPSF: lens.opticalPSF,
            finishing: lens.finishing
        )
        other.mount(q28)
        #expect(other == CameraControlState.auto(for: q28))
        #expect(other.targetFocalLength35mm == 28)
        #expect(other.aperture == 1.7)
        #expect(!other.hasManualOverrides)
    }

    // MARK: - Parameter scales & dial labels

    @Test("Parameter scales expose the planned ranges and default detents")
    func parameterScales() {
        let lens = Self.makeHC80Lens()

        let aperture = ParameterScale.aperture(for: lens)
        #expect(aperture.values == [2.8, 4.0, 5.6, 8.0, 11.0, 16.0])
        #expect(aperture.labels == ["f/2.8", "f/4", "f/5.6", "f/8", "f/11", "f/16"])
        #expect(aperture.defaultIndex == 0)

        let q28 = ParameterScale.aperture(for: nil)
        #expect(q28.values.first == 0.95)
        #expect(q28.values.last == 16.0)

        #expect(ParameterScale.focal.count == 108)
        #expect(ParameterScale.focal.values.first == 13)
        #expect(ParameterScale.focal.values.last == 120)
        #expect(ParameterScale.focal.values[ParameterScale.focal.defaultIndex] == 51)
        #expect(ParameterScale.focal.index(nearestTo: 62) == 49)

        #expect(ParameterScale.shutter.count == 14)
        #expect(ParameterScale.shutter.labels[ParameterScale.shutter.defaultIndex] == "1/125")
        #expect(ParameterScale.shutter.labels.first == "1/8000")
        #expect(ParameterScale.shutter.labels.last == "1s")

        #expect(ParameterScale.iso.labels[ParameterScale.iso.defaultIndex] == "100")
        #expect(ParameterScale.iso.labels.first == "50")
        #expect(ParameterScale.iso.labels.last == "3200")

        #expect(ParameterScale.whiteBalance.values.first == 2500)
        #expect(ParameterScale.whiteBalance.values.last == 9000)
        #expect(ParameterScale.whiteBalance.values[ParameterScale.whiteBalance.defaultIndex] == 5500)

        #expect(ParameterScale.filmStock.count == FilmStockOption.allCases.count)
        #expect(ParameterScale.filmStock.count == 4)
        #expect(ParameterScale.filmStock.defaultIndex == 0)

        #expect(ParameterScale.scale(for: .aperture, lens: lens) == aperture)
        #expect(ParameterScale.scale(for: .filmStock, lens: lens) == ParameterScale.filmStock)
    }

    @Test("SF Mono readout formatting covers apertures, shutter, ISO, Kelvin, and focal length")
    func readoutFormatting() {
        #expect(ParameterScale.formatAperture(2.8) == "f/2.8")
        #expect(ParameterScale.formatAperture(4.0) == "f/4")
        #expect(ParameterScale.formatAperture(1.7) == "f/1.7")
        #expect(ParameterScale.formatAperture(16) == "f/16")
        #expect(ParameterScale.formatFocal(51) == "51mm")
        #expect(ParameterScale.formatFocal(93) == "93mm")
        #expect(ParameterScale.formatShutter(seconds: 1.0 / 125.0) == "1/125")
        #expect(ParameterScale.formatShutter(seconds: 1.0 / 8000.0) == "1/8000")
        #expect(ParameterScale.formatShutter(seconds: 1.0) == "1s")
        #expect(ParameterScale.formatShutter(seconds: 0) == "—")
        #expect(ParameterScale.formatISO(100) == "100")
        #expect(ParameterScale.formatISO(3200) == "3200")
        #expect(ParameterScale.formatKelvin(5600) == "5600K")
        #expect(ParameterScale.formatKelvin(3200) == "3200K")
    }

    @Test("Lens barrel dial names stay compact for all six launch profiles")
    func lensDialNames() {
        #expect(Self.makeHC80Lens().dialName == "HC 80")
        #expect(Self.makeHC80Lens().formatTag == "MF")

        let byID = Dictionary(uniqueKeysWithValues: LensProfileLoader.loadAll().map { ($0.id, $0) })
        if !byID.isEmpty {
            #expect(byID["leica_q_28_f17"]?.dialName == "Q 28")
            #expect(byID["hc_50_f35"]?.dialName == "HC 50")
            #expect(byID["leica_q3_43_f2"]?.dialName == "Q3 43")
            #expect(byID["hc_80_f28"]?.dialName == "HC 80")
            #expect(byID["batis_85_f18"]?.dialName == "Batis 85")
            #expect(byID["hc_150_f32"]?.dialName == "HC 150")
            #expect(byID["leica_q_28_f17"]?.formatTag == "FF")
            #expect(byID["batis_85_f18"]?.formatTag == "FF")
        }
    }

    @Test("Film stock roster cycles through the four planned stocks and wraps around")
    func filmStockRoster() {
        let options = FilmStockOption.allCases
        #expect(options.map(\.rawValue) == [
            "vision3_500t_2383",
            "vision3_250d_2383",
            "vision3_500t_3513",
            "archival_faded_print"
        ])
        #expect(FilmStockOption.default == .vision3_500T_2383)
        #expect(FilmStockOption.default.badge == "2383")
        #expect(FilmStockOption.vision3_500T_3513.badge == "3513")
        #expect(FilmStockOption.archivalFadedPrint.next == .vision3_500T_2383)
        #expect(FilmStockOption.vision3_500T_2383.next == .vision3_250D_2383)
    }

    @Test("Auto-zoom toast and frame guide modes format their HUD copy")
    func hudCopy() {
        let toast = AutoZoomToast(token: 3, focalLength35mm: 51)
        #expect(toast.message == "51mm · AUTO ZOOM")
        #expect(toast.id == 3)

        #expect(FrameGuideMode.allCases.map(\.menuLabel) == ["Lens Native", "4:3", "3:2", "1.85:1", "2.39:1"])
        #expect(FrameGuideMode.lensNative.shortLabel == "NATIVE")
        #expect(FrameGuideMode.ratio239.shortLabel == "2.39")
        #expect(ActiveParameterPopover.allCases.count == 6)
        #expect(!ActiveParameterPopover.filmStock.supportsManualAuto)
        #expect(ActiveParameterPopover.aperture.supportsManualAuto)
    }
}
