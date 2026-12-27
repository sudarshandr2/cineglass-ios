import Foundation
import Photos
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 9B-Fix-2E verification suite:
/// 1. `PhotoKitSaver` UTI / filename / container-header validation (HEIC vs JPEG vs invalid,
///    never mislabeling one format as another).
/// 2. RAW + rendered `.alternatePhoto` pairing is gated on strictly matching dimensions and the
///    save strategy automatically falls back to an unpaired primary `.photo` plus the RAW DNG as
///    its own `.photo` asset (so a rendered photo is never lost to `PHPhotosError` 3300).
/// 3. Strict 12MP default for a cropped Main-sensor lens survives capture/resume reconciliation
///    and explicit 24/48MP selections persist across resume.
@Suite("Stage 9B-Fix-2E PhotoKit save validation, unpaired fallback strategy & strict 12MP default resume preservation")
struct Stage9BFix2ETests {
    private static let jpegMagic = Data([
        0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01
    ])

    private static let heicMagic: Data = {
        var data = Data([0x00, 0x00, 0x00, 0x18])
        data.append(Data("ftypheic".utf8))
        data.append(Data(repeating: 0, count: 8))
        return data
    }()

    private static let rawDNGHeader = Data([0x49, 0x49, 0x2A, 0x00, 0x01, 0x02, 0x03])

    @Test("Encoded container validation detects HEIC vs JPEG, rejects mislabeling and matches filename extensions")
    func utiFilenameHeaderValidation() throws {
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Self.jpegMagic) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Self.heicMagic) == UTType.heic.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Self.jpegMagic) != UTType.heic.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Self.heicMagic) != UTType.jpeg.identifier)

        // ftyp box with generic `mif1` major brand but a compatible `heic` brand resolves to the
        // HEIF/HEIC family (never JPEG).
        var compatibleHEIF = Data([0x00, 0x00, 0x00, 0x18])
        compatibleHEIF.append(Data("ftypmif1".utf8))
        compatibleHEIF.append(Data([0x00, 0x00, 0x00, 0x00]))
        compatibleHEIF.append(Data("heic".utf8))
        let compatibleUTI = try #require(PhotoKitSaver.encodedUniformTypeIdentifier(for: compatibleHEIF))
        #expect(compatibleUTI == UTType.heic.identifier)

        // Pure generic HEIF (`mif1` major, no HEIC brand) maps to `public.heif`.
        var genericHEIF = Data([0x00, 0x00, 0x00, 0x14])
        genericHEIF.append(Data("ftypmif1".utf8))
        genericHEIF.append(Data(repeating: 0, count: 8))
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: genericHEIF) == UTType.heif.identifier)

        // Truncated / unknown / AVIF containers are rejected instead of being mislabeled — even
        // when an AVIF file advertises a compatible generic `mif1` brand.
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Data([0xFF, 0xD8, 0x00])) == nil)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Data("not an image".utf8)) == nil)
        var avif = Data([0x00, 0x00, 0x00, 0x18])
        avif.append(Data("ftypavif".utf8))
        avif.append(Data(repeating: 0, count: 8))
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: avif) == nil)
        var avifCompatibleMif1 = Data([0x00, 0x00, 0x00, 0x18])
        avifCompatibleMif1.append(Data("ftypavif".utf8))
        avifCompatibleMif1.append(Data([0x00, 0x00, 0x00, 0x00]))
        avifCompatibleMif1.append(Data("mif1".utf8))
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: avifCompatibleMif1) == nil)

        // Filename extension always matches the detected UTI.
        #expect(PhotoKitSaver.filenameExtension(forUniformTypeIdentifier: UTType.heic.identifier) == "heic")
        #expect(PhotoKitSaver.filenameExtension(forUniformTypeIdentifier: UTType.heif.identifier) == "heif")
        #expect(PhotoKitSaver.filenameExtension(forUniformTypeIdentifier: UTType.jpeg.identifier) == "jpg")
        #expect(PhotoKitSaver.filenameExtension(forUniformTypeIdentifier: UTType.dng.identifier) == "dng")

        let jpegPlan = try #require(PhotoKitSaver.savePlan(
            encodedData: Self.jpegMagic,
            rawDNGData: nil,
            rawIsPrimary: false
        ))
        let jpegPrimary = try #require(jpegPlan.primary)
        #expect(jpegPrimary.uniformTypeIdentifier == UTType.jpeg.identifier)
        #expect(jpegPrimary.originalFilename.hasSuffix(".jpg"))
        #expect(!jpegPrimary.originalFilename.hasSuffix(".heic"))

        let heicPlan = try #require(PhotoKitSaver.savePlan(
            encodedData: Self.heicMagic,
            rawDNGData: nil,
            rawIsPrimary: false
        ))
        let heicPrimary = try #require(heicPlan.primary)
        #expect(heicPrimary.uniformTypeIdentifier == UTType.heic.identifier)
        #expect(heicPrimary.originalFilename.hasSuffix(".heic"))
        #expect(!heicPrimary.originalFilename.hasSuffix(".jpg"))

        // Unrecognized encoded bytes are never sent as a mislabeled primary; valid RAW still saves.
        let rawOnlyFromBadEncoded = try #require(PhotoKitSaver.savePlan(
            encodedData: Data("garbage".utf8),
            rawDNGData: Self.rawDNGHeader,
            rawIsPrimary: false
        ))
        #expect(rawOnlyFromBadEncoded.primary?.uniformTypeIdentifier == UTType.dng.identifier)
        #expect(rawOnlyFromBadEncoded.primary?.originalFilename.hasSuffix(".dng") == true)

        // Nothing valid in either payload → no plan (save throws encodingFailed before PhotoKit).
        #expect(PhotoKitSaver.savePlan(
            encodedData: Data("garbage".utf8),
            rawDNGData: Data("not dng".utf8),
            rawIsPrimary: false
        ) == nil)
    }

    @Test("RAW + rendered pairing requires identical dimensions and falls back to standalone primary plus its own RAW asset")
    func pairedSaveStrategyAndFallback() throws {
        let dims = PhotoKitPixelDimensions(width: 4032, height: 3024)
        let cropped = PhotoKitPixelDimensions(width: 4000, height: 6000)
        let fullSensor = PhotoKitPixelDimensions(width: 8064, height: 6048)

        // Strict pairing gate: valid distinct formats with IDENTICAL dimensions only.
        #expect(PhotoKitSaver.isPhotoKitPairedSaveValid(
            primaryUTI: UTType.heic.identifier,
            primaryDimensions: dims,
            alternateUTI: UTType.dng.identifier,
            alternateDimensions: dims
        ))
        #expect(!PhotoKitSaver.isPhotoKitPairedSaveValid(
            primaryUTI: UTType.heic.identifier,
            primaryDimensions: cropped,
            alternateUTI: UTType.dng.identifier,
            alternateDimensions: fullSensor
        ))
        #expect(!PhotoKitSaver.isPhotoKitPairedSaveValid(
            primaryUTI: UTType.heic.identifier,
            primaryDimensions: nil,
            alternateUTI: UTType.dng.identifier,
            alternateDimensions: dims
        ))
        #expect(!PhotoKitSaver.isPhotoKitPairedSaveValid(
            primaryUTI: UTType.heic.identifier,
            primaryDimensions: dims,
            alternateUTI: UTType.heic.identifier,
            alternateDimensions: dims
        ))
        #expect(!PhotoKitSaver.isPhotoKitPairedSaveValid(
            primaryUTI: "public.unknown",
            primaryDimensions: dims,
            alternateUTI: UTType.dng.identifier,
            alternateDimensions: dims
        ))

        // Cropped rendered HEIC + header-only RAW DNG (no provable parity): rendered stays the
        // standalone primary `.photo`; RAW is queued as its own `.photo` asset, never `.alternatePhoto`.
        let plan = try #require(PhotoKitSaver.savePlan(
            encodedData: Self.heicMagic,
            rawDNGData: Self.rawDNGHeader,
            rawIsPrimary: false
        ))
        #expect(!plan.isPaired)
        #expect(plan.alternateResources.isEmpty)
        #expect(plan.primary?.kind == .photo)
        #expect(plan.primary?.data == Self.heicMagic)
        let secondary = try #require(plan.standaloneSecondary)
        #expect(secondary.kind == .photo)
        #expect(secondary.data == Self.rawDNGHeader)
        #expect(secondary.uniformTypeIdentifier == UTType.dng.identifier)
        #expect(secondary.originalFilename.hasSuffix(".dng"))

        let fallbackResources = plan.unpairedFallbackResources
        #expect(fallbackResources.count == 2)
        #expect(fallbackResources.allSatisfy { $0.kind == .photo })
        #expect(fallbackResources[0].data == Self.heicMagic)
        #expect(fallbackResources[1].data == Self.rawDNGHeader)

        // Explicit ProRAW-primary capture keeps the DNG primary; companion HEIC is standalone.
        let proRAW = try #require(PhotoKitSaver.savePlan(
            encodedData: Self.heicMagic,
            rawDNGData: Self.rawDNGHeader,
            rawIsPrimary: true
        ))
        #expect(proRAW.primary?.data == Self.rawDNGHeader)
        #expect(proRAW.primary?.uniformTypeIdentifier == UTType.dng.identifier)
        #expect(proRAW.primary?.originalFilename.hasSuffix(".dng") == true)
        #expect(proRAW.alternateResources.isEmpty)
        #expect(proRAW.standaloneSecondary?.data == Self.heicMagic)

        // A genuinely paired plan still converts both resources to standalone `.photo` assets
        // (rendered/primary first) for the automatic PHPhotosError 3300 fallback.
        let primarySpec = PhotoKitResourceSpec(
            kind: .photo,
            data: Self.heicMagic,
            uniformTypeIdentifier: UTType.heic.identifier,
            originalFilename: "CineGlass-test.heic"
        )
        let alternateSpec = PhotoKitResourceSpec(
            kind: .alternatePhoto,
            data: Self.rawDNGHeader,
            uniformTypeIdentifier: UTType.dng.identifier,
            originalFilename: "CineGlass-test-RAW.dng"
        )
        let paired = PhotoKitSavePlan(primary: primarySpec, alternate: alternateSpec, standaloneSecondary: nil)
        #expect(paired.isPaired)
        let pairedFallback = paired.unpairedFallbackResources
        #expect(pairedFallback.count == 2)
        #expect(pairedFallback.allSatisfy { $0.kind == .photo })
        #expect(pairedFallback[0].data == Self.heicMagic)
        #expect(pairedFallback[1].data == Self.rawDNGHeader)

        // PHPhotosError 3300 diagnostic formatting carries domain / code / underlying / userInfo keys.
        let underlying = NSError(
            domain: "CineGlassTestUnderlying",
            code: 7,
            userInfo: [NSLocalizedDescriptionKey: "bad resource"]
        )
        let error = NSError(
            domain: PHPhotosErrorDomain,
            code: 3300,
            userInfo: [
                NSLocalizedDescriptionKey: "The operation couldn’t be completed.",
                "ExtraKey": "value",
                NSUnderlyingErrorKey: underlying
            ]
        )
        #expect(PhotoKitSaver.describeSaveFailure(error).contains("PHPhotosError 3300"))
        let detail = PhotoKitSaver.detailedErrorDescription(error)
        #expect(detail.contains("PHPhotosErrorDomain"))
        #expect(detail.contains("3300"))
        #expect(detail.contains("ExtraKey"))
        #expect(detail.contains("CineGlassTestUnderlying"))
    }

    @Test("Strict 12MP default survives resume reconciliation on the cropped Q 28 Main lens; explicit 24/48MP selections persist")
    @MainActor
    func strict12MPDefaultAcrossResume() async throws {
        let state = AppState()

        // Reference Main 24mm lens + Q 28 (28mm → 1.167× crop): strict 12MP default, no implicit
        // 48MP upgrade.
        #expect(state.captureMode == .nativeFilm)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
        #expect(state.availableResolutionsForCaptureMode.contains(.mp48))

        // Foreground resume reconciliation keeps the strict 12MP default (never auto-bumps).
        for _ in 0..<3 {
            await state.reapplyCaptureModeResolution()
            #expect(state.selectedResolution == .mp12)
            #expect(state.effectiveCaptureResolution == .mp12)
        }

        // Explicit 24MP selection persists across resume reconciliation.
        state.setCaptureResolution(.mp24)
        #expect(state.selectedResolution == .mp24)
        #expect(state.effectiveCaptureResolution == .mp24)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp24)
        #expect(state.effectiveCaptureResolution == .mp24)

        // Explicit 48MP selection persists across resume reconciliation.
        state.setCaptureResolution(.mp48)
        #expect(state.selectedResolution == .mp48)
        #expect(state.effectiveCaptureResolution == .mp48)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp48)
        #expect(state.effectiveCaptureResolution == .mp48)

        // Returning to 12MP is respected.
        state.setCaptureResolution(.mp12)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
    }
}
