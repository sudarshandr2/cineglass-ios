import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Slice 9D verification suite:
/// 1. 4-mode rename & clean mode taxonomy + backward-compatible legacy decoding.
/// 2. Top-bar consolidated Format + Resolution picker with the strict 12MP default invariant and
///    `format:clamped` logging, plus viewfinder-frame stability.
/// 3. Floating A/M manual overlay: Auto ↔ Manual transitions, hardware ISO/shutter clamping on
///    lens switch, and individual / full reset-to-Auto.
/// 4. `PHAdjustmentData` vault: payload round-trip, `< 64 KB` budget, version mismatch handling
///    and graceful fallback when local vault sidecars are missing.
@Suite("Slice 9D mode rename, format picker, A/M manual overlay and PHAdjustmentData vault")
struct Stage9DTests {
    // MARK: - Fixtures

    private static let highResDimensions = [
        PhotoDimensions(width: 8064, height: 6048),
        PhotoDimensions(width: 5712, height: 4284),
        PhotoDimensions(width: 4032, height: 3024)
    ]

    private func makeMetadata(
        lensID: String = "hc_80_f28",
        aperture: Double = 2.8
    ) -> CaptureMetadata {
        CaptureMetadata(
            lensID: lensID,
            lensEngraving: "Hasselblad HC 80mm F2.8",
            exifFocalLength35mm: 51,
            hardwareZoomFactor: 1.0,
            aperture: aperture,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 9.2,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func makeFraming(aspect: AspectRatioOption = .ratio3x2) -> FramingGeometry {
        FramingGeometry(
            sensorSize: .init(width: 4032, height: 3024),
            deviceOrientation: .portrait,
            lensCropZoom: 51.0 / 24.0,
            aspectRatio: aspect,
            lensNativeGuide: "3:2"
        )
    }

    private func makePayloadMock(index: Int) -> CapturedFramePayload {
        CapturedFramePayload(
            rawDNGData: Data([0x49, 0x49, 0x2A, 0x00, UInt8(index)]),
            heifData: Data([0xFF, 0xD8, 0xFF, 0xE0, UInt8(index)]),
            depthMapData: nil,
            metadata: makeMetadata(),
            pixelWidth: 4032,
            pixelHeight: 3024
        )
    }

    private func makeLens(
        id: String,
        kind: PhysicalLensKind = .wide,
        focal: Double = 24,
        supported: [PhotoDimensions],
        minISO: Float = 25,
        maxISO: Float = 3200,
        minExposure: Double = 1.0 / 8000.0,
        maxExposure: Double = 1.0,
        bayer: Bool = true,
        proRAW: Bool = true
    ) -> PhysicalLensDescriptor {
        HardwareLensCatalog.makeDescriptor(
            id: id,
            kind: kind,
            nativeFocalLength35mm: focal,
            supportedMaxPhotoDimensions: supported,
            capabilities: PhysicalLensCapabilities(
                minISO: minISO,
                maxISO: maxISO,
                minExposureSeconds: minExposure,
                maxExposureSeconds: maxExposure,
                supportsCustomExposure: true,
                supportsCustomWhiteBalance: true,
                supportsLockedFocus: true,
                supportsBayerRAW: bayer,
                supportsAppleProRAW: proRAW,
                supportsDepthData: true
            )
        )
    }

    // MARK: - 1. 4-mode rename & legacy migration

    @Test("4-mode rename exposes the canonical taxonomy and decodes legacy persisted mode strings")
    func fourModeRenameAndLegacyMigration() throws {
        // Exact canonical taxonomy (PLAN.md: Process Zero / Native Film / ProRAW Max / Apple Max).
        #expect(CaptureProcessingMode.allCases.map(\.displayName) == [
            "Process Zero", "Native Film", "ProRAW Max", "Apple Max"
        ])
        #expect(CaptureProcessingMode.allCases.map(\.shortLabel) == [
            "PROCESS ZERO", "NATIVE FILM", "PRORAW MAX", "APPLE MAX"
        ])
        #expect(CaptureProcessingMode.allCases.map(\.badgeLabel) == [
            "LINEAR RAW", "FILM RAW", "APPLE PRORAW", "APPLE HEIF"
        ])
        // Renamed canonical persisted identifiers.
        #expect(CaptureProcessingMode.processZero.rawValue == "process-zero")
        #expect(CaptureProcessingMode.nativeFilm.rawValue == "native-film")
        #expect(CaptureProcessingMode.appleProRAW.rawValue == "proraw-max")
        #expect(CaptureProcessingMode.appleMaxProcessed.rawValue == "apple-max")

        // Encoding writes the renamed canonical raw value.
        let encoded = try JSONEncoder().encode(CaptureProcessingMode.appleProRAW)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"proraw-max\"")

        // Every legacy raw value (Stage 9A/9C), display name and short code decodes to the renamed
        // mode without failing or resetting to a default.
        let legacyPairs: [(String, CaptureProcessingMode)] = [
            ("processZero", .processZero),
            ("nativeFilm", .nativeFilm),
            ("appleProRAW", .appleProRAW),
            ("appleMaxProcessed", .appleMaxProcessed),
            ("process-zero", .processZero),
            ("native-film", .nativeFilm),
            ("proraw-max", .appleProRAW),
            ("apple-max", .appleMaxProcessed),
            ("Process Zero", .processZero),
            ("Native Film", .nativeFilm),
            ("ProRAW Max", .appleProRAW),
            ("Apple Max", .appleMaxProcessed)
        ]
        for (raw, expected) in legacyPairs {
            let json = Data("\"\(raw)\"".utf8)
            let decoded = try JSONDecoder().decode(CaptureProcessingMode.self, from: json)
            #expect(decoded == expected, "legacy mode \(raw) decoded as \(decoded)")
            #expect(CaptureProcessingMode.fromPersistedIdentifier(raw) == expected)
        }
        #expect(CaptureProcessingMode.fromPersistedIdentifier("not-a-mode") == nil)

        // Legacy persisted CaptureJobManifest JSON (old raw value) decodes cleanly.
        let manifest = CaptureJobManifest(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            mode: .appleMaxProcessed,
            metadata: makeMetadata(),
            pixelWidth: 4032,
            pixelHeight: 3024,
            framing: makeFraming()
        )
        let manifestData = try JSONEncoder().encode(manifest)
        let manifestString = String(decoding: manifestData, as: UTF8.self)
        #expect(manifestString.contains("\"apple-max\""))
        let legacyManifest = manifestString.replacingOccurrences(
            of: "\"apple-max\"",
            with: "\"appleMaxProcessed\""
        )
        let decodedManifest = try JSONDecoder().decode(CaptureJobManifest.self, from: Data(legacyManifest.utf8))
        #expect(decodedManifest.mode == .appleMaxProcessed)
        #expect(decodedManifest.id == manifest.id)

        // Saved Darkroom sessions: legacy mode string maps to the renamed mode, and legacy records
        // without a captureMode key still decode with `nil`.
        let record = DarkroomSessionRecord(
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383",
            captureMode: .appleProRAW,
            captureMetadata: makeMetadata(),
            sourceFormat: .dng,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let recordData = try JSONEncoder().encode(record)
        var object = try #require(JSONSerialization.jsonObject(with: recordData) as? [String: Any])
        #expect(object["captureMode"] as? String == "proraw-max")
        object["captureMode"] = "appleProRAW"
        let legacyRecordData = try JSONSerialization.data(withJSONObject: object)
        let legacyDecoded = try JSONDecoder().decode(DarkroomSessionRecord.self, from: legacyRecordData)
        #expect(legacyDecoded.captureMode == .appleProRAW)

        object.removeValue(forKey: "captureMode")
        let modeLessData = try JSONSerialization.data(withJSONObject: object)
        let modeLessDecoded = try JSONDecoder().decode(DarkroomSessionRecord.self, from: modeLessData)
        #expect(modeLessDecoded.captureMode == nil)
        #expect(modeLessDecoded.lensId == "hc_80_f28")
    }

    // MARK: - 2. Top-bar format picker

    @Test("Consolidated Format picker enforces the strict 12MP default and clamps with format:clamped")
    @MainActor
    func formatPickerStrict12MPAndClamping() async throws {
        // Pure transition resolver: format switch drops an explicit high-res request to 12MP.
        let supported = Self.highResDimensions
        let fromHigh = CaptureFormatTransition.resolve(
            format: .proRAW,
            previousResolution: .mp48,
            explicitResolution: nil,
            supported: supported,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        )
        #expect(fromHigh.mode == .appleProRAW)
        #expect(fromHigh.resolvedResolution == .mp12)
        #expect(fromHigh.wasClamped)
        let message = try #require(fromHigh.clampedLogMessage(reason: "format-picker"))
        #expect(message.contains("format:clamped requested=48MP resolved=12MP"))
        #expect(message.contains("reason=format-picker"))

        // Default (never explicitly upgraded) switches stay at 12MP with zero clamping noise.
        let clean = CaptureFormatTransition.resolve(
            format: .heif,
            previousResolution: .mp12,
            explicitResolution: nil,
            supported: supported,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        )
        #expect(clean.resolvedResolution == .mp12)
        #expect(!clean.wasClamped)
        #expect(clean.clampedLogMessage(reason: "format-picker") == nil)

        // Explicit 48MP is honoured only when the selected format + lens supports it.
        let kept = CaptureFormatTransition.resolve(
            format: .heif,
            previousResolution: .mp48,
            explicitResolution: .mp48,
            supported: supported,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        )
        #expect(kept.resolvedResolution == .mp48)
        #expect(!kept.wasClamped)

        // A lens without Apple ProRAW cannot run 48MP Native Film → falls back to the 12MP class.
        let rawNoProRAW = CaptureFormatTransition.resolve(
            format: .raw,
            previousResolution: .mp48,
            explicitResolution: .mp48,
            supported: supported,
            supportsBayerRAW: true,
            supportsAppleProRAW: false
        )
        #expect(rawNoProRAW.resolvedResolution == .mp12)
        #expect(rawNoProRAW.wasClamped)

        // A 24MP-only lens clamps an explicit 48MP HEIF request to 24MP.
        let lowResOnly = [
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 4032, height: 3024)
        ]
        let clamped24 = CaptureFormatTransition.resolve(
            format: .heif,
            previousResolution: .mp48,
            explicitResolution: .mp48,
            supported: lowResOnly,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        )
        #expect(clamped24.resolvedResolution == .mp24)
        #expect(clamped24.wasClamped)

        // Clamping never silently upgrades: an explicit 24MP request on a 12/48MP-only lens falls
        // back to 12MP (highest class at or below the request), never 48MP.
        let twelveOrFortyEight = [
            PhotoDimensions(width: 8064, height: 6048),
            PhotoDimensions(width: 4032, height: 3024)
        ]
        #expect(CaptureProcessingMode.nativeFilm.fallbackResolution(
            for: .mp24,
            supported: twelveOrFortyEight,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        ) == .mp12)
        let downClamped = CaptureFormatTransition.resolve(
            format: .raw,
            previousResolution: .mp24,
            explicitResolution: .mp24,
            supported: twelveOrFortyEight,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        )
        #expect(downClamped.resolvedResolution == .mp12)
        #expect(downClamped.wasClamped)

        // AppState: consolidated format picker & strict 12MP default across format/lens/stock/aspect.
        let state = AppState()
        #expect(state.captureMode == .nativeFilm)
        #expect(state.captureFormat == .raw)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
        #expect(state.captureFormatAccessibilityValue.contains("RAW format"))
        #expect(state.captureFormatAccessibilityValue.contains("12MP"))

        // Explicit 48MP HEIF selection.
        state.selectCaptureFormat(.heif)
        #expect(state.captureMode == .appleMaxProcessed)
        #expect(state.captureFormat == .heif)
        #expect(state.selectedResolution == .mp12)
        state.setCaptureResolution(.mp48)
        #expect(state.selectedResolution == .mp48)
        #expect(state.effectiveCaptureResolution == .mp48)

        // Switching format while at 48MP resets to the strict 12MP default (never carries above 12).
        state.selectCaptureFormat(.proRAW)
        #expect(state.captureMode == .appleProRAW)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
        let logText = AppSessionLogger.shared.logText(scope: .current)
        #expect(logText.contains("format:clamped requested=48MP resolved=12MP"))
        #expect(logText.contains("camera:format format=proraw"))

        // Switching format / lens / film stock / aspect ratio from 12MP never bumps above 12MP.
        state.setCaptureResolution(.mp12)
        state.setAspectRatio(.ratio16x9)
        state.setAspectRatio(.square)
        state.selectFilmStock(id: "kodak_portra_400")
        #expect(state.selectedResolution == .mp12)
        state.selectCaptureFormat(.linearRAW)
        #expect(state.captureMode == .processZero)
        #expect(state.selectedResolution == .mp12)
        state.selectCaptureFormat(.raw)
        state.setAspectRatio(.ratio3x2)
        #expect(state.selectedResolution == .mp12)

        // Lens switch: a 24MP-capable lens clamps an explicit 48MP ProRAW request to 24MP.
        state.selectCaptureFormat(.heif)
        state.setCaptureResolution(.mp48)
        let highOnlyLens = makeLens(
            id: "mock-24mp-wide",
            kind: .wide,
            focal: 24,
            supported: [
                PhotoDimensions(width: 5712, height: 4284),
                PhotoDimensions(width: 4032, height: 3024)
            ]
        )
        let fullLens = makeLens(
            id: "mock-48mp-wide",
            kind: .wide,
            focal: 24,
            supported: Self.highResDimensions
        )
        state.physicalLenses = [fullLens, highOnlyLens]
        state.activePhysicalLensID = fullLens.id
        state.selectPhysicalLens(highOnlyLens.id)
        #expect(state.selectedResolution == .mp24, "48MP request must clamp to the lens 24MP class")
        #expect(state.effectiveCaptureResolution == .mp24)
        #expect(AppSessionLogger.shared.logText(scope: .current).contains(
            "format:clamped requested=48MP resolved=24MP reason=lens"
        ))

        // Viewfinder frame stability: the consolidated Format picker lives strictly inside the top
        // deck while the FramingGeometry viewfinder rect starts below the top deck with the fixed
        // viewfinder gap — so opening the picker menu or changing format/resolution state can never
        // move the preview frame.
        let layout = ViewfinderLayoutMetrics(
            screenSize: CGSize(width: 440, height: 956),
            safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            viewfinderAspectRatio: 3.0 / 2.0
        )
        let framesBefore = layout.elementFrames
        state.selectCaptureFormat(.linearRAW)
        state.selectCaptureFormat(.heif)
        state.selectCaptureFormat(.raw)
        let layoutAfter = ViewfinderLayoutMetrics(
            screenSize: CGSize(width: 440, height: 956),
            safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            viewfinderAspectRatio: 3.0 / 2.0
        )
        #expect(framesBefore[.formatPickerPill] == layoutAfter.elementFrames[.formatPickerPill])
        #expect(framesBefore[.viewfinderWindow] == layoutAfter.elementFrames[.viewfinderWindow])
        #expect(layout.elementFrames[.viewfinderWindow] == layout.viewfinderRect)
        let picker = try #require(framesBefore[.formatPickerPill])
        #expect(picker.width >= 44 && picker.height >= 29)
        #expect(picker.minY >= layout.topBarRect.minY)
        #expect(picker.maxY <= layout.topBarRect.maxY + 0.01)
        #expect(picker.maxX <= layout.topBarRect.maxX + 0.01)
        #expect(!picker.intersects(layout.viewfinderRect), "format picker must not overlap the viewfinder")
        #expect(
            layout.viewfinderRect.minY >= layout.topBarRect.maxY + ViewfinderLayoutMetrics.viewfinderGap - 0.1,
            "viewfinder must stay strictly below the top deck / format picker"
        )
        // The manual overlay also never shifts the viewfinder rect (anchored in panelRegion).
        #expect(layout.manualOverlayRect.maxY <= layout.portraitDeckRect.minY + 0.01)
        #expect(layout.manualOverlayRect.minY >= layout.topBarRect.maxY)
        #expect(layout.manualOverlayRect.width > 100)
    }

    // MARK: - 3. Floating A/M manual overlay

    @Test("Floating A/M overlay clamps ISO/shutter to lens hardware limits and resets cleanly to Auto")
    @MainActor
    func floatingAMManualOverlayTransitionsAndClamping() async throws {
        // Pure hardware limit clamping.
        let limits = ManualExposureLimits(
            minISO: 50,
            maxISO: 1600,
            minShutterSeconds: 1.0 / 4000.0,
            maxShutterSeconds: 0.5
        )
        #expect(limits.clampedISO(6400) == 1600)
        #expect(limits.clampedISO(10) == 50)
        #expect(limits.clampedISO(.nan) == 100)
        #expect(limits.clampedShutterSeconds(1.0) == 0.5)
        #expect(abs(limits.clampedShutterSeconds(1.0 / 8000.0) - 1.0 / 4000.0) < 1e-9)
        #expect(limits.clampedShutterSeconds(.infinity) <= 0.5 && limits.clampedShutterSeconds(.infinity) >= 1.0 / 4000.0)

        let lensA = makeLens(
            id: "mock-lens-a",
            focal: 13,
            supported: Self.highResDimensions,
            minISO: 50,
            maxISO: 1600,
            minExposure: 1.0 / 4000.0,
            maxExposure: 0.5
        )
        let lensB = makeLens(
            id: "mock-lens-b",
            kind: .telephoto,
            focal: 100,
            supported: Self.highResDimensions,
            minISO: 25,
            maxISO: 6400,
            minExposure: 1.0 / 8000.0,
            maxExposure: 2.0
        )

        let state = AppState()
        state.physicalLenses = [lensA, lensB]
        state.activePhysicalLensID = lensA.id
        #expect(!state.isManualModeEnabled)
        #expect(state.manualExposureLimits.maxISO == 1600)

        // A → M: enters manual mode, locks exposure to hardware limits and logs camera:manual-mode.
        state.setManualModeEnabled(true)
        #expect(state.isManualModeEnabled)
        #expect(state.controlState.isExposureManual)
        #expect(state.controlState.iso >= 50 && state.controlState.iso <= 1600)
        #expect(state.controlState.shutterSeconds >= 1.0 / 4000.0 && state.controlState.shutterSeconds <= 0.5)
        var log = AppSessionLogger.shared.logText(scope: .current)
        #expect(log.contains("camera:manual-mode enabled=true"))
        #expect(log.contains("wb="))
        #expect(log.contains("focus="))

        // Requesting out-of-range ISO / shutter clamps to lens A's hardware range.
        state.setManualISO(6400)
        state.setManualShutterSeconds(1.0)
        #expect(state.controlState.iso == 1600)
        #expect(state.controlState.shutterSeconds == 0.5)

        // Switching physical lenses in M re-clamps to the new lens range. Lens B is wider so the
        // 1600 / 0.5 values survive; then values valid only on lens B must clamp back on lens A.
        state.selectPhysicalLens(lensB.id)
        state.setManualISO(6400)
        state.setManualShutterSeconds(1.0)
        #expect(state.controlState.iso == 6400)
        #expect(state.controlState.shutterSeconds == 1.0)
        state.selectPhysicalLens(lensA.id)
        #expect(state.controlState.iso == 1600, "lens switch must re-clamp ISO to the narrower lens")
        #expect(state.controlState.shutterSeconds == 0.5, "lens switch must re-clamp shutter to the narrower lens")
        log = AppSessionLogger.shared.logText(scope: .current)
        #expect(log.contains("camera:manual-clamp reason=lens"))
        #expect(log.contains("iso=6400->1600"))

        // Individual resets unlock CameraActor back to auto; once exposure, WB and focus are all
        // auto the overlay flag drops out of Manual mode and logs.
        state.setManualWhiteBalance(kelvin: 7000)
        state.setManualFocus(lensPosition: 0.5)
        #expect(state.controlState.whiteBalanceMode == .manual)
        #expect(state.controlState.focusMode == .manual)
        state.resetParameterToAuto(.iso)
        #expect(!state.controlState.isExposureManual)
        #expect(state.isManualModeEnabled, "WB and focus are still manual")
        // A lens switch / hardware refresh while exposure is Auto must never silently re-lock it.
        let isoAfterAutoReset = state.controlState.iso
        state.selectPhysicalLens(lensB.id)
        #expect(!state.controlState.isExposureManual, "auto exposure must not re-lock on lens switch")
        state.selectPhysicalLens(lensA.id)
        #expect(!state.controlState.isExposureManual)
        #expect(state.controlState.iso == isoAfterAutoReset)
        state.resetParameterToAuto(.whiteBalance)
        #expect(state.controlState.whiteBalanceMode == .auto)
        #expect(state.isManualModeEnabled, "focus is still manual")
        state.resetFocusToAuto()
        #expect(state.controlState.focusMode == .auto)
        #expect(!state.isManualModeEnabled, "all manual controls reset → back to A")
        log = AppSessionLogger.shared.logText(scope: .current)
        #expect(log.contains("camera:manual-mode enabled=false"))

        // M → A toggle also releases everything back to Auto cleanly.
        state.setManualModeEnabled(true)
        #expect(state.isManualModeEnabled)
        state.setManualModeEnabled(false)
        #expect(!state.isManualModeEnabled)
        #expect(!state.controlState.isExposureManual)
        #expect(state.controlState.whiteBalanceMode == .auto)
        #expect(state.controlState.focusMode == .auto)
        #expect(compactLogCount(of: "camera:manual-mode enabled=false", in: AppSessionLogger.shared.logText(scope: .current)) >= 2)
    }

    private func compactLogCount(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    // MARK: - 4. PHAdjustmentData vault

    @Test("PHAdjustmentData payload round-trips under 64 KB, rejects version mismatches and falls back when sidecars are missing")
    @MainActor
    func adjustmentVaultRoundTripBudgetAndFallback() async throws {
        let sessionID = UUID()
        let payload = CineGlassAdjustmentPayload(
            sessionID: sessionID.uuidString,
            captureMode: .nativeFilm,
            lensID: "leica_q_28_f17",
            aperture: 1.7,
            filmStockID: "vision3_500t_2383",
            printEmulation: "Kodak 2383",
            pipelineMode: .cinemaFull,
            filmLab: FilmLabSettings(),
            framing: makeFraming(aspect: .ratio3x2),
            focusPoint: FocusPointRecord(x: 0.4, y: 0.35),
            focusDistanceMeters: 2.4,
            aspectRatio: .ratio3x2,
            captureOrientation: .portrait,
            targetFocalLengthMm: 28,
            physicalCameraBaseFocalMm: 24,
            cropZoomFactor: 28.0 / 24.0,
            sidecars: .rawAndDepth,
            capturedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let encoded = try CineGlassAdjustmentCodec.encode(payload)
        #expect(!encoded.isEmpty)
        #expect(encoded.count < CineGlassAdjustmentPayload.maximumEncodedBytes)
        #expect(encoded.count < 4096, "compact JSON only — heavy RAW/depth binaries are never embedded")

        let decoded = CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion,
            data: encoded
        )
        #expect(decoded == .restored(payload))
        #expect(decoded.restoredPayload?.captureMode == .nativeFilm)
        #expect(decoded.restoredPayload?.framing.normalizedCropRect == payload.framing.normalizedCropRect)
        #expect(decoded.restoredPayload?.sidecars == .rawAndDepth)

        // canHandle gate matches the Photos `PHContentEditingInputRequestOptions` contract.
        #expect(CineGlassAdjustmentCodec.canHandle(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion
        ))
        #expect(!CineGlassAdjustmentCodec.canHandle(
            formatIdentifier: "com.apple.photos.filter",
            formatVersion: "1.0"
        ))
        #expect(!CineGlassAdjustmentCodec.canHandle(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: "2.0"
        ))

        // Missing / foreign / version mismatch / malformed handling — never crashes or throws.
        #expect(CineGlassAdjustmentCodec.decode(formatIdentifier: nil, formatVersion: nil, data: nil) == .missing)
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: "com.other.editor",
            formatVersion: "1.0",
            data: encoded
        ) == .unrecognizedFormat("com.other.editor"))
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: "2.0",
            data: encoded
        ) == .unsupportedVersion("2.0"))
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: nil,
            data: encoded
        ) == .unsupportedVersion("unknown"))
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion,
            data: Data("not json".utf8)
        ) == .invalidData)
        // Oversized payload rejects cleanly (budget enforced).
        let oversized = Data(repeating: 0x20, count: CineGlassAdjustmentPayload.maximumEncodedBytes + 1)
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion,
            data: oversized
        ) == .invalidData)
        // Inner payload version mismatch is rejected even when the outer wrapper claims 1.0.
        var stale = payload
        stale.formatVersion = "2.0"
        let staleData = try CineGlassAdjustmentCodec.encode(stale)
        #expect(CineGlassAdjustmentCodec.decode(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion,
            data: staleData
        ) == .unsupportedVersion("2.0"))

        // Vault sidecars: RAW + depth availability resolves from the real managed session store,
        // and purged local sidecars report `.none` so restoration falls back to the Photos base.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage9DVault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root, maxSessions: 4, maxTotalBytes: 64 * 1024 * 1024)
        let record = try await store.saveCaptureSession(
            payload: makePayloadMock(index: 1),
            depthMap: nil,
            previewJPEGData: nil,
            lensId: "leica_q_28_f17",
            aperture: 1.7,
            filmStockId: "vision3_500t_2383",
            captureMode: .nativeFilm
        )
        #expect(record.captureMode == .nativeFilm)
        let rawOnlySidecars = await store.sidecarAvailability(for: record.id)
        #expect(rawOnlySidecars == .raw)

        let depth = MetricDepthMap(
            width: 4,
            height: 3,
            inverseDepth: [Float](repeating: 1.0, count: 12),
            focalLengthPx: 1000,
            source: .heuristicFallback
        )
        try await store.storeDepthMap(id: record.id, depthMap: depth)
        let rawAndDepthSidecars = await store.sidecarAvailability(for: record.id)
        #expect(rawAndDepthSidecars == .rawAndDepth)
        let loaded = try await store.loadSession(id: record.id)
        #expect(loaded.record.captureMode == .nativeFilm)
        #expect(loaded.depthMap != nil)

        // The Photos asset link persists on the session record so a Darkroom export re-edits that
        // exact Photos asset in place instead of creating a duplicate.
        let linked = try await store.setPhotosAssetIdentifier(id: record.id, assetIdentifier: "PHAsset-LOCAL-123")
        #expect(linked.photosAssetIdentifier == "PHAsset-LOCAL-123")
        let relinked = try await store.loadSession(id: record.id)
        #expect(relinked.record.photosAssetIdentifier == "PHAsset-LOCAL-123")

        // Purge the vault session → sidecars missing; re-importing the Photos base image still
        // restores the CineGlass look (lens / aperture / stock / framing / mode).
        try await store.deleteSession(id: record.id)
        let purgedSidecars = await store.sidecarAvailability(for: record.id)
        #expect(purgedSidecars == .none)
        await #expect(throws: DarkroomSessionStoreError.self) {
            _ = try await store.loadSession(id: record.id)
        }

        let baseJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])
        let fallbackRecord = try await store.importPhotoSession(
            imageData: baseJPEG,
            metadata: makeMetadata(),
            lensId: payload.lensID,
            aperture: payload.aperture,
            filmStockId: payload.filmStockID,
            labTimingOverrides: payload.filmLab.toOverrides(),
            pipelineMode: payload.pipelineMode,
            pixelWidth: 4032,
            pixelHeight: 3024,
            targetFocalLengthMm: payload.targetFocalLengthMm,
            physicalCameraBaseFocalMm: payload.physicalCameraBaseFocalMm,
            cropZoomFactor: payload.cropZoomFactor,
            aspectRatio: payload.aspectRatio,
            captureOrientation: payload.captureOrientation,
            focusPoint: payload.focusPoint,
            captureMode: payload.captureMode
        )
        #expect(fallbackRecord.lensId == "leica_q_28_f17")
        #expect(abs(fallbackRecord.aperture - 1.7) < 1e-6)
        #expect(fallbackRecord.filmStockId == "vision3_500t_2383")
        #expect(fallbackRecord.captureMode == .nativeFilm)
        #expect(fallbackRecord.aspectRatio == .ratio3x2)
        #expect(fallbackRecord.focusPoint == payload.focusPoint)
        let fallbackSidecars = await store.sidecarAvailability(for: fallbackRecord.id)
        #expect(fallbackSidecars == .none)

        // Darkroom launch snapshot carries the capture mode into the metadata pill immediately.
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))
        let darkroom = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        darkroom.applyLaunchSnapshot(
            DarkroomLaunchSnapshot(
                lensId: "leica_q_28_f17",
                aperture: 1.7,
                filmStockId: "vision3_500t_2383",
                pipelineMode: .cinemaFull,
                aspectRatio: .ratio3x2,
                filmLab: FilmLabSettings(),
                exportOrientation: .portrait,
                targetFocalLengthMm: 28,
                physicalCameraBaseFocalMm: 24,
                cropZoomFactor: 28.0 / 24.0,
                lensNativeGuide: "3:2",
                captureMode: .appleProRAW
            )
        )
        #expect(darkroom.captureMode == .appleProRAW)
    }

    // MARK: - 5. Stage 9D-Fix-1: PhotoKit canonical resource order + JPEG edit payload + real id

    @Test("PhotoKit plan keeps processed HEIF `.photo` first and DNG `.alternatePhoto` second; real asset ids never collapse to unknown")
    func photoKitCanonicalResourceOrderAndIdentifiers() throws {
        let jpeg = try #require(Self.tinyImageData(type: .jpeg))
        let tiffDNG = try #require(Self.tinyImageData(type: .tiff))
        let fixtureDims = PhotoKitPixelDimensions(width: 96, height: 64)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: jpeg) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.isValidDNGContainer(tiffDNG))
        #expect(PhotoKitSaver.imagePixelDimensions(for: tiffDNG) == fixtureDims)

        // Even with rawIsPrimary == true (ProRAW Max), Photos' canonical order is processed
        // image `.photo` first and DNG `.alternatePhoto` second — never DNG primary + HEIF alt.
        for rawIsPrimary in [false, true] {
            let plan = try #require(PhotoKitSaver.savePlan(
                encodedData: jpeg,
                rawDNGData: tiffDNG,
                rawIsPrimary: rawIsPrimary,
                timestamp: Date(timeIntervalSince1970: 1_700_000_200)
            ))
            #expect(plan.isPaired)
            #expect(plan.resources.count == 2)
            #expect(plan.resources[0].kind == .photo)
            #expect(plan.resources[0].uniformTypeIdentifier == UTType.jpeg.identifier)
            #expect(plan.resources[0].originalFilename.hasSuffix(".jpg"))
            #expect(plan.resources[1].kind == .alternatePhoto)
            #expect(plan.resources[1].uniformTypeIdentifier == UTType.dng.identifier)
            #expect(plan.resources[1].uniformTypeIdentifier == "com.adobe.raw-image")
            #expect(plan.resources[1].originalFilename.hasSuffix(".dng"))
        }

        // Step A actual resource assembly (`performAdjustedSave` calls this helper): processed
        // base image `.photo` first, DNG `.alternatePhoto` second.
        let baseResources = PhotoKitSaver.baseAssetResourcePlan(
            renderedData: jpeg,
            originalBaseData: jpeg,
            rawDNGData: tiffDNG,
            timestamp: Date(timeIntervalSince1970: 1_700_000_200)
        )
        #expect(baseResources.count == 2)
        #expect(baseResources[0].kind == .photo)
        #expect(baseResources[0].uniformTypeIdentifier == UTType.jpeg.identifier)
        #expect(baseResources[1].kind == .alternatePhoto)
        #expect(baseResources[1].uniformTypeIdentifier == UTType.dng.identifier)

        // When ImageIO can encode HEIC (Simulator / device), verify the HEIC `.photo` + DNG
        // `.alternatePhoto` pair explicitly.
        if let heic = Self.tinyImageData(type: .heic),
           PhotoKitSaver.encodedUniformTypeIdentifier(for: heic) == UTType.heic.identifier {
            let heicPlan = try #require(PhotoKitSaver.savePlan(
                encodedData: heic,
                rawDNGData: tiffDNG,
                rawIsPrimary: true
            ))
            #expect(heicPlan.resources.first?.kind == .photo)
            #expect(heicPlan.resources.first?.uniformTypeIdentifier == UTType.heic.identifier)
            #expect(heicPlan.resources.last?.kind == .alternatePhoto)
            #expect(heicPlan.resources.last?.uniformTypeIdentifier == UTType.dng.identifier)
            let heicBase = PhotoKitSaver.baseAssetResourcePlan(
                renderedData: heic,
                originalBaseData: heic,
                rawDNGData: tiffDNG
            )
            #expect(heicBase.first?.kind == .photo)
            #expect(heicBase.first?.uniformTypeIdentifier == UTType.heic.identifier)
            #expect(heicBase.last?.kind == .alternatePhoto)
            #expect(heicBase.last?.uniformTypeIdentifier == UTType.dng.identifier)
        }

        // Real `localIdentifier` validation: missing / empty / sentinel "unknown" never persist.
        let realIdentifier = try PhotoKitSaver.validatedAssetIdentifier("PHAsset-LOCAL-REAL-123")
        #expect(realIdentifier == "PHAsset-LOCAL-REAL-123")
        #expect(throws: PhotoKitSaveError.self) {
            _ = try PhotoKitSaver.validatedAssetIdentifier(nil)
        }
        #expect(throws: PhotoKitSaveError.self) {
            _ = try PhotoKitSaver.validatedAssetIdentifier("unknown")
        }
        #expect(throws: PhotoKitSaveError.self) {
            _ = try PhotoKitSaver.validatedAssetIdentifier("   ")
        }
    }

    @Test("baseAssetResourcePlan never selects a DNG base over rendered output and only pairs dimension-matched RAW")
    func baseAssetResourcePlanRejectsMismatchedAndDuplicateDNG() throws {
        let rendered = try #require(Self.tinyImageData(type: .jpeg, width: 96, height: 64))
        let matchedDNG = try #require(Self.tinyImageData(type: .tiff, width: 96, height: 64))
        let mismatchedDNG = try #require(Self.tinyImageData(type: .tiff, width: 48, height: 32))
        #expect(PhotoKitSaver.isValidDNGContainer(matchedDNG))
        #expect(PhotoKitSaver.isValidDNGContainer(mismatchedDNG))

        // A DNG passed as originalBaseData is never chosen as the base `.photo` while rendered
        // output exists (no DNG `.photo` + duplicate DNG `.alternatePhoto`).
        let dngAsBase = PhotoKitSaver.baseAssetResourcePlan(
            renderedData: rendered,
            originalBaseData: mismatchedDNG,
            rawDNGData: mismatchedDNG,
            timestamp: Date(timeIntervalSince1970: 1_700_000_300)
        )
        #expect(dngAsBase.count == 1)
        #expect(dngAsBase.first?.kind == .photo)
        #expect(dngAsBase.first?.uniformTypeIdentifier == UTType.jpeg.identifier)
        #expect(dngAsBase.allSatisfy { $0.uniformTypeIdentifier != UTType.dng.identifier })

        // Mismatched dimensions: RAW is neither `.alternatePhoto` nor a second Photos tile.
        let mismatched = PhotoKitSaver.baseAssetResourcePlan(
            renderedData: rendered,
            originalBaseData: rendered,
            rawDNGData: mismatchedDNG,
            timestamp: Date(timeIntervalSince1970: 1_700_000_300)
        )
        #expect(mismatched.count == 1)
        #expect(mismatched.first?.kind == .photo)
        #expect(mismatched.first?.uniformTypeIdentifier == UTType.jpeg.identifier)
        #expect(!mismatched.contains { $0.kind == .alternatePhoto })
        #expect(!mismatched.contains { $0.uniformTypeIdentifier == UTType.dng.identifier })

        // Dimension-matched rendered + RAW still attaches exactly one `.alternatePhoto` DNG.
        let paired = PhotoKitSaver.baseAssetResourcePlan(
            renderedData: rendered,
            originalBaseData: rendered,
            rawDNGData: matchedDNG,
            timestamp: Date(timeIntervalSince1970: 1_700_000_300)
        )
        #expect(paired.count == 2)
        #expect(paired.first?.kind == .photo)
        #expect(paired.first?.uniformTypeIdentifier == UTType.jpeg.identifier)
        #expect(paired.last?.kind == .alternatePhoto)
        #expect(paired.last?.uniformTypeIdentifier == UTType.dng.identifier)

        // DNG-only payload: one `.photo` DNG, never a duplicate `.alternatePhoto` copy.
        let dngOnly = PhotoKitSaver.baseAssetResourcePlan(
            renderedData: nil,
            originalBaseData: matchedDNG,
            rawDNGData: matchedDNG,
            timestamp: Date(timeIntervalSince1970: 1_700_000_300)
        )
        #expect(dngOnly.count == 1)
        #expect(dngOnly.first?.kind == .photo)
        #expect(dngOnly.first?.uniformTypeIdentifier == UTType.dng.identifier)
    }

    @Test("PhotoKit vault persists the real linked asset localIdentifier on the session record")
    @MainActor
    func photoKitVaultPersistsRealIdentifier() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage9DFix1Vault-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 4)
        let record = try await store.saveCaptureSession(
            payload: makePayloadMock(index: 7),
            depthMap: nil,
            previewJPEGData: nil,
            lensId: "laowa_12_f28_zerod",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383",
            captureMode: .nativeFilm
        )
        let realID = try PhotoKitSaver.validatedAssetIdentifier("PHAsset-REAL-LOCAL-135719")
        #expect(realID == "PHAsset-REAL-LOCAL-135719")
        #expect(realID != "unknown")
        let linked = try await store.setPhotosAssetIdentifier(id: record.id, assetIdentifier: realID)
        #expect(linked.photosAssetIdentifier == realID)
        let reloaded = try await store.loadSession(id: record.id)
        #expect(reloaded.record.photosAssetIdentifier == realID)
        #expect(reloaded.record.photosAssetIdentifier != "unknown")
        // The store rejects empty / sentinel "unknown" identifiers at its boundary.
        await #expect(throws: DarkroomSessionStoreError.self) {
            _ = try await store.setPhotosAssetIdentifier(id: record.id, assetIdentifier: "unknown")
        }
        await #expect(throws: DarkroomSessionStoreError.self) {
            _ = try await store.setPhotosAssetIdentifier(id: record.id, assetIdentifier: "   ")
        }
        let stillLinked = try await store.loadSession(id: record.id)
        #expect(stillLinked.record.photosAssetIdentifier == realID)
        let readBack = await store.photosAssetIdentifier(for: record.id)
        #expect(readBack == realID)
    }

    @Test("PhotoKit rendered content-editing payload is JPEG with preserved dimensions and CineGlass EXIF")
    func photoKitEditPayloadIsJPEG() throws {
        let jpeg = try #require(Self.tinyImageData(type: .jpeg))
        let fixtureDims = PhotoKitPixelDimensions(width: 96, height: 64)
        let fromJPEG = try PhotoKitSaver.makeEditJPEGData(from: jpeg)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: fromJPEG) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.imagePixelDimensions(for: fromJPEG) == fixtureDims)

        if let heic = Self.tinyImageData(type: .heic),
           PhotoKitSaver.encodedUniformTypeIdentifier(for: heic) == UTType.heic.identifier {
            let transcoded = try PhotoKitSaver.makeEditJPEGData(from: heic)
            #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: transcoded) == UTType.jpeg.identifier)
            #expect(PhotoKitSaver.imagePixelDimensions(for: transcoded) == fixtureDims)
        }

        // Direct Display P3 JPEG encode helper (used by Darkroom export) embeds JPEG + metadata.
        let rgb = [Float](repeating: 0.42, count: 4 * 4 * 3)
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: rgb, width: 4, height: 4)
        let tag = FilmExifTag(
            lensId: "laowa_12_f28_zerod",
            filmStockId: "vision3_500t_2383",
            printStock: "2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "Optical23+FilmV2"
        )
        let exported = try PhotoKitSaver.encodeJPEGWithMetadata(image, metadata: makeMetadata(), filmTag: tag)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: exported) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.imagePixelDimensions(for: exported) == PhotoKitPixelDimensions(width: 4, height: 4))
    }

    // MARK: - 6. Stage 9D-Fix-1: camera explicit 24/48MP dimensions, export cap & 4:3 framing

    @Test("Camera 12/24/48MP target CMVideoDimensions match supported frames; 48MP export cap >= 8064 and 4:3 stays uncropped")
    func cameraHighResolutionDimensionsExportCapAndFullFrameCrop() throws {
        let supported = Self.highResDimensions
        let d48 = try #require(CameraActor.targetPhotoDimensions(for: .mp48, supported: supported))
        #expect(d48.width == 8064 && d48.height == 6048)
        let d24 = try #require(CameraActor.targetPhotoDimensions(for: .mp24, supported: supported))
        #expect(d24.width == 5712 && d24.height == 4284)
        let d12 = try #require(CameraActor.targetPhotoDimensions(for: .mp12, supported: supported))
        #expect(d12.width == 4032 && d12.height == 3024)

        let cm48 = try #require(CameraActor.targetCMVideoDimensions(for: .mp48, supported: supported))
        #expect(cm48.width == 8064 && cm48.height == 6048)
        let cm24 = try #require(CameraActor.targetCMVideoDimensions(for: .mp24, supported: supported))
        #expect(cm24.width == 5712 && cm24.height == 4284)
        let cm12 = try #require(CameraActor.targetCMVideoDimensions(for: .mp12, supported: supported))
        #expect(cm12.width == 4032 && cm12.height == 3024)

        // A 12MP-only lens cannot honour explicit 24 / 48MP: no target (settings clamp cleanly).
        let twelveOnly = [PhotoDimensions(width: 4032, height: 3024)]
        #expect(CameraActor.targetPhotoDimensions(for: .mp24, supported: twelveOnly) == nil)
        #expect(CameraActor.targetPhotoDimensions(for: .mp48, supported: twelveOnly) == nil)
        #expect(CameraActor.targetCMVideoDimensions(for: .mp48, supported: twelveOnly) == nil)

        // 48MP 4:3 export fits the raised cap (>= 8064 px) without re-introducing a 12MP cap.
        #expect(MemoryBudgetMonitor.fullExportWorkingLongEdge(totalPhysicalBytes: 12_000_000_000) >= 8064)
        #expect(MasterRenderCoordinator.fullExportWorkingLongEdge(totalPhysicalBytes: 12_000_000_000) >= 8064)

        // 4:3 (full sensor) exports full uncropped 3024×4032 / 6048×8064 portrait frames.
        let full12 = FramingGeometry(
            sensorSize: .init(width: 4032, height: 3024),
            deviceOrientation: .portrait,
            lensCropZoom: 1.0,
            aspectRatio: 4.0 / 3.0
        )
        #expect(abs(full12.normalizedOriginX) < 1e-9 && abs(full12.normalizedOriginY) < 1e-9)
        #expect(abs(full12.normalizedWidth - 1.0) < 1e-9 && abs(full12.normalizedHeight - 1.0) < 1e-9)
        #expect(full12.outputWidth == 3024 && full12.outputHeight == 4032)
        let full48 = FramingGeometry(
            sensorSize: .init(width: 8064, height: 6048),
            deviceOrientation: .portrait,
            lensCropZoom: 1.0,
            aspectRatio: 4.0 / 3.0
        )
        #expect(abs(full48.normalizedOriginX) < 1e-9 && abs(full48.normalizedOriginY) < 1e-9)
        #expect(abs(full48.normalizedWidth - 1.0) < 1e-9 && abs(full48.normalizedHeight - 1.0) < 1e-9)
        #expect(full48.outputWidth == 6048 && full48.outputHeight == 8064)

        // 3:2 crops the 4:3 sensor cleanly (centered horizontal trim, full height kept).
        let crop32_48 = FramingGeometry(
            sensorSize: .init(width: 8064, height: 6048),
            deviceOrientation: .portrait,
            lensCropZoom: 1.0,
            aspectRatio: 3.0 / 2.0
        )
        #expect(crop32_48.outputWidth == 5376 && crop32_48.outputHeight == 8064)
        #expect(abs(crop32_48.normalizedHeight - 1.0) < 1e-9)
        #expect(abs(crop32_48.normalizedWidth - 8.0 / 9.0) < 1e-6)
        #expect(abs(crop32_48.normalizedOriginX - 1.0 / 18.0) < 1e-6)
        let crop32_12 = FramingGeometry(
            sensorSize: .init(width: 4032, height: 3024),
            deviceOrientation: .portrait,
            lensCropZoom: 1.0,
            aspectRatio: 3.0 / 2.0
        )
        #expect(crop32_12.outputWidth == 2688 && crop32_12.outputHeight == 4032)
    }

    // MARK: - 7. Stage 9D-Fix-1: RAW linear-sRGB transfer (zero double-linearization)

    @Test("RawDemosaic neutral decode stays linear without a second EOTF; display-referred fallback inverse-EOTFs exactly once and never applies x8")
    func rawDemosaicLinearSRGBTransferNeverDoubleLinearizes() throws {
        let neutralReport = NeutralFilterReport(
            boostAmount: 0,
            boostShadowAmount: 0,
            localToneMapAmount: 0,
            localToneMapSupported: true,
            appliedExposureStops: -3,
            appliedBaselineExposure: 0,
            transfer: .sceneLinear,
            linearScale: 8
        )
        // Confirmed-neutral (boost/boostShadow/localToneMap all zero) is scene-linear RGBAh.
        #expect(RawDemosaic.transferForLinearRGBAh(neutralReport) == .sceneLinear)

        let displayReport = NeutralFilterReport(
            boostAmount: 1.0,
            boostShadowAmount: 1.0,
            localToneMapAmount: 1.0,
            localToneMapSupported: true,
            appliedExposureStops: 0,
            appliedBaselineExposure: 0,
            transfer: .displayReferredInverseSRGB,
            linearScale: 1.0
        )
        // Any un-neutralized look control means Apple's display-referred rendering is active;
        // the decoder linearizes it exactly once instead of treating gamma-encoded pixels as
        // scene-linear (which produced the milky lifted-shadow Bayer output).
        #expect(RawDemosaic.transferForLinearRGBAh(displayReport) == .displayReferredInverseSRGB)

        guard let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB),
              let linearDestination = RawDemosaic.renderDestinationColorSpace(for: .sceneLinear),
              let sRGBDestination = RawDemosaic.renderDestinationColorSpace(for: .displayReferredInverseSRGB) else {
            throw CocoaError(.featureUnsupported)
        }
        #expect(linearDestination.name == CGColorSpace.linearSRGB)
        #expect(sRGBDestination.name == CGColorSpace.sRGB)
        // Real Core Image color management: 50% sRGB (≈0.216 linear, NOT 0.5 and NOT 0.033).
        let halfSRGB = try PhotoKitSaver.makeSRGBImage(fromRGB: [0.5, 0.5, 0.5], width: 1, height: 1)
        let source = CIImage(cgImage: halfSRGB)
        let contextOptions: [CIContextOption: Any] = [
            .workingColorSpace: linearSpace,
            .outputColorSpace: linearSpace
        ]
        let context = CIContext(options: contextOptions)
        var bits = [UInt16](repeating: 0, count: 4)
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        bits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(
                source,
                toBitmap: base,
                rowBytes: 8,
                bounds: bounds,
                format: .RGBAh,
                colorSpace: linearDestination
            )
        }
        let renderedLinear = Float(Float16(bitPattern: bits[0]))
        #expect(abs(renderedLinear - 0.216) < 0.01, "CIContext linear sRGB RGBAh \(renderedLinear)")
        #expect(renderedLinear > 0.15, "already-linear sample must not be crushed by an extra EOTF")

        // The decoder's post-render conversion leaves a confirmed scene-linear RGBAh sample intact.
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(
            &bits,
            pixelCount: 1,
            transfer: RawDemosaic.transferForLinearRGBAh(neutralReport),
            linearScale: 1.0
        )
        let finalLinear = Float(Float16(bitPattern: bits[0]))
        #expect(abs(finalLinear - renderedLinear) < 2e-3, "post-render linear \(finalLinear) vs \(renderedLinear)")

        // Display-referred fallback end-to-end render+convert pair: rendering the same sRGB source
        // into the sRGB destination keeps the gamma-encoded 0.5, then one inverse EOTF gives the
        // same ≈0.214 linear light as the scene-linear path — never a second EOTF (~0.038) and
        // never linearScale 8 amplification.
        var displayBits = [UInt16](repeating: 0, count: 4)
        displayBits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(
                source,
                toBitmap: base,
                rowBytes: 8,
                bounds: bounds,
                format: .RGBAh,
                colorSpace: sRGBDestination
            )
        }
        let displayEncoded = Float(Float16(bitPattern: displayBits[0]))
        #expect(abs(displayEncoded - 0.5) < 0.01, "sRGB destination gamma-encoded 0.5: \(displayEncoded)")
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(
            &displayBits,
            pixelCount: 1,
            transfer: RawDemosaic.transferForLinearRGBAh(displayReport),
            linearScale: 8.0
        )
        let fallbackLinear = Float(Float16(bitPattern: displayBits[0]))
        #expect(abs(fallbackLinear - RawDemosaic.srgbEOTF(0.5)) < 2e-3, "single inverse EOTF \(fallbackLinear)")
        #expect(abs(fallbackLinear - renderedLinear) < 0.01, "render+convert parity \(fallbackLinear) vs \(renderedLinear)")
        #expect(fallbackLinear > 0.18 && fallbackLinear < 0.25, "no double gamma / no x8 pedestal: \(fallbackLinear)")
    }

    // MARK: - 7b. Stage 9D-Fix-1b: iOS 27.0.1 CIRAWFilter selector-omission guard

    @Test("RAWFilterAccess skips missing CIRAWFilter selectors without crashing and reports applied/skipped keys")
    func rawFilterAccessSkipsMissingSelectors() {
        let stub = PartialRAWFilterStub()
        var access = RawDemosaic.RAWFilterAccess(stub)
        #expect(RawDemosaic.RAWFilterAccess.setterSelector(for: "boostAmount") == "setBoostAmount:")
        #expect(RawDemosaic.RAWFilterAccess.setterSelector(for: "exposure") == "setExposure:")

        // Present selectors (mirrors CIRAWFilterImpl keys that still exist on iOS 27.0.1).
        #expect(access.setFloat(0, forKey: "boostAmount") == true)
        #expect(access.setFloat(-3, forKey: "exposure") == true)
        // Absent selectors: must skip cleanly, never call KVC / Swift properties.
        #expect(access.setFloat(0, forKey: "boostShadowAmount") == false)
        #expect(access.setFloat(0, forKey: "localToneMapAmount") == false)
        #expect(access.setFloat(0, forKey: "contrastAmount") == false)
        #expect(access.setFloat(0, forKey: "detailAmount") == false)
        #expect(access.setFloat(0, forKey: "sharpnessAmount") == false)
        #expect(access.setBool(false, forKey: "draftModeEnabled", setterSelector: "setDraftModeEnabled:") == false)
        #expect(access.setBool(false, forKey: "gamutMappingEnabled", setterSelector: "setGamutMappingEnabled:") == false)
        #expect(access.guardSelector("setOrientation:", forKey: "orientation") == false)
        #expect(access.guardSelector("setNeutralChromaticity:", forKey: "neutralChromaticity") == false)

        // Read-back: present getters return the written values; absent getters return nil (no crash).
        #expect(access.float(forKey: "boostAmount") == 0)
        #expect(access.float(forKey: "exposure") == -3)
        #expect(access.float(forKey: "localToneMapAmount") == nil)
        #expect(access.float(forKey: "boostShadowAmount") == nil)
        #expect(stub.boostAmount == 0)
        #expect(stub.exposure == -3)

        #expect(access.applied == ["boostAmount", "exposure"])
        #expect(access.skipped == [
            "boostShadowAmount",
            "localToneMapAmount",
            "contrastAmount",
            "detailAmount",
            "sharpnessAmount",
            "draftModeEnabled",
            "gamutMappingEnabled",
            "orientation",
            "neutralChromaticity"
        ])
    }

    // MARK: - 7c. Stage 9D-Fix-1c: Bayer vs ProRAW input* KVC parity & strict x8 headroom gate

    @Test("RAWFilterAccess resolves CIFilter input* keys when public property selectors are missing and prefers the property selector when present")
    func rawFilterAccessResolvesInputKeysAndPropertySelectors() {
        // iOS 27.0.1 CIRAWFilterImpl shape: only CIFilter input* KVC accessors exist.
        let implStub = InputKeyRAWFilterStub()
        var access = RawDemosaic.RAWFilterAccess(implStub)
        #expect(access.resolvedWritePath(for: "boostAmount")?.key == "inputBoost")
        #expect(access.resolvedWritePath(for: "boostShadowAmount")?.key == "inputBoostShadowAmount")
        #expect(access.resolvedWritePath(for: "localToneMapAmount")?.key == "inputLocalToneMapAmount")
        #expect(access.resolvedWritePath(for: "exposure")?.key == "inputEV")
        #expect(access.resolvedWritePath(for: "shadowBias")?.key == "inputBias")
        #expect(access.resolvedReadKey(for: "boostAmount") == "inputBoost")
        #expect(access.resolvedReadKey(for: "baselineExposure") == "inputBaselineExposure")

        #expect(access.setFloat(0, forKey: "boostAmount") == true)
        #expect(access.setFloat(0, forKey: "boostShadowAmount") == true)
        #expect(access.setFloat(0, forKey: "localToneMapAmount") == true)
        #expect(access.setFloat(0, forKey: "shadowBias") == true)
        #expect(access.setFloat(-3, forKey: "exposure") == true)
        #expect(access.setBool(false, forKey: "draftModeEnabled", setterSelector: "setDraftModeEnabled:") == true)
        #expect(access.setBool(false, forKey: "gamutMappingEnabled", setterSelector: "setGamutMappingEnabled:") == true)
        #expect(access.setOrientation(.up) == true)
        #expect(access.setNeutralChromaticity(CGPoint(x: 0.3127, y: 0.3290)) == true)

        #expect(implStub.inputBoost.floatValue == 0)
        #expect(implStub.inputBoostShadowAmount.floatValue == 0)
        #expect(implStub.inputLocalToneMapAmount.floatValue == 0)
        #expect(implStub.inputBias.floatValue == 0)
        #expect(implStub.inputEV.floatValue == -3)
        #expect(implStub.inputDraftMode.boolValue == false)
        // gamutMappingEnabled = false is stored as inputDisableGamutMap = true.
        #expect(implStub.inputDisableGamutMap.boolValue == true)
        #expect(implStub.inputImageOrientation.uint32Value == CGImagePropertyOrientation.up.rawValue)
        #expect(abs(implStub.inputNeutralChromaticityX.floatValue - 0.3127) < 1e-4)
        #expect(abs(implStub.inputNeutralChromaticityY.floatValue - 0.3290) < 1e-4)
        #expect(access.float(forKey: "boostAmount") == 0)
        #expect(access.float(forKey: "baselineExposure") == 0.35)
        // Telemetry records the resolved KVC keys actually used, not just logical names.
        #expect(access.applied == [
            "inputBoost",
            "inputBoostShadowAmount",
            "inputLocalToneMapAmount",
            "inputBias",
            "inputEV",
            "inputDraftMode",
            "inputDisableGamutMap",
            "inputImageOrientation",
            "inputNeutralChromaticityX",
            "inputNeutralChromaticityY"
        ])

        // Public property selectors still win when the runtime object exposes them.
        let propertyStub = PropertyRAWFilterStub()
        var propertyAccess = RawDemosaic.RAWFilterAccess(propertyStub)
        #expect(propertyAccess.resolvedWritePath(for: "boostAmount")?.key == "boostAmount")
        #expect(propertyAccess.resolvedWritePath(for: "exposure")?.key == "exposure")
        #expect(propertyAccess.setFloat(0, forKey: "boostAmount") == true)
        #expect(propertyStub.boostAmount == 0)
        #expect(propertyAccess.applied == ["boostAmount"])
    }

    @Test("Bayer (input* keys) and ProRAW (property selectors) neutralize to identical scene-linear transfer; unconfirmed look controls never get exposure -3 / x8")
    func bayerProRAWTransferParityAndStrictHeadroomGate() {
        // Bayer-style CIRAWFilterImpl exposing only input* keys.
        let bayer = InputKeyRAWFilterStub()
        var bayerAccess = RawDemosaic.RAWFilterAccess(bayer)
        let bayerReport = RawDemosaic.configureNeutralControls(
            access: &bayerAccess,
            headroomStops: RawDemosaic.decodeHeadroomStops
        )
        #expect(bayer.inputBoost.floatValue == 0)
        #expect(bayer.inputBoostShadowAmount.floatValue == 0)
        #expect(bayer.inputLocalToneMapAmount.floatValue == 0)
        #expect(bayer.inputEV.floatValue == -3)
        #expect(bayerReport.boostAmount == 0)
        #expect(bayerReport.boostShadowAmount == 0)
        #expect(bayerReport.localToneMapAmount == 0)
        #expect(bayerReport.transfer == .sceneLinear)
        #expect(bayerReport.appliedExposureStops == -3)
        #expect(abs(bayerReport.linearScale - 8.0) < 1e-6)
        #expect(abs(bayerReport.appliedBaselineExposure - 0.35) < 1e-6)
        #expect(RawDemosaic.transferForLinearRGBAh(bayerReport) == .sceneLinear)
        #expect(bayerReport.appliedKeys.contains("inputBoost"))
        #expect(bayerReport.appliedKeys.contains("inputBoostShadowAmount"))
        #expect(bayerReport.appliedKeys.contains("inputLocalToneMapAmount"))
        #expect(bayerReport.appliedKeys.contains("inputEV"))
        #expect(!bayerReport.appliedKeys.contains("boostAmount"))

        // ProRAW-style object exposing the public CIRAWFilter property selectors.
        let proRAW = PropertyRAWFilterStub()
        var proRAWAccess = RawDemosaic.RAWFilterAccess(proRAW)
        let proRAWReport = RawDemosaic.configureNeutralControls(
            access: &proRAWAccess,
            headroomStops: RawDemosaic.decodeHeadroomStops
        )
        #expect(proRAW.boostAmount == 0)
        #expect(proRAW.boostShadowAmount == 0)
        #expect(proRAW.localToneMapAmount == 0)
        #expect(proRAW.exposure == -3)
        #expect(proRAWReport.transfer == .sceneLinear)
        #expect(proRAWReport.appliedExposureStops == -3)
        #expect(abs(proRAWReport.linearScale - 8.0) < 1e-6)
        #expect(abs(proRAWReport.appliedBaselineExposure - 0.35) < 1e-6)
        #expect(proRAWReport.appliedKeys.contains("boostAmount"))
        #expect(proRAWReport.appliedKeys.contains("boostShadowAmount"))
        #expect(proRAWReport.appliedKeys.contains("localToneMapAmount"))
        #expect(proRAWReport.appliedKeys.contains("exposure"))

        // Byte-for-byte parity of the linearization path: Bayer and ProRAW report identical look
        // values / scale AND convert the same -3 EV scene-linear pixel to identical half bits.
        #expect(bayerReport.boostAmount == proRAWReport.boostAmount)
        #expect(bayerReport.boostShadowAmount == proRAWReport.boostShadowAmount)
        #expect(bayerReport.localToneMapAmount == proRAWReport.localToneMapAmount)
        #expect(bayerReport.transfer == proRAWReport.transfer)
        #expect(bayerReport.linearScale == proRAWReport.linearScale)

        let decodedMidGray: Float = 0.18 / 8.0 // mid-gray decoded -3 EV dark
        let half = RawDemosaic.halfBits(decodedMidGray)
        var bayerBits = [half, half, half, 0]
        var proRAWbits = bayerBits
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(
            &bayerBits,
            pixelCount: 1,
            transfer: RawDemosaic.transferForLinearRGBAh(bayerReport),
            linearScale: bayerReport.linearScale
        )
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(
            &proRAWbits,
            pixelCount: 1,
            transfer: RawDemosaic.transferForLinearRGBAh(proRAWReport),
            linearScale: proRAWReport.linearScale
        )
        #expect(bayerBits == proRAWbits)
        let bayerLinear = Float(Float16(bitPattern: bayerBits[0]))
        let proRAWLinear = Float(Float16(bitPattern: proRAWbits[0]))
        #expect(abs(bayerLinear - 0.18) < 1e-3 && abs(proRAWLinear - 0.18) < 1e-3)

        // Strict headroom gate: boost = 0 confirmed, but boostShadow / localToneMap readback is
        // missing (unconfirmed) -> display-referred fallback, exposure = 0, linearScale = 1.
        let partial = PartialRAWFilterStub()
        var partialAccess = RawDemosaic.RAWFilterAccess(partial)
        let partialReport = RawDemosaic.configureNeutralControls(
            access: &partialAccess,
            headroomStops: RawDemosaic.decodeHeadroomStops
        )
        #expect(partialReport.boostAmount == 0)
        #expect(partialReport.boostShadowAmount != 0)
        #expect(partialReport.localToneMapAmount != 0)
        #expect(partialReport.localToneMapSupported == false)
        #expect(partialReport.transfer == .displayReferredInverseSRGB)
        #expect(partialReport.appliedExposureStops == 0)
        #expect(partialReport.linearScale == 1.0)
        #expect(partial.exposure == 0)
        #expect(RawDemosaic.transferForLinearRGBAh(partialReport) == .displayReferredInverseSRGB)
    }

    // MARK: - 7d. Stage 9D-Fix-1c: Process Zero linear-to-HEIF single-gamma export

    @Test("Process Zero linear-to-HEIF export applies the sRGB OETF exactly once and tags sRGB (no double gamma, no linear-as-sRGB)")
    func processZeroSingleGammaExport() throws {
        // Scene-linear mid-gray 0.18 developed with unity WB / 1.0 exposure stays 0.18, then the
        // export kernel's single sRGB OETF gives 0.4613 — never 0.18 raw and never 0.711 (double).
        let unity = SIMD3<Float>(1, 1, 1)
        let developed = ProcessZeroMath.develop(
            SIMD3<Float>(repeating: 0.18),
            whiteBalanceGains: unity,
            exposureGain: 1.0
        )
        #expect(abs(developed.x - 0.18) < 1e-5)
        let display = ProcessZeroMath.srgbOETF(developed.x)
        #expect(abs(display - 0.4613) < 1e-3, "single OETF mid-gray \(display)")
        #expect(abs(RawDemosaic.srgbEOTF(display) - 0.18) < 1e-4, "exact linear round trip")
        let doubleEncoded = ProcessZeroMath.srgbOETF(display)
        #expect(doubleEncoded > 0.70, "double gamma guard \(doubleEncoded)")
        #expect(abs(display - doubleEncoded) > 0.24)

        // Deep shadow linear 0.004 -> single sRGB OETF ≈ 0.0513, not a lifted ~0.25 grey.
        let shadowDisplay = ProcessZeroMath.srgbOETF(0.004)
        #expect(shadowDisplay < 0.06)
        #expect(abs(RawDemosaic.srgbEOTF(shadowDisplay) - 0.004) < 1e-4)

        // The 8-bit export image stores the already-display-encoded bytes once under an explicit
        // sRGB color space (no linear tag, no Display P3 transfer shift).
        let image = try PhotoKitSaver.makeSRGBImage(
            fromRGB: [display, display, display],
            width: 1,
            height: 1
        )
        #expect(image.colorSpace?.name == CGColorSpace.sRGB)
        let provider = try #require(image.dataProvider)
        let bytes = try #require(provider.data as Data?)
        #expect(bytes.count >= 4)
        #expect(bytes[0] == PhotoKitSaver.quantize8(display))
        #expect(bytes[0] == 118)
        #expect(bytes[0] != PhotoKitSaver.quantize8(doubleEncoded))
        #expect(bytes[0] != PhotoKitSaver.quantize8(0.18))

        // The 10-bit HEIC deep path (used first by encodeImageWithMetadata) is likewise tagged sRGB
        // and stores display-encoded samples directly.
        let deep = try #require(PhotoKitSaver.makeDeepSRGBImage(
            fromRGB: [display, ProcessZeroMath.srgbOETF(0.05), ProcessZeroMath.srgbOETF(0.5)],
            width: 1,
            height: 1
        ))
        #expect(deep.colorSpace?.name == CGColorSpace.sRGB)
    }

    // MARK: - 8. Stage 9D-Fix-1: specular backlit-mesh false positives rejected

    @Test("Specular detector rejects dark-P70 backlit mesh/edge false positives, foreground edges, and keeps real bright points")
    func specularDetectorRejectsBacklitMeshAndKeepsBrightPoint() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let guideScale: Float = 0.2617
        // Absolute scene-linear floor: old 1.6×P70 threshold was 0.419 (mesh holes/sky passed).
        #expect(OpticalPipeline.specularAbsThreshold(guideScale: guideScale) >= 1.0)

        let width = 48
        let height = 48
        func setLuma(_ rgb: inout [Float], x: Int, y: Int, _ luma: Float) {
            guard x >= 0, x < width, y >= 0, y < height else { return }
            let base = (y * width + x) * 3
            rgb[base] = luma
            rgb[base + 1] = luma
            rgb[base + 2] = luma
        }
        var mesh = [Float](repeating: 0.18, count: width * height * 3)
        // Window mesh holes below the 1.0 scene-white floor (old 0.42 threshold accepted them).
        for blockY in stride(from: 4, to: 36, by: 8) {
            for blockX in stride(from: 4, to: 44, by: 8) {
                for y in blockY..<(blockY + 4) {
                    for x in blockX..<(blockX + 4) {
                        setLuma(&mesh, x: x, y: y, 0.9)
                    }
                }
            }
        }
        // Bright silhouette step edge at 1.55 linear (flat plateau + edge -> local peak isolation).
        for y in 0..<height {
            for x in 38..<width {
                setLuma(&mesh, x: x, y: y, 1.55)
            }
        }

        let pipeline = try OpticalPipeline()
        let meshCount = try await pipeline.debugSpecularCount(
            rgb: mesh,
            width: width,
            height: height,
            guideScale: guideScale
        )
        #expect(meshCount == 0, "backlit mesh / bright plateau produced \(meshCount) false speculars")

        // Real bright point highlight (scene-linear peak 6.0) still detects exactly one point.
        var withPoint = mesh
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x - 16)
                let dy = Double(y - 24)
                let weight = exp(-(dx * dx + dy * dy) / (2.0 * 1.2 * 1.2))
                let base = (y * width + x) * 3
                let value = Float(6.0 * weight)
                withPoint[base] += value
                withPoint[base + 1] += value
                withPoint[base + 2] += value
            }
        }
        let pointCount = try await pipeline.debugSpecularCount(
            rgb: withPoint,
            width: width,
            height: height,
            guideScale: guideScale
        )
        #expect(pointCount >= 1, "real 6.0-linear point highlight must still be detected")

        // Foreground purity at a sharp depth discontinuity: bright foreground point right next
        // to a background CoC step is suppressed; the same point well inside the foreground passes.
        var fgRGB = [Float](repeating: 0.18, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let dx = Double(x - 22)
                let dy = Double(y - 24)
                let weight = exp(-(dx * dx + dy * dy) / (2.0 * 1.1 * 1.1))
                let value = Float(6.0 * weight)
                let base = (y * width + x) * 3
                fgRGB[base] = value
                fgRGB[base + 1] = value
                fgRGB[base + 2] = value
            }
        }
        var edgeCoC = [Float](repeating: -3.0, count: width * height)
        for y in 0..<height {
            for x in 24..<width {
                edgeCoC[y * width + x] = -0.2 // background CoC starts 2 px from the highlight
            }
        }
        #expect(edgeCoC.contains { $0 == -3.0 } && edgeCoC.contains { $0 == -0.2 })
        let atEdge = try await pipeline.debugSpecularCount(
            rgb: fgRGB,
            width: width,
            height: height,
            guideScale: guideScale,
            cocPx: edgeCoC,
            foreground: true
        )
        #expect(atEdge == 0, "foreground specular at depth discontinuity must be suppressed")
        let interior = try await pipeline.debugSpecularCount(
            rgb: fgRGB,
            width: width,
            height: height,
            guideScale: guideScale,
            cocPx: [Float](repeating: -3.0, count: width * height),
            foreground: true
        )
        #expect(interior >= 1, "foreground interior point highlight must still be detected")
    }

    // MARK: - 9. Stage 9D-Fix-1: format label consistency, recent-session lens names, resume guard

    @Test("Format picker labels match the pill prefix, Recent Sessions resolve catalog display names, and camera resume is gated while Darkroom is presented")
    @MainActor
    func formatLabelsRecentSessionsNamesAndCameraResumeGuard() async throws {
        for option in CaptureFormatOption.allCases {
            #expect(option.displayName.hasPrefix(option.shortLabel + " · "), "\(option.displayName) vs \(option.shortLabel)")
        }
        #expect(CaptureFormatOption.linearRAW.displayName == "LINEAR · Process Zero")
        #expect(CaptureFormatOption.linearRAW.shortLabel == "LINEAR")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage9DFix1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 4)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))
        let darkroom = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        let nikon = try #require(catalog.first(where: { $0.id == "nikon_afs_28_f14e" }))
        let resolved = darkroom.lensDisplayName(for: "nikon_afs_28_f14e")
        #expect(resolved == nikon.displayName)
        #expect(!resolved.contains("_"), "snake_case lens id leaked into Recent Sessions: \(resolved)")
        #expect(resolved != "nikon_afs_28_f14e")

        // Camera resume must never fire (or log camera:resumed) while Darkroom is presented.
        #expect(!AppState.shouldLogCameraResumed(isDarkroomPresented: true))
        #expect(AppState.shouldLogCameraResumed(isDarkroomPresented: false))
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: true,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false
        ))
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false
        ))
    }

    // MARK: - 10. Stage 9D-Fix-1: ultra-wide vignette parity with live viewfinder

    @Test("Ultra-wide patent lenses keep export Stage 21 vignette parity with the live Metal viewfinder")
    func ultraWideLensVignetteParity() throws {
        let patents = LensProfileLoader.loadPatentProfiles(from: .main)
        for id in ["laowa_12_f28_zerod", "zeiss_biogon_21_f45", "leica_summilux_28_f17_patent", "nikon_afs_28_f14e"] {
            let lens = try #require(patents.first(where: { $0.id == id }), "missing lens \(id)")
            let overrides = lens.characterOverrides ?? LensCharacterOverrides()
            let liveWeight = min(max(0.22 + 0.62 * (overrides.resolvedVignette / 100.0), 0.0), 1.0)
            let liveCorner = 1.0 - liveWeight * 0.46
            let liveEdge = 1.0 - liveWeight * 0.18
            let fin = lens.finishing
            let halfDiag = Double(LensFinishingUniforms.halfDiagonalMM(for: lens))
            let tanCorner = halfDiag / max(lens.physicalFocalLengthMM, 1e-6)
            let cos4Corner = 1.0 / pow(1.0 + tanCorner * tanCorner, 2.0)
            let cos4Edge = 1.0 / pow(1.0 + pow(0.70710678 * tanCorner, 2.0), 2.0)
            let vCos4Corner = (1.0 - fin.vignetteCos4Weight) + fin.vignetteCos4Weight * cos4Corner
            let vCos4Edge = (1.0 - fin.vignetteCos4Weight) + fin.vignetteCos4Weight * cos4Edge
            let vMechCorner = 1.0 - (fin.mechanicalVignetteK1 + fin.mechanicalVignetteK2)
            let vMechEdge = 1.0 - (fin.mechanicalVignetteK1 * 0.5 + fin.mechanicalVignetteK2 * 0.25)
            let exportCorner = vCos4Corner * vMechCorner
            let exportEdge = vCos4Edge * vMechEdge
            #expect(abs(exportCorner - liveCorner) < 0.02, "\(id) corner export \(exportCorner) vs live \(liveCorner)")
            #expect(abs(exportEdge - liveEdge) < 0.025, "\(id) edge export \(exportEdge) vs live \(liveEdge)")
        }
    }

    // MARK: - 11. Stage 9D-Fix: Depth Pro 2 geometry, focal scale, guided JBU & Tier B memory

    @Test("Q3 43 crop of the 24 mm Main sensor uses 43 mm effective focal and 1.4 m metric parity without ~2x shrinkage")
    func depthPro2Q3CropEffectiveFocalAndMetricParity() {
        let geometry = AspectCropper.captureCropGeometry(
            sourceWidth: 4032,
            sourceHeight: 3024,
            orientation: .portrait,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "3:2",
            cropZoomFactor: 43.0 / 24.0
        )
        let longAxisFraction = DepthPro2MetricMath.longAxisCropFraction(
            orientedWidth: geometry.orientedWidth,
            orientedHeight: geometry.orientedHeight,
            normalizedWidth: Double(geometry.normalizedRect.width),
            normalizedHeight: Double(geometry.normalizedRect.height)
        )
        #expect(abs(longAxisFraction - 24.0 / 43.0) < 0.002)
        let effectiveFocal35mm = DepthPro2MetricMath.effectiveFocalLength35mm(
            physicalBaseFocal35mm: 24.0,
            longAxisCropFraction: longAxisFraction
        )
        #expect(abs(effectiveFocal35mm - 43.0) < 0.05, "effective focal \(effectiveFocal35mm) mm")

        // Cropped portrait working frame (Q3 43 2:3 from 12 MP) fitted upright into 640×360.
        let modelWidth = 640
        let modelHeight = 360
        let fit = DepthPro2MetricMath.canvasFit(
            sourceWidth: 1500,
            sourceHeight: 2250,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let fPx43 = DepthPro2MetricMath.canvasModelFocalLengthPx(
            effectiveFocalLength35mm: effectiveFocal35mm,
            sourceWidth: 1500,
            sourceHeight: 2250,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let expectedFPx = effectiveFocal35mm / 36.0 * Double(fit.activeLongEdge)
        #expect(abs(fPx43 - expectedFPx) < 1e-6, "fPx \(fPx43) vs \(expectedFPx)")

        // Synthetic Depth Pro 2 inverse_depth produced from a 43 mm image of a 1.4 m person:
        // Apple's formula recovers 1.4 m within 2%; using the 24 mm base focal collapses ~2.3x closer.
        let truthMeters = 1.4
        let normalizedInverseDepth = Float(fPx43 / (Double(modelWidth) * truthMeters))
        let recovered43 = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: normalizedInverseDepth,
            modelWidth: modelWidth,
            focalLengthPx: fPx43
        )
        #expect(abs(recovered43 - truthMeters) <= truthMeters * 0.02, "43 mm depth \(recovered43) m")
        let fPx24 = DepthPro2MetricMath.canvasModelFocalLengthPx(
            effectiveFocalLength35mm: 24.0,
            sourceWidth: 1500,
            sourceHeight: 2250,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let wrong24 = DepthPro2CoreMLEstimator.metricDepthMeters(
            normalizedInverseDepth: normalizedInverseDepth,
            modelWidth: modelWidth,
            focalLengthPx: fPx24
        )
        #expect(abs(wrong24 - truthMeters * 24.0 / 43.0) < 0.02)
        #expect(wrong24 < truthMeters * 0.7, "24 mm base must not be used for the 43 mm crop")
    }

    @Test("2:3 portrait packs and unpads upright inside 640×360 and 896×512 with zero 90° rotation or aspect stretch")
    func depthPro2UprightPackUnpadGeometry() {
        let sourceWidth = 1500
        let sourceHeight = 2250
        let sourceAspect = Double(sourceWidth) / Double(sourceHeight)
        for (modelW, modelH, expectedW, expectedH) in [
            (640, 360, 240, 360),
            (896, 512, 341, 512)
        ] {
            let fit = DepthPro2MetricMath.canvasFit(
                sourceWidth: sourceWidth,
                sourceHeight: sourceHeight,
                modelWidth: modelW,
                modelHeight: modelH
            )
            #expect(!fit.rotated)
            #expect(fit.activeWidth == expectedW && fit.activeHeight == expectedH)
            #expect(fit.activeHeight > fit.activeWidth, "portrait must stay upright portrait")
            #expect(fit.activeX >= 0 && fit.activeY >= 0)
            #expect(fit.activeX + fit.activeWidth <= modelW)
            #expect(fit.activeY + fit.activeHeight <= modelH)
            let activeAspect = Double(fit.activeWidth) / Double(fit.activeHeight)
            #expect(abs(activeAspect - sourceAspect) / sourceAspect < 0.005, "aspect stretch guard")
            let scaledWidth = Double(fit.activeWidth) * Double(sourceHeight)
            let scaledHeight = Double(fit.activeHeight) * Double(sourceWidth)
            #expect(abs(scaledWidth - scaledHeight) < Double(sourceWidth) * 0.6, "aspect stretch guard")

            // Unpadding only resamples the active rectangle; padded canvas garbage never leaks in.
            var canvas = [Double](repeating: 99.0, count: modelW * modelH)
            for y in fit.activeY..<(fit.activeY + fit.activeHeight) {
                for x in fit.activeX..<(fit.activeX + fit.activeWidth) {
                    let yn = Double(y - fit.activeY) / Double(max(fit.activeHeight - 1, 1))
                    canvas[y * modelW + x] = 1.0 + 1.0 * yn
                }
            }
            let output = ModelDepthOutput(width: modelW, height: modelH, depthMeters: canvas)
            let unpadded = DepthPro2MetricMath.resampleUnpaddedDepth(
                output: output,
                fit: fit,
                targetWidth: 30,
                targetHeight: 45
            )
            #expect(unpadded.count == 30 * 45)
            for (index, value) in unpadded.enumerated() {
                let row = index / 30
                let expected = 1.0 + 1.0 * Double(row) / 44.0
                #expect(abs(value - expected) < 0.04, "unpad row \(row): \(value) vs \(expected)")
                #expect(value < 2.05, "padding garbage leaked into unpadded depth")
            }
        }
    }

    @Test("Guided depth upsampling at a 0.4 m dark textured / 2.6 m bright cliff has zero overshoot and zero flying-pixel ring")
    func guidedDepthCliffConvexityAndNoFlyingPixels() async throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        let upsampler = try GuidedDepthUpsampler(device: device, library: library)

        let width = 480
        let height = 320
        let coarseWidth = 96
        let coarseHeight = 64
        let nearDepth: Float = 0.4
        let farDepth: Float = 2.6
        let edgeX = width / 2

        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 3
                if x < edgeX {
                    // Dark textured plaid-like foreground.
                    let checker = ((x / 7 + y / 5) % 2 == 0) ? 0.060 : 0.025
                    let stripe = (x % 11 == 0 || y % 9 == 0) ? 0.035 : 0.0
                    let value = Float(checker + stripe)
                    rgb[index] = value
                    rgb[index + 1] = value * 0.92
                    rgb[index + 2] = value * 1.08
                } else {
                    // Bright wall with subtle paper texture.
                    let grain = Float(((x * 13 + y * 7) % 5) - 2) * 0.004
                    let value: Float = 0.86 + grain
                    rgb[index] = value
                    rgb[index + 1] = value * 0.97
                    rgb[index + 2] = value * 0.91
                }
            }
        }
        let guide = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: device,
            rgb: rgb,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        var coarse = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                coarse[y * coarseWidth + x] = x < coarseWidth / 2 ? nearDepth : farDepth
            }
        }
        let output = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: output,
            options: GuidedDepthUpsampleOptions(isEnabled: true, strength: 1.0, radius: 10, sigmaRange: 0.10),
            commandQueue: queue
        )
        let refined = try #require(GuidedDepthUpsampler.readDepthMeters(from: output))
        #expect(refined.count == width * height)
        #expect(refined.allSatisfy { $0.isFinite && $0 > 0 })
        let minimum = refinerMin(refined)
        let maximum = refinerMax(refined)
        #expect(minimum >= nearDepth - 1e-3, "undershoot below 0.4 m: \(minimum)")
        #expect(maximum <= farDepth + 1e-3, "overshoot above 2.6 m: \(maximum)")
        var flyingCount = 0
        var alternatingCount = 0
        for value in refined {
            if value > nearDepth + 0.05 && value < farDepth - 0.05 {
                flyingCount += 1
            }
            if abs(value - 1.8) < 0.25 {
                alternatingCount += 1
            }
        }
        #expect(flyingCount == 0, "\(flyingCount) intermediate flying-pixel values")
        #expect(alternatingCount == 0, "\(alternatingCount) pixels near 1.8 m flying ring")
        // Sharp cliff snaps to the RGB edge within 1 px with no transition band.
        let row = (height / 2) * width
        var transition = 0
        for x in 0..<width {
            let value = refined[row + x]
            if value > nearDepth + 0.05 && value < farDepth - 0.05 {
                transition += 1
            }
        }
        #expect(transition == 0, "guided cliff transition band \(transition) px")
        #expect(refined[row + edgeX - 1] <= nearDepth + 0.02)
        #expect(refined[row + edgeX] >= farDepth - 0.02)

        // Bokeh-field composite mirror: background-focused pixels (CoC ≈ 0) inside an out-of-focus
        // dark foreground's spill keep the blurred field (no bright sharp CoC≈0 cutout rim), while
        // a clean foreground pixel with zero coverage stays sharp.
        let handoff = OpticalPipeline.bokehFieldHandoff(fieldScale: 0.5)
        let spillWeight = OpticalPipeline.bokehFieldEffectiveFieldWeight(
            cocMagnitude: 0.0,
            foregroundCoverage: 0.8,
            centerCoc: 0.0,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(spillWeight > 0.99, "foreground spill must darken in-focus background (weight \(spillWeight))")
        let cleanBackground = OpticalPipeline.bokehFieldEffectiveFieldWeight(
            cocMagnitude: 0.0,
            foregroundCoverage: 0.0,
            centerCoc: 0.0,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(cleanBackground == 0)
        let cleanForeground = OpticalPipeline.bokehFieldEffectiveFieldWeight(
            cocMagnitude: 0.0,
            foregroundCoverage: 0.0,
            centerCoc: -0.1,
            handoffMin: handoff.min,
            handoffMax: handoff.max
        )
        #expect(cleanForeground == 0)

        // Background specular purity at a depth cliff: a bright wall point whose RL patch touches
        // a foreground/opposite-sign CoC is rejected (no dark crusty removal stippling).
        let pipeline = try OpticalPipeline()
        let guideScale: Float = 0.2617
        let size = 48
        var wall = [Float](repeating: 0.18, count: size * size * 3)
        let cx = 22
        let cy = 24
        for y in 0..<size {
            for x in 0..<size {
                let dx = Double(x - cx)
                let dy = Double(y - cy)
                let weight = exp(-(dx * dx + dy * dy) / (2.0 * 1.1 * 1.1))
                let value = Float(6.0 * weight)
                let base = (y * size + x) * 3
                wall[base] = value
                wall[base + 1] = value
                wall[base + 2] = value
            }
        }
        var cliffCoc = [Float](repeating: 4.0, count: size * size)
        for y in 0..<size {
            for x in 26..<size {
                cliffCoc[y * size + x] = 0.2 // foreground/opposite gate 4 px from the bright point
            }
        }
        let atCliff = try await pipeline.debugSpecularCount(
            rgb: wall,
            width: size,
            height: size,
            guideScale: guideScale,
            cocPx: cliffCoc,
            foreground: false
        )
        #expect(atCliff == 0, "background specular at depth cliff must be suppressed")
        let interiorWall = try await pipeline.debugSpecularCount(
            rgb: wall,
            width: size,
            height: size,
            guideScale: guideScale,
            cocPx: [Float](repeating: 4.0, count: size * size),
            foreground: false
        )
        #expect(interiorWall >= 1, "interior background point highlight must still be detected")
    }

    private func refinerMin(_ values: [Float]) -> Float {
        values.reduce(Float.greatestFiniteMagnitude) { min($0, $1) }
    }

    private func refinerMax(_ values: [Float]) -> Float {
        values.reduce(-Float.greatestFiniteMagnitude) { max($0, $1) }
    }

    @Test("Calibrated Tier B memory estimates let 896×512 and 1138×640 fit 6,000 MB available RAM without false step-down")
    func tierBCalibratedMemoryAndResolutionFit() {
        let measured854 = DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .b, function: .res854x480)
        #expect(measured854 >= 850 && measured854 <= 950, "Tier B 854×480 estimate \(measured854) MB")
        let availableBytes: UInt64 = 6_000_000_000
        let budgetMB = Double(availableBytes) / 1_000_000.0 * 0.70
        let phoneRAM: UInt64 = 11_400_000_000
        for function in [DepthPro2ResolutionFunction.res896x512, .res1138x640] {
            let estimate = DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .b, function: function)
            #expect(Double(estimate) <= budgetMB, "\(function.label) \(estimate) MB > \(budgetMB) MB")
            #expect(DepthPro2CoreMLEstimator.memoryFittedFunction(
                function,
                tier: .b,
                availableBytes: availableBytes
            ) == function)
            let preference = DepthPro2ResolutionPreference(function: function)
            #expect(DepthPro2TierPolicy.preferredFunction(
                forPhysicalMemoryBytes: phoneRAM,
                tier: .b,
                qualityMode: .ultraExport,
                memoryTier: .full3x3,
                preference: preference
            ) == function)
            #expect(DepthPro2TierPolicy.resolvedFunction(
                tier: .b,
                qualityMode: .ultraExport,
                preference: preference,
                physicalMemoryBytes: phoneRAM,
                availableBytes: availableBytes,
                memoryTier: .full3x3
            ) == function)
        }
    }

    // MARK: - 12. Stage 9D-Fix-2: Depth Pro 2 [0, 1] contract + Vision person/hair matting

    @Test("Depth Pro 2 input tensor stays strictly in sRGB [0, 1] and pads portrait sidebars with neutral mid-grey 0.5")
    func depthPro2InputRangeAndNeutralPadding() {
        // Regression: the old `2 * sRGB - 1` transform emitted -1.0 for black pixels.
        let blackWidth = 4
        let blackHeight = 4
        let blackRGB = [Float](repeating: 0, count: blackWidth * blackHeight * 3)
        let blackFit = DepthPro2MetricMath.canvasFit(
            sourceWidth: blackWidth,
            sourceHeight: blackHeight,
            modelWidth: 8,
            modelHeight: 8
        )
        let blackHalf = DepthPro2CoreMLEstimator.depthPro2InputHalf(
            blackRGB,
            width: blackWidth,
            height: blackHeight,
            regionX0: 0,
            regionY0: 0,
            regionWidth: blackWidth,
            regionHeight: blackHeight,
            fit: blackFit
        )
        #expect(!blackHalf.contains { Float($0) < 0 }, "negative model input sample ([-1,1] regression)")
        #expect(blackHalf.allSatisfy { Float($0) == 0 }, "black input must pack to sRGB 0.0")

        // Upright portrait 60×400 packed into 640×360: active 54×360, 293-column sidebars.
        let width = 60
        let height = 400
        let modelWidth = 640
        let modelHeight = 360
        let fit = DepthPro2MetricMath.canvasFit(
            sourceWidth: width,
            sourceHeight: height,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        #expect(fit.activeWidth == 54 && fit.activeHeight == 360 && fit.activeX == 293)
        let rgb = [Float](repeating: 0.5, count: width * height * 3)
        let half = DepthPro2CoreMLEstimator.depthPro2InputHalf(
            rgb,
            width: width,
            height: height,
            regionX0: 0,
            regionY0: 0,
            regionWidth: width,
            regionHeight: height,
            fit: fit
        )
        #expect(half.count == modelWidth * modelHeight * 3)
        var negativeCount = 0
        var aboveOneCount = 0
        for value in half {
            let sample = Float(value)
            if sample < 0 { negativeCount += 1 }
            if sample > 1 { aboveOneCount += 1 }
        }
        #expect(negativeCount == 0, "\(negativeCount) negative samples")
        #expect(aboveOneCount == 0, "\(aboveOneCount) samples above 1.0")
        // Inactive sidebars are neutral mid-grey 0.5, never smeared edge columns.
        let expectedActive = DepthPro2CoreMLEstimator.srgbEncodeLinear(0.5)
        for x in [10, 630] {
            let base = (180 * modelWidth + x) * 3
            #expect(Float(half[base]) == 0.5)
            #expect(Float(half[base + 1]) == 0.5)
            #expect(Float(half[base + 2]) == 0.5)
        }
        let center = (180 * modelWidth + 320) * 3
        #expect(abs(Float(half[center]) - expectedActive) < 0.002, "active sRGB sample \(half[center])")
        let range = DepthPro2CoreMLEstimator.halfRange(half)
        #expect(range.min == 0.5)
        #expect(range.max > 0.7 && range.max <= 1.0)
    }

    @Test("Vision person/hair matting repairs black hair to the head plane while keeping shoulders and wall untouched")
    func visionPersonDepthFusionRepairsHairOnly() throws {
        let width = 30
        let height = 40
        var depth = [Double](repeating: 2.0, count: width * height)
        var alpha = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let inHair = y >= 4 && y <= 8 && x >= 7 && x <= 22
                let faceX = Double(x) - 14.5
                let faceY = Double(y) - 19.0
                let inFace = (faceX * faceX) / 64.0 + (faceY * faceY) / 110.0 <= 1.0
                let inShoulders = y >= 30 && x >= 4 && x <= 25
                if inFace {
                    depth[index] = 0.6
                    alpha[index] = 1.0
                } else if inHair {
                    // Black hair wrongly predicted at 1.5 m background depth.
                    depth[index] = 1.5
                    alpha[index] = 1.0
                } else if inShoulders {
                    depth[index] = 0.75
                    alpha[index] = 1.0
                }
            }
        }
        let matte = VisionPersonMatte(
            width: width,
            height: height,
            alpha: alpha,
            faceRects: [VisionPersonRect(x: 0.20, y: 0.22, width: 0.60, height: 0.54)],
            personCount: 1
        )
        let outcome = VisionPersonDepthFusion.fuse(
            depthMeters: depth,
            width: width,
            height: height,
            matte: matte
        )
        let fused = try #require(outcome.depthMeters)
        #expect(fused.count == width * height)
        // Hair repairs to the head plane (~0.6 m) instead of collapsing to 1.5 m.
        for y in 4...8 {
            for x in 7...22 {
                let value = fused[y * width + x]
                #expect(abs(value - 0.6) <= 0.08, "hair (\(x),\(y)) repaired to \(value) m")
            }
        }
        // Shoulders stay at 0.75 m (not flattened onto the face plane).
        for (x, y) in [(14, 35), (8, 33), (22, 37)] {
            #expect(abs(fused[y * width + x] - 0.75) <= 0.01, "shoulder (\(x),\(y)) = \(fused[y * width + x]) m")
        }
        // Face core keeps exact 0.6 m and the background wall stays 2.0 m.
        #expect(abs(fused[19 * width + 14] - 0.6) <= 1e-6)
        #expect(fused[0] == 2.0)
        #expect(fused[(height - 1) * width + (width - 1)] == 2.0)
        #expect(outcome.repairedFraction > 0.05, "repaired \(outcome.repairedFraction)")
        #expect(outcome.coverage > 0.01)
        let faceDepth = try #require(outcome.faceDepthMeters)
        #expect(abs(faceDepth - 0.6) <= 0.02, "face depth anchor \(faceDepth) m")
        #expect(outcome.matte?.width == width && outcome.matte?.height == height)
    }

    @Test("Guided depth upsampler keeps dark hair at 0.6 m next to a dark 2.0 m wall without background stealing")
    func guidedDepthDarkHairNextToDarkWallDoesNotSteal() async throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        let upsampler = try GuidedDepthUpsampler(device: device, library: library)
        let width = 480
        let height = 320
        let coarseWidth = 96
        let coarseHeight = 64
        let hairDepth: Float = 0.6
        let wallDepth: Float = 2.0

        // Dark hair on the left with a thin bright specular strand on each coarse-texel centre
        // column (x % 5 == 2 samples at 5i + 2) so the prepared coarse guide for the hair texels is
        // bright while the hair pixels themselves are dark — the adversarial case that used to
        // let winner-take-all affinity steal dark hair onto the dark wall.
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 3
                if x < width / 2 {
                    let value: Float = (x % 5 == 2) ? 0.70 : 0.030
                    rgb[index] = value
                    rgb[index + 1] = value * 0.95
                    rgb[index + 2] = value * 0.90
                } else {
                    let value: Float = 0.025 + Float((x + y) % 3) * 0.0005
                    rgb[index] = value
                    rgb[index + 1] = value * 0.96
                    rgb[index + 2] = value * 0.92
                }
            }
        }
        let guide = try GuidedDepthUpsampler.makeSharedRGBATexture(
            device: device,
            rgb: rgb,
            width: width,
            height: height,
            pixelFormat: .rgba16Float
        )
        var coarse = [Float](repeating: 0, count: coarseWidth * coarseHeight)
        for y in 0..<coarseHeight {
            for x in 0..<coarseWidth {
                coarse[y * coarseWidth + x] = x < coarseWidth / 2 ? hairDepth : wallDepth
            }
        }
        let options = GuidedDepthUpsampleOptions(isEnabled: true, strength: 1.0, radius: 10, sigmaRange: 0.10)
        let output = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: output,
            options: options,
            commandQueue: queue
        )
        let refined = try #require(GuidedDepthUpsampler.readDepthMeters(from: output))
        #expect(refined.count == width * height)
        #expect(refined.allSatisfy { $0.isFinite && $0 > 0 })
        // Matte OFF: geometric ownership keeps every hair pixel at 0.6 m and every wall pixel at
        // 2.0 m (no background stealing despite the adversarial coarse guide).
        var noMatteErrors = 0
        for y in 0..<height {
            for x in 0..<width {
                let value = refined[y * width + x]
                let expected = x <= 239 ? hairDepth : wallDepth
                if abs(value - expected) > 0.01 { noMatteErrors += 1 }
            }
        }
        #expect(noMatteErrors == 0, "\(noMatteErrors) matte-OFF pixels off expected depth")

        // Continuous Vision alpha matte at FULL resolution whose alpha=1 side extends 2 px past
        // the coarse boundary (x <= 241, alpha = 0 for x >= 242). The matte owns the side decision
        // inside the |alpha - 0.5| > 0.3 cliff band, so columns 240...241 must now resolve to the
        // foreground hair plane (0.6 m) where the matte-OFF pass produced the wall (2.0 m).
        var fullMatteAlpha = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0...241 {
                fullMatteAlpha[y * width + x] = 1.0
            }
        }
        let matte = VisionPersonMatte(
            width: width,
            height: height,
            alpha: fullMatteAlpha,
            faceRects: [],
            personCount: 1
        )
        let matteOutput = try GuidedDepthUpsampler.makeSharedScalarTexture(
            device: device,
            values: [Float](repeating: 4.0, count: width * height),
            width: width,
            height: height
        )
        try await upsampler.upsample(
            guide: guide,
            coarseDepthMeters: coarse,
            coarseWidth: coarseWidth,
            coarseHeight: coarseHeight,
            outputDepthMeters: matteOutput,
            options: options,
            personMatte: matte,
            commandQueue: queue
        )
        let matteRefined = try #require(GuidedDepthUpsampler.readDepthMeters(from: matteOutput))
        #expect(matteRefined.count == width * height)
        #expect(matteRefined.allSatisfy { $0.isFinite && $0 > 0 })
        var matteErrors = 0
        for y in 0..<height {
            for x in 0..<width {
                let value = matteRefined[y * width + x]
                let expected = x <= 241 ? hairDepth : wallDepth
                if abs(value - expected) > 0.01 { matteErrors += 1 }
            }
        }
        #expect(matteErrors == 0, "\(matteErrors) matte-guided pixels off expected depth")
        // Explicitly prove the matte path changed the boundary columns (not a no-op binding).
        let midRow = height / 2
        #expect(abs(matteRefined[midRow * width + 240] - hairDepth) <= 0.01)
        #expect(abs(refined[midRow * width + 240] - wallDepth) <= 0.01)
    }

    // MARK: - Live View Depth Experiment Lab (strict no-fallback + lifecycle)

    @Test("Live View Depth Experiment Lab blocks missing models and unsupported hardware formats without ever falling back")
    func liveDepthExperimentLabStrictNoFallbackGating() {
        // Approach 1: missing Depth Pro 2 S is blocked — never falls back to Compact / Hardware / Off.
        let missingS = LiveDepthSelectionPolicy.decide(
            requested: .depthPro2S,
            isSInstalled: false,
            isCompactInstalled: true,
            hardwareDepthDeviceAvailable: true,
            hardwareDepthFormatCompatible: true
        )
        #expect(missingS == .blocked(.depthPro2S, .modelMissingS))
        #expect(missingS.activatedApproach == nil)
        #expect(
            LiveDepthBlockReason.modelMissingS.message
                == "Depth Pro 2 S (51 MB) is not installed. Download it first to test Approach 1."
        )
        let readyS = LiveDepthSelectionPolicy.decide(
            requested: .depthPro2S,
            isSInstalled: true,
            isCompactInstalled: false,
            hardwareDepthDeviceAvailable: false,
            hardwareDepthFormatCompatible: false
        )
        #expect(readyS == .activate(.depthPro2S))

        // Approach 2: missing compact model is blocked even when S is installed — never falls back to S.
        let missingCompact = LiveDepthSelectionPolicy.decide(
            requested: .compactDepthPro2S,
            isSInstalled: true,
            isCompactInstalled: false,
            hardwareDepthDeviceAvailable: true,
            hardwareDepthFormatCompatible: true
        )
        #expect(missingCompact == .blocked(.compactDepthPro2S, .modelMissingCompact))
        #expect(missingCompact.activatedApproach == nil)
        #expect(
            LiveDepthBlockReason.modelMissingCompact.message
                == "Compact Live Model (288×384) is not installed. Download from URL or import the `.mlpackage` from Files first."
        )
        let readyCompact = LiveDepthSelectionPolicy.decide(
            requested: .compactDepthPro2S,
            isSInstalled: false,
            isCompactInstalled: true,
            hardwareDepthDeviceAvailable: false,
            hardwareDepthFormatCompatible: false
        )
        #expect(readyCompact == .activate(.compactDepthPro2S))

        // Approach 3: only processed HEIF 12MP is compatible; RAW / 24 / 48MP are blocked with the
        // exact HUD banner sentence and never fall back to a neural model.
        #expect(HardwareDepthCompatibility.isFormatCompatible(mode: .appleMaxProcessed, resolution: .mp12))
        for mode in [CaptureProcessingMode.processZero, .nativeFilm, .appleProRAW] {
            #expect(!HardwareDepthCompatibility.isFormatCompatible(mode: mode, resolution: .mp12))
        }
        #expect(!HardwareDepthCompatibility.isFormatCompatible(mode: .appleMaxProcessed, resolution: .mp24))
        #expect(!HardwareDepthCompatibility.isFormatCompatible(mode: .appleMaxProcessed, resolution: .mp48))
        let incompatibleHardware = LiveDepthSelectionPolicy.decide(
            requested: .hardwareDepth,
            isSInstalled: true,
            isCompactInstalled: true,
            hardwareDepthDeviceAvailable: true,
            hardwareDepthFormatCompatible: false
        )
        #expect(incompatibleHardware == .blocked(.hardwareDepth, .hardwareFormatIncompatible))
        #expect(incompatibleHardware.activatedApproach == nil)
        #expect(
            LiveDepthBlockReason.hardwareFormatIncompatible.message
                == "Hardware depth unavailable in current format — switch to HEIF 12MP"
        )
        let readyHardware = LiveDepthSelectionPolicy.decide(
            requested: .hardwareDepth,
            isSInstalled: false,
            isCompactInstalled: false,
            hardwareDepthDeviceAvailable: true,
            hardwareDepthFormatCompatible: true
        )
        #expect(readyHardware == .activate(.hardwareDepth))
        let noHardwareDevice = LiveDepthSelectionPolicy.decide(
            requested: .hardwareDepth,
            isSInstalled: true,
            isCompactInstalled: true,
            hardwareDepthDeviceAvailable: false,
            hardwareDepthFormatCompatible: true
        )
        #expect(noHardwareDevice == .blocked(.hardwareDepth, .hardwareDeviceUnavailable))

        // Stateful controller: a blocked request keeps the previous selection; download completion
        // re-validates through the same policy before activating.
        var controller = LiveDepthModeController()
        let blocked = controller.request(
            .depthPro2S,
            isSInstalled: false,
            isCompactInstalled: false,
            hardwareDepthDeviceAvailable: false,
            hardwareDepthFormatCompatible: false
        )
        #expect(blocked == .blocked(.depthPro2S, .modelMissingS))
        #expect(controller.mode == .off)
        #expect(controller.pendingActivation == .depthPro2S)
        controller.cancelPending()
        #expect(controller.mode == .off)
        #expect(controller.pendingActivation == nil)
        #expect(
            controller.request(
                .depthPro2S,
                isSInstalled: false,
                isCompactInstalled: false,
                hardwareDepthDeviceAvailable: false,
                hardwareDepthFormatCompatible: false
            ) == .blocked(.depthPro2S, .modelMissingS)
        )
        let activated = controller.request(
            .depthPro2S,
            isSInstalled: true,
            isCompactInstalled: false,
            hardwareDepthDeviceAvailable: false,
            hardwareDepthFormatCompatible: false
        )
        #expect(activated == .activate(.depthPro2S))
        #expect(controller.mode == .depthPro2S)
        #expect(controller.lastBlockedReason == nil)

        // Compact catalog constants + HTTPS-only manifest validation.
        #expect(LiveDepthCompactModel.shared.inputWidth == 288)
        #expect(LiveDepthCompactModel.shared.inputHeight == 384)
        #expect(ModelManifest.depthPro2Compact.modelID == "depthpro2-s-compact_w4")
        #expect(ModelManifest.depthPro2Compact.packageDirectoryName == "depthpro2-s-compact_w4.mlpackage")
        var rejectedInsecureURL = false
        do {
            _ = try ModelManifest.liveCompact(downloadURLString: "http://example.com/compact.zip")
        } catch {
            rejectedInsecureURL = true
        }
        #expect(rejectedInsecureURL)
        let manifest = try? ModelManifest.liveCompact(downloadURLString: "https://example.com/compact.zip")
        #expect(manifest?.modelID == "depthpro2-s-compact_w4")
        #expect(manifest?.archiveFileName == "depthpro2-s-compact_w4.mlpackage.zip")
        var rejectedNonZipURL = false
        do {
            _ = try ModelManifest.liveCompact(downloadURLString: "https://example.com/compact.mlpackage")
        } catch {
            rejectedNonZipURL = true
        }
        #expect(rejectedNonZipURL)
        #expect(
            LiveDepthStatusBadge.label(
                for: .hardwareDepth,
                isSInstalled: false,
                isCompactInstalled: false,
                hardwareDeviceAvailable: true,
                hardwareFormatCompatible: false
            ) == "Lens/Format Requirement"
        )
    }

    @Test("Live View Depth latest-frame-wins throttling, MLState reset on lens switch and unload on Darkroom pause")
    func liveDepthLatestFrameWinsAndLifecycle() {
        var gate = LatestFrameGate()
        #expect(gate.offer(frameIndex: 10) == .start(10))
        #expect(gate.offer(frameIndex: 11) == .queued)
        #expect(gate.offer(frameIndex: 12) == .queued)
        #expect(gate.pendingFrameIndex == 12)
        #expect(gate.droppedCount == 1)
        // Only the freshest frame is returned after the in-flight inference completes.
        #expect(gate.finishInference() == 12)
        #expect(gate.isInFlight)
        #expect(gate.offer(frameIndex: 13) == .queued)
        #expect(gate.finishInference() == 13)
        #expect(gate.finishInference() == nil)
        #expect(!gate.isInFlight)

        var session = LiveDepthSessionState()
        #expect(!session.isLoaded)
        session.markLoaded("depthpro2-s_w4")
        #expect(session.isLoaded)
        let loadedGeneration = session.stateGeneration
        // Lens switch → persistent w4 MLState is replaced.
        let didResetForLens = session.resetTemporalState(reason: "lens-switch")
        #expect(didResetForLens)
        #expect(session.stateGeneration == loadedGeneration + 1)
        // Camera resume → persistent w4 MLState is replaced again.
        let didResetForResume = session.resetTemporalState(reason: "camera-resume")
        #expect(didResetForResume)
        #expect(session.stateGeneration == loadedGeneration + 2)
        #expect(session.resetReasons == ["lens-switch", "camera-resume"])
        // Darkroom pause → live neural model unloaded (frees RAM before Tier B + Vision Matting).
        let didUnload = session.unload(reason: "darkroom")
        #expect(didUnload)
        #expect(!session.isLoaded)
        #expect(session.unloadCount == 1)
        #expect(session.lastEvent == "unloaded:darkroom")
        let didUnloadAgain = session.unload(reason: "darkroom")
        #expect(!didUnloadAgain)
        #expect(session.unloadCount == 1)

        // Live depth uniform ABI, bokeh math and telemetry formatter.
        #expect(MemoryLayout<LiveDepthUniforms>.stride == 48)
        #expect(MemoryLayout<LiveDepthUniforms>.alignment == 16)
        #expect(MemoryLayout<LiveDepthUniforms>.offset(of: \.settings) == 0)
        #expect(MemoryLayout<LiveDepthUniforms>.offset(of: \.depthRange) == 16)
        #expect(MemoryLayout<LiveDepthUniforms>.offset(of: \.flags) == 32)
        let config = LiveDepthRenderConfiguration(
            isEnabled: true,
            visualization: .bokeh,
            focusDistanceMeters: 1.0,
            apertureFNumber: 1.4,
            focalLengthMm: 50,
            maxCoCPixels: 14,
            nearDepthMeters: 0.25,
            farDepthMeters: 8.0
        )
        let uniforms = config.uniforms(outputWidth: 640, outputHeight: 360)
        #expect(uniforms.settings.x == 1.0)
        #expect(uniforms.settings.y == 1.4)
        #expect(uniforms.settings.z == 50)
        #expect(uniforms.settings.w == 14)
        #expect(uniforms.depthRange.z == 640 && uniforms.depthRange.w == 360)
        #expect(uniforms.flags.x == 0 && uniforms.flags.y == 1)
        let coc = LiveDepthBokehMath.circleOfConfusionPixels(
            depthMeters: 2.0,
            focusDistanceMeters: 1.0,
            apertureFNumber: 1.4,
            focalLengthMm: 50,
            outputWidth: 640,
            maxCoCPixels: 14
        )
        #expect(coc > 0 && coc <= 14)
        let inFocus = LiveDepthBokehMath.circleOfConfusionPixels(
            depthMeters: 1.0,
            focusDistanceMeters: 1.0,
            apertureFNumber: 1.4,
            focalLengthMm: 50,
            outputWidth: 640,
            maxCoCPixels: 14
        )
        #expect(inFocus == 0)
        #expect(abs(LiveDepthBokehMath.normalizedHeatmapDepth(depthMeters: 8.0) - 1.0) < 0.001)
        #expect(LiveDepthBokehMath.normalizedHeatmapDepth(depthMeters: 0.25) == 0)
        let pill = LiveDepthTelemetrySnapshot(
            approach: .depthPro2S,
            inferMilliseconds: 12.4,
            fps: 14.7,
            isPaused: false
        ).pillText
        #expect(pill.contains("FPS") && pill.contains("ms"))
        #expect(
            LiveDepthStatusBadge.label(
                for: .depthPro2S,
                isSInstalled: false,
                isCompactInstalled: false,
                hardwareDeviceAvailable: false
            ) == "Not Installed — Download Required"
        )
        #expect(
            LiveDepthStatusBadge.label(
                for: .hardwareDepth,
                isSInstalled: false,
                isCompactInstalled: false,
                hardwareDeviceAvailable: true
            ) == "Hardware Ready"
        )
        #expect(
            LiveDepthStatusBadge.label(
                for: .hardwareDepth,
                isSInstalled: false,
                isCompactInstalled: false,
                hardwareDeviceAvailable: false
            ) == "Lens/Format Requirement"
        )
    }

    @Test("Live View Depth coordinator blocks missing models and incompatible hardware without disturbing the active selection")
    @MainActor
    func liveDepthCoordinatorStrictNoFallback() {
        let suiteName = "cineglass.tests.liveDepth.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else { return }
        defaults.removePersistentDomain(forName: suiteName)
        let coordinator = LiveDepthCoordinator(defaults: defaults)

        // Approach 1 missing S: blocked, previous Off selection untouched, no fallback.
        let missingS = coordinator.requestMode(
            .depthPro2S,
            isSInstalled: false,
            isCompactInstalled: true,
            hardwareDeviceAvailable: true,
            hardwareFormatCompatible: true
        )
        #expect(missingS == .blocked(.depthPro2S, .modelMissingS))
        #expect(coordinator.mode == .off)
        #expect(coordinator.lastBlockedReason == .modelMissingS)
        #expect(coordinator.status == .off)

        // Approach 2 missing compact: blocked even with S installed, never falls back to S.
        let missingCompact = coordinator.requestMode(
            .compactDepthPro2S,
            isSInstalled: true,
            isCompactInstalled: false,
            hardwareDeviceAvailable: true,
            hardwareFormatCompatible: true
        )
        #expect(missingCompact == .blocked(.compactDepthPro2S, .modelMissingCompact))
        #expect(coordinator.mode == .off)
        #expect(coordinator.lastBlockedReason == .modelMissingCompact)

        // Approach 3 format-incompatible: selects hardware depth, never activates neural, banner.
        let hardwareBlocked = coordinator.requestMode(
            .hardwareDepth,
            isSInstalled: true,
            isCompactInstalled: true,
            hardwareDeviceAvailable: true,
            hardwareFormatCompatible: false
        )
        #expect(hardwareBlocked == .blocked(.hardwareDepth, .hardwareFormatIncompatible))
        #expect(coordinator.mode == .hardwareDepth)
        #expect(!coordinator.mode.isNeural)
        #expect(coordinator.statusMessage == LiveDepthBlockReason.hardwareFormatIncompatible.message)

        coordinator.setVisualization(.heatmap)
        #expect(coordinator.visualization == .heatmap)
        coordinator.setShowsTelemetryPill(false)
        #expect(coordinator.showsTelemetryPill == false)
        defaults.removePersistentDomain(forName: suiteName)
    }

    @Test("Live depth bokeh Metal kernel renders heatmap, bokeh and sharp passthrough for invalid depth")
    func liveDepthBokehKernelMetalNumerics() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        let function = try #require(library.makeFunction(name: "liveDepthBokehKernel"))
        let pso = try device.makeComputePipelineState(function: function)
        let width = 64
        let height = 48
        let yTexture = try Self.makeLiveDepthMetalTexture(
            device: device,
            pixelFormat: .r8Unorm,
            width: width,
            height: height,
            bytesPerRow: width,
            bytes: [UInt8](repeating: 128, count: width * height)
        )
        let chromaWidth = width / 2
        let chromaHeight = height / 2
        var chroma = [UInt8](repeating: 0, count: chromaWidth * chromaHeight * 2)
        for index in 0..<(chromaWidth * chromaHeight) {
            chroma[index * 2] = 128
            chroma[index * 2 + 1] = 128
        }
        let cbcrTexture = try Self.makeLiveDepthMetalTexture(
            device: device,
            pixelFormat: .rg8Unorm,
            width: chromaWidth,
            height: chromaHeight,
            bytesPerRow: chromaWidth * 2,
            bytes: chroma
        )
        let depthWidth = 16
        let depthHeight = 12
        var depthMeters = [Float](repeating: 0, count: depthWidth * depthHeight)
        for y in 0..<depthHeight {
            for x in 0..<depthWidth {
                depthMeters[y * depthWidth + x] = x < depthWidth / 2 ? 0.6 : 2.0
            }
        }
        let depthTexture = try Self.makeLiveDepthMetalTexture(
            device: device,
            pixelFormat: .r32Float,
            width: depthWidth,
            height: depthHeight,
            bytesPerRow: depthWidth * MemoryLayout<Float>.stride,
            bytes: depthMeters.withUnsafeBytes { Array($0) }
        )
        let invalidDepthTexture = try Self.makeLiveDepthMetalTexture(
            device: device,
            pixelFormat: .r32Float,
            width: depthWidth,
            height: depthHeight,
            bytesPerRow: depthWidth * MemoryLayout<Float>.stride,
            bytes: [UInt8](repeating: 0, count: depthWidth * depthHeight * MemoryLayout<Float>.stride)
        )
        let output = try Self.makeLiveDepthMetalTexture(
            device: device,
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            bytesPerRow: width * 8,
            bytes: [UInt8](repeating: 0, count: width * height * 8)
        )

        func runKernel(depth: MTLTexture, visualization: LiveDepthVisualization) throws -> [Float] {
            let config = LiveDepthRenderConfiguration(
                isEnabled: true,
                visualization: visualization,
                focusDistanceMeters: 1.0,
                apertureFNumber: 1.4,
                focalLengthMm: 24.0,
                maxCoCPixels: 14.0,
                nearDepthMeters: 0.25,
                farDepthMeters: 8.0
            )
            var uniforms = config.uniforms(outputWidth: width, outputHeight: height, fullRange: true)
            let commandBuffer = try #require(queue.makeCommandBuffer())
            let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pso)
            encoder.setTexture(yTexture, index: 0)
            encoder.setTexture(cbcrTexture, index: 1)
            encoder.setTexture(depth, index: 2)
            encoder.setTexture(output, index: 3)
            encoder.setBytes(&uniforms, length: MemoryLayout<LiveDepthUniforms>.stride, index: 0)
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
            )
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            return try #require(FilmPipelineEngine.readRGBAHalfFloat(from: output))
        }

        // Heatmap: near 0.6 m is darker in the Inferno ramp than far 2.0 m.
        let heatmap = try runKernel(depth: depthTexture, visualization: .heatmap)
        let midRow = height / 2
        let nearIndex = (midRow * width + 8) * 4
        let farIndex = (midRow * width + width - 8) * 4
        #expect(heatmap[nearIndex].isFinite && heatmap[farIndex].isFinite)
        #expect(heatmap[farIndex] + heatmap[farIndex + 1] + heatmap[farIndex + 2]
            > heatmap[nearIndex] + heatmap[nearIndex + 1] + heatmap[nearIndex + 2])
        #expect(heatmap.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 })

        // Bokeh: focus 1.0 m with a 0.6 m / 2.0 m split produces finite display-range pixels.
        let bokeh = try runKernel(depth: depthTexture, visualization: .bokeh)
        #expect(bokeh.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 })
        #expect(bokeh[farIndex] > 0.2)

        // Invalid depth (zeros): sharp YCbCr passthrough of the mid-grey frame (~0.50 display).
        let passthrough = try runKernel(depth: invalidDepthTexture, visualization: .bokeh)
        #expect(passthrough.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 })
        #expect(abs(passthrough[nearIndex] - 0.50) < 0.03)
        #expect(abs(passthrough[nearIndex + 1] - 0.50) < 0.03)
        #expect(abs(passthrough[nearIndex + 2] - 0.50) < 0.03)
    }

    // MARK: - Live View tap-to-focus, two modes, None bypass and gallery pause guard

    @Test("Tap-to-focus maps view point to AVFoundation device point and live depth UV")
    func tapToFocusMappingDeviceAndDepthUV() throws {
        var config = LivePreviewConfiguration()
        config.rotationSteps = 1
        config.targetFocalLengthMm = 48
        config.physicalCameraBaseFocalMm = 24
        config.workingAspectRatio = 1.5
        let viewSize = CGSize(width: 300, height: 450)
        let sensorWidth = 4000
        let sensorHeight = 3000

        // Center tap always lands on the raw sensor / device center (pivot invariant).
        let center = try #require(LivePreviewUniforms.tapFocusMapping(
            forViewPoint: CGPoint(x: 150, y: 225),
            viewSize: viewSize,
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1350,
            sensorWidth: sensorWidth,
            sensorHeight: sensorHeight
        ))
        #expect(abs(center.viewNormalized.x - 0.5) < 1e-6)
        #expect(abs(center.viewNormalized.y - 0.5) < 1e-6)
        #expect(abs(center.deviceNormalized.x - 0.5) < 1e-6)
        #expect(abs(center.deviceNormalized.y - 0.5) < 1e-6)
        #expect(center.depthNormalizedPoint == center.deviceNormalized)
        #expect(center.sensorNormalized == center.deviceNormalized)

        // Off-center tap is inverted through the exact shader framing pipeline (rotation + crop).
        let off = try #require(LivePreviewUniforms.tapFocusMapping(
            forViewPoint: CGPoint(x: 75, y: 112.5),
            viewSize: viewSize,
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1350,
            sensorWidth: sensorWidth,
            sensorHeight: sensorHeight
        ))
        // Hard-coded closed-form expectation (portrait 90°, 2× focal crop, 3:2 working aspect):
        // crop = (x 0.27778, y 0.25, w 0.44444, h 0.5) → display (0.38889, 0.375) → raw (0.375, 0.61111).
        #expect(abs(off.deviceNormalized.x - 0.375) < 1e-4)
        #expect(abs(off.deviceNormalized.y - 0.611111) < 1e-4)
        #expect(off.depthNormalizedPoint == off.deviceNormalized)
        #expect(off.deviceNormalized.x >= 0 && off.deviceNormalized.x <= 1)
        #expect(off.deviceNormalized.y >= 0 && off.deviceNormalized.y <= 1)
        // Landscape rotation (steps 0) produces a mirrored mapping vs portrait (steps 1).
        config.rotationSteps = 0
        config.workingAspectRatio = 4.0 / 3.0
        let landscape = try #require(LivePreviewUniforms.tapFocusMapping(
            forViewPoint: CGPoint(x: 60, y: 45),
            viewSize: CGSize(width: 300, height: 225),
            configuration: config,
            drawableWidth: 600,
            drawableHeight: 450,
            sensorWidth: sensorWidth,
            sensorHeight: sensorHeight
        ))
        #expect(landscape.deviceNormalized.x < 0.5 && landscape.deviceNormalized.y < 0.5)

        // Taps in the Matte Obsidian letterbox bars map to nil (never focus on a bar).
        config.rotationSteps = 1
        config.workingAspectRatio = 1.5
        let bar = LivePreviewUniforms.tapFocusMapping(
            forViewPoint: CGPoint(x: 5, y: 500),
            viewSize: CGSize(width: 1000, height: 1000),
            configuration: config,
            drawableWidth: 1000,
            drawableHeight: 1000,
            sensorWidth: sensorWidth,
            sensorHeight: sensorHeight
        )
        #expect(bar == nil)
    }

    @Test("Two-mode Film/Normal persistence and legacy session decoding")
    func twoModePersistenceAndLegacySessionDecode() throws {
        #expect(CameraMode.allCases.map(\.rawValue) == ["film", "normal"])
        #expect(CameraMode.allCases.map(\.displayName) == ["Film", "Normal"])
        #expect(String(decoding: try JSONEncoder().encode(CameraMode.normal), as: UTF8.self) == "\"normal\"")
        #expect(String(decoding: try JSONEncoder().encode(CameraMode.film), as: UTF8.self) == "\"film\"")

        let legacyPairs: [(String, CameraMode)] = [
            ("film", .film),
            ("normal", .normal),
            ("native-film", .film),
            ("nativeFilm", .film),
            ("Native Film", .film),
            ("process-zero", .film),
            ("appleProRAW", .normal),
            ("proraw-max", .normal),
            ("apple-max", .normal),
            ("Apple Max Processed", .normal),
            ("appleMaxProcessed", .normal)
        ]
        for (raw, expected) in legacyPairs {
            let json = Data("\"\(raw)\"".utf8)
            let decoded = try JSONDecoder().decode(CameraMode.self, from: json)
            #expect(decoded == expected, "legacy mode \(raw) decoded as \(decoded.rawValue)")
            #expect(CameraMode.fromPersistedIdentifier(raw) == expected)
        }

        // Session record persists the two-mode field and derives it from legacy captureMode when absent.
        let record = DarkroomSessionRecord(
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383",
            captureMode: .appleMaxProcessed,
            cameraMode: .normal,
            captureMetadata: makeMetadata(),
            sourceFormat: .dng,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let data = try JSONEncoder().encode(record)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["cameraMode"] as? String == "normal")
        let decodedRecord = try JSONDecoder().decode(DarkroomSessionRecord.self, from: data)
        #expect(decodedRecord.cameraMode == .normal)

        object.removeValue(forKey: "cameraMode")
        object["captureMode"] = "native-film"
        let legacyFilm = try JSONDecoder().decode(
            DarkroomSessionRecord.self,
            from: try JSONSerialization.data(withJSONObject: object)
        )
        #expect(legacyFilm.cameraMode == .film)
        #expect(legacyFilm.captureMode == .nativeFilm)

        object["cameraMode"] = "appleProRAW"
        object.removeValue(forKey: "captureMode")
        let legacyNormal = try JSONDecoder().decode(
            DarkroomSessionRecord.self,
            from: try JSONSerialization.data(withJSONObject: object)
        )
        #expect(legacyNormal.cameraMode == .normal)
    }

    @Test("Lens None and Film None bypass live look, live depth bokeh and Optical23/FilmV2 stages")
    @MainActor
    func lensNoneFilmNoneBypass() throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)

        let none = LivePreviewConfiguration.make(
            processingMode: .nativeFilm,
            rotationSteps: 1,
            focusPeaking: false,
            lens: nil,
            aspectOption: .native,
            orientation: .portrait,
            stock: nil,
            filmNone: true
        )
        #expect(!none.lensActive)
        #expect(none.filmBypass)
        #expect(none.vignette == 0 && none.tintStrength == 0 && none.glareStrength == 0 && none.distortionK1 == 0)
        #expect(none.halationStrength == 0 && none.grainStrength == 0)
        #expect(none.filmStock == nil && !none.usesFilmLUT)
        #expect(none.contrast == 1.0 && none.glowTintStrength == 0)

        let lensOnly = LivePreviewConfiguration.make(
            processingMode: .nativeFilm,
            rotationSteps: 1,
            focusPeaking: false,
            lens: lens,
            aspectOption: .native,
            orientation: .portrait,
            stock: nil,
            filmNone: true
        )
        #expect(lensOnly.lensActive && lensOnly.filmBypass)
        #expect(lensOnly.vignette > 0)
        #expect(lensOnly.halationStrength == 0 && lensOnly.grainStrength == 0)

        let filmOnly = LivePreviewConfiguration.make(
            processingMode: .nativeFilm,
            rotationSteps: 1,
            focusPeaking: false,
            lens: nil,
            aspectOption: .native,
            orientation: .portrait,
            stock: stock,
            filmNone: false
        )
        #expect(!filmOnly.lensActive && !filmOnly.filmBypass)
        #expect(filmOnly.vignette == 0)
        #expect(filmOnly.filmStock?.id == stock.id)

        let noneUniforms = LivePreviewUniforms.make(
            configuration: none,
            drawableWidth: 100,
            drawableHeight: 150,
            sourceWidth: 400,
            sourceHeight: 300
        )
        #expect((noneUniforms.meta.z & 16) != 0)
        let filmUniforms = LivePreviewUniforms.make(
            configuration: filmOnly,
            drawableWidth: 100,
            drawableHeight: 150,
            sourceWidth: 400,
            sourceHeight: 300
        )
        #expect((filmUniforms.meta.z & 16) == 0)

        // Request bypass flags + Darkroom's pure flag resolver skip Optical23 / Film V2 stages.
        let neutralRequest = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            applyOptical: false,
            applyFilm: false
        )
        #expect(!neutralRequest.applyOptical && !neutralRequest.applyFilm && neutralRequest.isNeutralBypass)
        let darkroomFlagsNone = DarkroomState.renderBypassFlags(lensID: CameraNoneSelection.id, filmStockID: CameraNoneSelection.id)
        #expect(!darkroomFlagsNone.applyOptical && !darkroomFlagsNone.applyFilm)
        let darkroomFlagsLens = DarkroomState.renderBypassFlags(lensID: lens.id, filmStockID: CameraNoneSelection.id)
        #expect(darkroomFlagsLens.applyOptical && !darkroomFlagsLens.applyFilm)
        #expect(abs(MasterRenderCoordinator.linearToSRGB(0.5) - 0.7353569) < 1e-4)

        // Vault restore: explicit Lens: None survives a restore even when the session is gone.
        let restoredNone = DarkroomState.resolvedImportLens(
            restoredLensID: CameraNoneSelection.id,
            restoredLens: nil,
            fallbackLens: lens
        )
        #expect(restoredNone.lensID == CameraNoneSelection.id)
        #expect(restoredNone.lens == nil)
        let restoredReal = DarkroomState.resolvedImportLens(
            restoredLensID: lens.id,
            restoredLens: lens,
            fallbackLens: nil
        )
        #expect(restoredReal.lensID == lens.id && restoredReal.lens?.id == lens.id)

        // AppState: Normal defaults to Lens None + Film None and preserves per-mode selections.
        let state = AppState()
        #expect(state.cameraMode == .film)
        let filmLensID = try #require(state.selectedLens?.id)
        let filmStockID = try #require(state.selectedFilmStockProfile?.id)
        state.setCameraMode(.normal)
        #expect(state.selectedLens == nil)
        #expect(state.selectedFilmStockProfile == nil)
        #expect(state.captureMode == .appleMaxProcessed)
        let normalLens = try #require(state.lensCatalog.first(where: { $0.id != filmLensID }))
        state.selectLens(normalLens)
        #expect(state.selectedLens?.id == normalLens.id)
        #expect(state.captureMode == .nativeFilm)
        state.setCameraMode(.film)
        #expect(state.selectedLens?.id == filmLensID)
        #expect(state.selectedFilmStockProfile?.id == filmStockID)
        state.setCameraMode(.normal)
        #expect(state.selectedLens?.id == normalLens.id)
        #expect(state.selectedFilmStockProfile == nil)
        state.selectFilmStockNone()
        #expect(state.selectedLens?.id == normalLens.id)
        state.selectLensNone()
        #expect(state.selectedLens == nil)
        #expect(state.captureMode == .appleMaxProcessed)
    }

    @Test("Neutral bypass render skips Optical23 and Film V2 end to end (real Metal)")
    @MainActor
    func neutralBypassRenderSkipsOpticalAndFilm() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let linearRGB = [Float](repeating: 0.18, count: 4 * 4 * 3)
        let request = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            qualityTier: .interactivePreview,
            applyOptical: false,
            applyFilm: false
        )
        let result = try await coordinator.renderLinear(
            linearRGB: linearRGB,
            width: 4,
            height: 4,
            request: request
        )
        #expect(result.pipelineTag == "Neutral")
        #expect(result.optical == nil)
        #expect(result.filmRender == nil)
        #expect(result.width == 4 && result.height == 4)
        #expect(result.encodedData == nil)
        #expect(result.cgImage.width == 4 && result.cgImage.height == 4)
    }

    @Test("Gallery camera pause/resume guard resumes only after both Gallery and Darkroom dismiss")
    func galleryCameraPauseResumeGuard() {
        let base = (
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false
        )
        // Gallery open only: camera must remain paused.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: true,
            isCameraSuspended: base.isCameraSuspended,
            isAppInBackground: base.isAppInBackground,
            hasStarted: base.hasStarted,
            isStartInFlight: base.isStartInFlight
        ))
        // Darkroom open only: camera must remain paused.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: true,
            isGalleryPresented: false,
            isCameraSuspended: base.isCameraSuspended,
            isAppInBackground: base.isAppInBackground,
            hasStarted: base.hasStarted,
            isStartInFlight: base.isStartInFlight
        ))
        // Both covers open: paused.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: true,
            isGalleryPresented: true,
            isCameraSuspended: base.isCameraSuspended,
            isAppInBackground: base.isAppInBackground,
            hasStarted: base.hasStarted,
            isStartInFlight: base.isStartInFlight
        ))
        // Both dismissed: resume allowed.
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: base.isCameraSuspended,
            isAppInBackground: base.isAppInBackground,
            hasStarted: base.hasStarted,
            isStartInFlight: base.isStartInFlight
        ))
        // Backgrounded or already resuming never double-resumes.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: true,
            hasStarted: true,
            isStartInFlight: false
        ))
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: true
        ))
        // Legacy 5-argument overload stays Darkroom-gated.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: true,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false
        ))
    }

    @Test("Settings cover pauses the camera and never resumes while presented, backgrounded or behind another cover")
    func settingsCameraPauseResumeGuard() {
        // Settings presented: camera + live depth stay paused.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: true,
            isSettingsPresented: true
        ))
        // Settings dismissed while active: resumes cleanly.
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: true,
            isSettingsPresented: false
        ))
        // Settings dismissed while backgrounded / inactive: never leaks a stray camera:resumed.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: true,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: false,
            isSettingsPresented: false
        ))
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: false,
            isSettingsPresented: false
        ))
        // Settings open alongside Gallery or Darkroom: stays paused.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: true,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: true,
            isSettingsPresented: true
        ))
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: true,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: true,
            isSettingsPresented: true
        ))
        // Legacy 5-argument overload honours the Settings gate too.
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isSettingsPresented: true
        ))
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isSettingsPresented: false
        ))
    }

    @Test("Gallery thumbnails request pixel-scaled targets and upgrade degraded previews to final")
    func galleryThumbnailPixelScaleAndUpgradeRules() {
        // 3-column grid on a 440 pt wide iPhone 17 Pro Max: grid content = 440 − 2×2 = 436 pt,
        // cell = (436 − 2×2) / 3 = 144 pt → 144 × 3 = 432 px physical target.
        let cell = GalleryThumbnailSpec.cellSidePoints(containerWidth: 436)
        #expect(abs(cell - (436.0 - 4.0) / 3.0) < 0.001)
        let target = GalleryThumbnailSpec.targetPixelSize(cellSidePoints: cell, displayScale: 3)
        #expect(target.width == target.height)
        #expect(target.width >= 300 && target.height >= 300)
        #expect(target.width >= cell * 3, "thumbnail target must be in physical pixels, not points")
        #expect(target.width == 432)

        // 375 pt compact width: grid content = 371 pt, cell = (371 − 4) / 3 = 122.33 pt → 367 px.
        let compactCell = GalleryThumbnailSpec.cellSidePoints(containerWidth: 371)
        let compactTarget = GalleryThumbnailSpec.targetPixelSize(cellSidePoints: compactCell, displayScale: 3)
        #expect(compactTarget.width == 367)

        // Never below the 300 px floor (2× small cells or invalid display scale).
        let floorTarget = GalleryThumbnailSpec.targetPixelSize(cellSidePoints: 100, displayScale: 2)
        #expect(floorTarget.width == 300 && floorTarget.height == 300)
        let invalidScale = GalleryThumbnailSpec.targetPixelSize(cellSidePoints: 145, displayScale: 0)
        #expect(invalidScale.width >= 300)

        // Degraded preview shows immediately, then the non-degraded final image MUST upgrade it.
        var state = GalleryThumbnailSpec.RequestState()
        state.reset(assetIdentifier: "A")
        let degraded = GalleryThumbnailSpec.Callback(
            assetIdentifier: "A", hasImage: true, isDegraded: true, isCancelled: false, hasError: false
        )
        let final = GalleryThumbnailSpec.Callback(
            assetIdentifier: "A", hasImage: true, isDegraded: false, isCancelled: false, hasError: false
        )
        #expect(state.decision(for: degraded) == .applyPreview)
        #expect(!state.hasFinalImage)
        #expect(state.decision(for: final) == .applyFinal)
        #expect(state.hasFinalImage)
        // Late degraded / duplicate final callbacks never regress the crisp image.
        #expect(state.decision(for: degraded) == .ignore)
        #expect(state.decision(for: final) == .ignore)

        // Late callbacks for a stale localIdentifier are dropped, including after cell reuse.
        var reused = GalleryThumbnailSpec.RequestState()
        reused.reset(assetIdentifier: "old")
        let stale = GalleryThumbnailSpec.Callback(
            assetIdentifier: "old", hasImage: true, isDegraded: false, isCancelled: false, hasError: false
        )
        reused.reset(assetIdentifier: "new")
        #expect(reused.decision(for: stale) == .ignore)
        #expect(!reused.hasFinalImage)

        // Cancellation / terminal error finishes; degraded nil keeps waiting.
        var cancelState = GalleryThumbnailSpec.RequestState()
        cancelState.reset(assetIdentifier: "A")
        let cancelled = GalleryThumbnailSpec.Callback(
            assetIdentifier: "A", hasImage: false, isDegraded: false, isCancelled: true, hasError: false
        )
        #expect(cancelState.decision(for: cancelled) == .finish)
        var waitState = GalleryThumbnailSpec.RequestState()
        waitState.reset(assetIdentifier: "A")
        let degradedNil = GalleryThumbnailSpec.Callback(
            assetIdentifier: "A", hasImage: false, isDegraded: true, isCancelled: false, hasError: false
        )
        let failed = GalleryThumbnailSpec.Callback(
            assetIdentifier: "A", hasImage: false, isDegraded: false, isCancelled: false, hasError: true
        )
        #expect(waitState.decision(for: degradedNil) == .ignore)
        #expect(waitState.decision(for: failed) == .finish)
    }

    // MARK: - 11. Stage 10C: device-proven hotfix regressions

    @Test("Depth map derivation stays constant across 6+ preview/refocus/lens-switch renders (no recursive crop)")
    @MainActor
    func depthMapDerivationNeverShrinksAcrossRenders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage10CDepth-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 4)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))

        // 3:4 portrait session, 28 mm @ 24 mm Main → cropZoom = 1.1667, captured 3:2 aspect,
        // captured with Lens: None (guide pinned to sensor-native 4:3).
        let base = MetricDepthMap(
            width: 576,
            height: 768,
            inverseDepth: [Float](repeating: 1.0 / 2.5, count: 576 * 768),
            focalLengthPx: 700,
            source: .depthPro2Global
        )
        func payload() -> CapturedFramePayload {
            CapturedFramePayload(
                rawDNGData: nil,
                heifData: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01]),
                depthMapData: nil,
                metadata: makeMetadata(lensID: CameraNoneSelection.id),
                pixelWidth: 3024,
                pixelHeight: 4032
            )
        }
        let record = try await store.saveCaptureSession(
            payload: payload(),
            depthMap: base,
            previewJPEGData: nil,
            lensId: "leica_q_28_f17",
            aperture: 1.7,
            filmStockId: "vision3_500t_2383",
            targetFocalLengthMm: 28,
            physicalCameraBaseFocalMm: 24,
            cropZoomFactor: 28.0 / 24.0,
            aspectRatio: .ratio3x2,
            captureOrientation: .portrait,
            captureMode: .nativeFilm
        )
        let darkroom = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        await darkroom.openSession(id: record.id)

        // A. Immutable base stays the full 3:4 frame; the 3:2 cropped view is derived fresh from it.
        #expect(darkroom.baseDepthMap?.width == 576 && darkroom.baseDepthMap?.height == 768)
        let first = try #require(darkroom.depthMap)
        #expect(first.width == 439 && first.height == 658, "unexpected initial derived depth: \(first.width)x\(first.height)")

        // 6 consecutive preview / refocus renders (same geometry): dims never shrink.
        for iteration in 0..<6 {
            darkroom.refreshDerivedDepthView()
            let map = try #require(darkroom.depthMap)
            #expect(map.width == first.width && map.height == first.height, "depth shrank at render \(iteration): \(map.width)x\(map.height)")
        }
        #expect(darkroom.baseDepthMap?.width == 576 && darkroom.baseDepthMap?.height == 768)

        // Darkroom lens switch: the captured Lens: None guide is pinned to 4:3, so the explicit
        // 3:2 aspect keeps the same geometry — derived view stays 439×658 across 6 more renders.
        darkroom.selectedLensId = "hc_50_f35"
        darkroom.refreshDerivedDepthView()
        let afterLensSwitch = try #require(darkroom.depthMap)
        #expect(afterLensSwitch.width == 439 && afterLensSwitch.height == 658, "unexpected lens-switch derived depth: \(afterLensSwitch.width)x\(afterLensSwitch.height)")
        for iteration in 0..<6 {
            darkroom.refreshDerivedDepthView()
            let map = try #require(darkroom.depthMap)
            #expect(map.width == 439 && map.height == 658, "depth shrank after lens switch at render \(iteration): \(map.width)x\(map.height)")
        }
        let geo32 = AspectCropper.captureCropGeometry(
            sourceWidth: 3024,
            sourceHeight: 4032,
            orientation: .portrait,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "4:3",
            cropZoomFactor: 28.0 / 24.0
        )
        #expect(afterLensSwitch.matchesCroppedFrame(geo32))
        #expect(darkroom.baseDepthMap?.width == 576 && darkroom.baseDepthMap?.height == 768)

        // Old buggy chain-crop of the derived view (what shrank the map on device): 439×658 → 376×564.
        let geo43Zoom = AspectCropper.captureCropGeometry(
            sourceWidth: 3024,
            sourceHeight: 4032,
            orientation: .portrait,
            aspectLandscapeRatio: 4.0 / 3.0,
            lensNativeGuide: "4:3",
            cropZoomFactor: 28.0 / 24.0
        )
        let chained = MasterRenderCoordinator.derivedCroppedDepthMap(first, geometry: geo43Zoom)
        #expect(chained.width == 376 && chained.height == 564, "unexpected chained crop: \(chained.width)x\(chained.height)")

        // B. Full-frame restored base + explicit aspect change (3:2 → 1:1): the base is immutable and
        // the derived view is recomputed fresh for the new geometry (494×494), never shrinking.
        darkroom.selectedAspectRatio = .square
        darkroom.refreshDerivedDepthView()
        let switched = try #require(darkroom.depthMap)
        #expect(switched.width == 494 && switched.height == 494, "unexpected aspect-switch derived depth: \(switched.width)x\(switched.height)")
        for iteration in 0..<6 {
            darkroom.refreshDerivedDepthView()
            let map = try #require(darkroom.depthMap)
            #expect(map.width == 494 && map.height == 494, "depth shrank after aspect switch at render \(iteration): \(map.width)x\(map.height)")
        }
        let geoSquare = AspectCropper.captureCropGeometry(
            sourceWidth: 3024,
            sourceHeight: 4032,
            orientation: .portrait,
            aspectLandscapeRatio: 1.0,
            lensNativeGuide: "4:3",
            cropZoomFactor: 28.0 / 24.0
        )
        #expect(switched.matchesCroppedFrame(geoSquare))
        #expect(darkroom.baseDepthMap?.width == 576 && darkroom.baseDepthMap?.height == 768)

        // C. Normal-mode (Lens: None, native 4:3, 1.0×) capture reopened in Darkroom must stay 4:3
        // (never re-cropped to the 3:2 lens default).
        let recordNormal = try await store.saveCaptureSession(
            payload: payload(),
            depthMap: base,
            previewJPEGData: nil,
            lensId: CameraNoneSelection.id,
            aperture: 2.8,
            filmStockId: CameraNoneSelection.id,
            targetFocalLengthMm: 24,
            physicalCameraBaseFocalMm: 24,
            cropZoomFactor: 1.0,
            aspectRatio: .native,
            captureOrientation: .portrait,
            captureMode: .appleMaxProcessed,
            cameraMode: .normal
        )
        let normalDarkroom = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        await normalDarkroom.openSession(id: recordNormal.id)
        let normalDerived = try #require(normalDarkroom.depthMap)
        #expect(normalDerived.width == 576 && normalDerived.height == 768, "Normal 4:3 capture re-cropped in Darkroom: \(normalDerived.width)x\(normalDerived.height)")
        let geo43Native = AspectCropper.captureCropGeometry(
            sourceWidth: 3024,
            sourceHeight: 4032,
            orientation: .portrait,
            aspectLandscapeRatio: 4.0 / 3.0,
            lensNativeGuide: "4:3",
            cropZoomFactor: 1.0
        )
        #expect(normalDerived.matchesCroppedFrame(geo43Native))
    }

    @Test("Fresh Depth Pro 2 cropped estimate re-estimates on aspect change instead of mis-cropping")
    @MainActor
    func freshDepthEstimateReEstimatesOnAspectChange() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage10CFreshDepth-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 4)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))

        let payload = CapturedFramePayload(
            rawDNGData: nil,
            heifData: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x02]),
            depthMapData: nil,
            metadata: makeMetadata(lensID: "leica_q_28_f17"),
            pixelWidth: 3024,
            pixelHeight: 4032
        )
        let record = try await store.saveCaptureSession(
            payload: payload,
            depthMap: nil,
            previewJPEGData: nil,
            lensId: "leica_q_28_f17",
            aperture: 1.7,
            filmStockId: "vision3_500t_2383",
            targetFocalLengthMm: 28,
            physicalCameraBaseFocalMm: 24,
            cropZoomFactor: 28.0 / 24.0,
            aspectRatio: .ratio3x2,
            captureOrientation: .portrait,
            captureMode: .nativeFilm
        )
        let darkroom = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)
        await darkroom.openSession(id: record.id)
        #expect(darkroom.baseDepthMap == nil && darkroom.depthMap == nil)

        // Fresh Depth Pro 2 estimate on the cropped 3:2 working frame (439×658).
        let estimate32 = MetricDepthMap(
            width: 439,
            height: 658,
            inverseDepth: [Float](repeating: 0.4, count: 439 * 658),
            focalLengthPx: 500,
            source: .depthPro2Global
        )
        darkroom.absorbDepth(estimate32, sessionId: record.id)
        #expect(darkroom.baseDepthMap?.width == 439 && darkroom.baseDepthMap?.height == 658)
        #expect(darkroom.depthMap?.width == 439 && darkroom.depthMap?.height == 658)
        for _ in 0..<6 {
            darkroom.refreshDerivedDepthView()
            #expect(darkroom.depthMap?.width == 439 && darkroom.depthMap?.height == 658)
        }

        // Aspect change 3:2 → 4:3: the cropped estimate cannot cover the new crop → dropped for a
        // re-estimate (never mis-cropped into a 376×564 view that mismatches the 4:3 display).
        // `runPreview` / `exportToPhotos` call this same pre-render refresh, so the mismatched
        // estimate is dropped BEFORE the coordinator consumes it, and stale derived state clears.
        darkroom.selectedAspectRatio = .ratio4x3
        let generationBeforeDrop = darkroom.previewGeneration
        darkroom.refreshDerivedDepthView()
        #expect(darkroom.baseDepthMap == nil && darkroom.depthMap == nil)
        #expect(darkroom.refinedDepthPreview == nil)
        #expect(darkroom.renderedFocusDistanceMeters == nil)
        #expect(darkroom.recordedDepthTelemetry == nil)
        #expect(darkroom.isEstimatingDepth)
        #expect(darkroom.previewGeneration == generationBeforeDrop + 1, "drop must schedule a re-estimate render")
        // The export path performs the same pre-render drop with no extra schedule (base stays nil,
        // so the export render estimates fresh for the export geometry).
        darkroom.refreshDerivedDepthView(scheduleReEstimate: false)
        #expect(darkroom.baseDepthMap == nil && darkroom.depthMap == nil)

        // Re-estimated on the new 4:3 working frame → adopted + tagged, constant across refreshes.
        let estimate43 = MetricDepthMap(
            width: 576,
            height: 768,
            inverseDepth: [Float](repeating: 0.4, count: 576 * 768),
            focalLengthPx: 660,
            source: .depthPro2Global
        )
        darkroom.absorbDepth(estimate43, sessionId: record.id)
        #expect(darkroom.depthMap?.width == 576 && darkroom.depthMap?.height == 768)
        #expect(!darkroom.isEstimatingDepth)
        for _ in 0..<6 {
            darkroom.refreshDerivedDepthView()
            #expect(darkroom.depthMap?.width == 576 && darkroom.depthMap?.height == 768)
        }
        #expect(darkroom.baseDepthMap?.width == 576 && darkroom.baseDepthMap?.height == 768)
    }

    @Test("Normal-mode neutral save skips the adjustment round-trip, captures 1.0× native framing, and edit JPEG output is valid")
    @MainActor
    func normalModeNeutralSavePlanFramingAndEditJPEG() throws {
        // Neutral Normal capture (Lens: None + Film: None, native 1.0× uncropped) → unadjusted save.
        #expect(!AppState.shouldAttachAdjustmentPayload(
            cameraMode: .normal, lensID: nil, filmStockID: nil, cropZoomFactor: 1.0, aspectRatio: .native
        ))
        #expect(!AppState.shouldAttachAdjustmentPayload(
            cameraMode: .normal, lensID: CameraNoneSelection.id, filmStockID: CameraNoneSelection.id,
            cropZoomFactor: 1.0, aspectRatio: .native
        ))
        // Any lens / film / crop / aspect edit keeps the vault adjustment payload.
        #expect(AppState.shouldAttachAdjustmentPayload(
            cameraMode: .film, lensID: "leica_q_28_f17", filmStockID: "vision3_500t_2383",
            cropZoomFactor: 28.0 / 24.0, aspectRatio: .ratio3x2
        ))
        #expect(AppState.shouldAttachAdjustmentPayload(
            cameraMode: .normal, lensID: nil, filmStockID: nil, cropZoomFactor: 28.0 / 24.0, aspectRatio: .native
        ))
        #expect(AppState.shouldAttachAdjustmentPayload(
            cameraMode: .normal, lensID: nil, filmStockID: nil, cropZoomFactor: 1.0, aspectRatio: .ratio3x2
        ))

        // Normal mode with Lens: None must not inherit the previous lens's crop zoom / 3:2 guide.
        let state = AppState()
        let filmLens = try #require(state.selectedLens)
        state.selectLens(filmLens)
        state.setAspectRatio(.native)
        let lensFraming = state.currentCaptureFraming()
        #expect(lensFraming.cropZoomFactor > 1.0 + 1e-6, "test lens must have a digital crop zoom")
        state.setCameraMode(.normal)
        #expect(state.selectedLens == nil)
        let normalFraming = state.currentCaptureFraming()
        #expect(abs(normalFraming.cropZoomFactor - 1.0) < 1e-6)
        #expect(abs(normalFraming.targetFocalLengthMm - normalFraming.physicalBaseFocalMm) < 1e-6)
        #expect(normalFraming.lensNativeGuide == "4:3")
        #expect(abs(state.resolvedViewfinderAspectRatio - 4.0 / 3.0) < 1e-9)
        // Explicit aspect crop in Normal mode is still honoured at native 1.0× zoom.
        state.setAspectRatio(.ratio3x2)
        let croppedNormal = state.currentCaptureFraming()
        #expect(abs(croppedNormal.cropZoomFactor - 1.0) < 1e-6)
        #expect(croppedNormal.aspectRatio == .ratio3x2)
        #expect(abs(state.resolvedViewfinderAspectRatio - 1.5) < 1e-9)

        // PhotoKit edit output: JPEG passthrough; non-JPEG transcodes to a valid upright JPEG.
        let jpeg = try #require(Self.tinyImageData(type: .jpeg))
        #expect(try PhotoKitSaver.makeEditJPEGData(from: jpeg) == jpeg)
        let png = try #require(Self.tinyImageData(type: .png))
        let converted = try PhotoKitSaver.makeEditJPEGData(from: png)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: converted) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.imagePixelDimensions(for: converted) == PhotoKitPixelDimensions(width: 96, height: 64))
        #expect(CGImageSourceCreateWithData(converted as CFData, nil) != nil)
        if let heic = Self.tinyImageData(type: .heic) {
            let fromHEIC = try PhotoKitSaver.makeEditJPEGData(from: heic)
            #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: fromHEIC) == UTType.jpeg.identifier)
            #expect(PhotoKitSaver.imagePixelDimensions(for: fromHEIC) == PhotoKitPixelDimensions(width: 96, height: 64))
        }
        // Rotated input (EXIF orientation 6) is baked upright: orientation 1, dims swapped 96×64 → 64×96.
        let rotatedJPEG = try #require(Self.tinyImageData(type: .jpeg, properties: [kCGImagePropertyOrientation: 6]))
        let bakedJPEG = try PhotoKitSaver.makeEditJPEGData(from: rotatedJPEG)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: bakedJPEG) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.imagePixelDimensions(for: bakedJPEG) == PhotoKitPixelDimensions(width: 64, height: 96))
        let bakedSource = try #require(CGImageSourceCreateWithData(bakedJPEG as CFData, nil))
        let bakedProps = CGImageSourceCopyPropertiesAtIndex(bakedSource, 0, nil) as? [CFString: Any]
        #expect((bakedProps?[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 1)
        if let rotatedHEIC = Self.tinyImageData(type: .heic, properties: [kCGImagePropertyOrientation: 6]) {
            let bakedFromHEIC = try PhotoKitSaver.makeEditJPEGData(from: rotatedHEIC)
            #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: bakedFromHEIC) == UTType.jpeg.identifier)
            #expect(PhotoKitSaver.imagePixelDimensions(for: bakedFromHEIC) == PhotoKitPixelDimensions(width: 64, height: 96))
            let heicSource = try #require(CGImageSourceCreateWithData(bakedFromHEIC as CFData, nil))
            let heicProps = CGImageSourceCopyPropertiesAtIndex(heicSource, 0, nil) as? [CFString: Any]
            #expect((heicProps?[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 1)
        }
    }

    @Test("Camera resume gate is closed while the app is not active (no camera:resumed after backgrounding)")
    func cameraResumeGateRequiresActiveApp() {
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: false
        ))
        #expect(!AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: false
        ))
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false,
            isAppActive: true
        ))
        // Default keeps the legacy call sites active.
        #expect(AppState.shouldResumeCamera(
            isDarkroomPresented: false,
            isCameraSuspended: true,
            isAppInBackground: false,
            hasStarted: true,
            isStartInFlight: false
        ))
    }

    // MARK: - Helpers

    private static func makeLiveDepthMetalTexture(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        bytes: [UInt8]
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: bytesPerRow
                )
            }
        }
        return texture
    }

    private static func tinyImageData(
        type: UTType,
        width: Int = 96,
        height: Int = 64,
        properties: [CFString: Any]? = nil
    ) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let bytes = [UInt8](repeating: 140, count: width * height * 4)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            type.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

/// Minimal `NSObject` stub mirroring an iOS 27.0.1 `CIRAWFilterImpl` that omits SDK-declared
/// selectors: only `boostAmount` and `exposure` respond at runtime.
private final class PartialRAWFilterStub: NSObject {
    @objc var boostAmount: Float = 1.0
    @objc var exposure: Float = 0.0
}

/// Stub mirroring a `CIRAWFilterImpl` that exposes ONLY the CIFilter `input*` KVC keys/selectors
/// (`setInputBoost:`, `inputBoost`, `setInputEV:`, `inputEV`, `setInputDisableGamutMap:`, ...)
/// while omitting the public `CIRAWFilter` property selectors.
private final class InputKeyRAWFilterStub: NSObject {
    @objc var inputBoost: NSNumber = NSNumber(value: 1.0)
    @objc var inputBoostShadowAmount: NSNumber = NSNumber(value: 1.0)
    @objc var inputLocalToneMapAmount: NSNumber = NSNumber(value: 1.0)
    @objc var inputEV: NSNumber = NSNumber(value: 0.0)
    @objc var inputBaselineExposure: NSNumber = NSNumber(value: 0.35)
    @objc var inputBias: NSNumber = NSNumber(value: 1.0)
    @objc var inputDisableGamutMap: NSNumber = NSNumber(value: 0)
    @objc var inputDraftMode: NSNumber = NSNumber(value: 1)
    @objc var inputImageOrientation: NSNumber = NSNumber(value: 6)
    @objc var inputNeutralChromaticityX: NSNumber = NSNumber(value: 0.30)
    @objc var inputNeutralChromaticityY: NSNumber = NSNumber(value: 0.32)
}

/// Stub exposing the public `CIRAWFilter` property selectors (`setBoostAmount:`, `setExposure:`,
/// `setGamutMappingEnabled:`, ...) and no `input*` keys.
private final class PropertyRAWFilterStub: NSObject {
    @objc var boostAmount: Float = 1.0
    @objc var boostShadowAmount: Float = 1.0
    @objc var localToneMapAmount: Float = 1.0
    @objc var exposure: Float = 0.0
    @objc var baselineExposure: Float = 0.35
    @objc var shadowBias: Float = 1.0
    @objc var gamutMappingEnabled: Bool = true
    @objc var draftModeEnabled: Bool = true
    @objc var orientation: UInt32 = 6
}
