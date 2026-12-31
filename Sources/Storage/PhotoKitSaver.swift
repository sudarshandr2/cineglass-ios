import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Typed failures from the PhotoKit save / EXIF export path.
enum PhotoKitSaveError: Error, LocalizedError, Sendable, Equatable {
    case permissionDenied
    case encodingFailed
    /// Photos rejected the asset; `reason` is a concise human-readable cause (permission text or
    /// the exact `NSError` domain/code/message) so a failed save is never opaque.
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Photos permission denied — enable Photos access in Settings to save captures."
        case .encodingFailed:
            "CineGlass could not encode the rendered film image."
        case .saveFailed(let reason):
            "Couldn't save to Photos · \(reason)"
        }
    }
}

/// One Photos resource planned for a `PHAssetCreationRequest` save (pure, unit-testable).
struct PhotoKitResourceSpec: Sendable, Equatable {
    enum Kind: String, Sendable {
        case photo
        case alternatePhoto
    }

    let kind: Kind
    let data: Data
    let uniformTypeIdentifier: String?
    /// Original filename passed to `PHAssetResourceCreationOptions`; its extension always
    /// matches `uniformTypeIdentifier` (`.heic` / `.jpg` / `.png` / `.dng`).
    let originalFilename: String

    /// The same bytes repackaged as a standalone `.photo` resource (used by the automatic unpaired
    /// fallback and when saving RAW DNG bytes as their own Photos asset).
    func asStandalonePhoto() -> PhotoKitResourceSpec {
        PhotoKitResourceSpec(
            kind: .photo,
            data: data,
            uniformTypeIdentifier: uniformTypeIdentifier,
            originalFilename: originalFilename
        )
    }

    /// How this resource is handed to `PHAssetCreationRequest.addResource`:
    ///
    /// * `.inMemoryData` — processed HEIC/JPEG/PNG bytes go through
    ///   `addResource(with:data:options:)` (works for `.photo` and `.alternatePhoto`).
    /// * `.stagedFileURL(shouldMoveFile:)` — RAW DNG bytes are staged as a temporary `.dng` file and
    ///   passed through `addResource(with:fileURL:options:)` with `shouldMoveFile = true`. Photos
    ///   rejects a DNG `.alternatePhoto` passed as in-memory `Data` with `PHPhotosErrorDomain`
    ///   3300 (`invalidResource`) — the device log showed 7/7 paired Film captures falling back to
    ///   a single asset because of this.
    var transport: PhotoKitResourceTransport {
        if uniformTypeIdentifier == UTType.dng.identifier {
            return .stagedFileURL(shouldMoveFile: true)
        }
        return .inMemoryData
    }
}

/// Transport for one `PHAssetCreationRequest` resource (see `PhotoKitResourceSpec.transport`).
enum PhotoKitResourceTransport: Sendable, Equatable {
    case inMemoryData
    case stagedFileURL(shouldMoveFile: Bool)
}

/// A resource materialized for one `PHAssetCreationRequest`: processed bytes stay in memory while
/// RAW DNG resources are staged on disk as a `.dng` file URL.
struct StagedPhotoKitResource: Sendable, Equatable {
    let spec: PhotoKitResourceSpec
    let transport: PhotoKitResourceTransport
    let fileURL: URL?
}

/// Pixel dimensions parsed from an encoded image container (ImageIO metadata), used to gate
/// `.photo` + `.alternatePhoto` RAW pairing because mismatched dimensions / aspect ratio is the
/// documented cause of `PHPhotosErrorDomain` error 3300 (`invalidResource`).
struct PhotoKitPixelDimensions: Sendable, Equatable {
    let width: Int
    let height: Int
}

/// Pure resource plan for one Photos save.
///
/// * `primary` is always the processed `.photo` resource (HEIF / JPEG / PNG), never a DNG when a
///   processed image exists — Photos rejects a DNG `.photo` + HEIF `.alternatePhoto` pair with
///   error 3300. A DNG is only `primary` when no processed image bytes exist at all.
/// * `alternate` is populated when the processed image + DNG pair is strictly PhotoKit-valid
///   (both containers validated, distinct formats, identical pixel dimensions) and is attached as
///   `.alternatePhoto` in the SAME `PHAssetCreationRequest` (one unified RAW+HEIF asset).
/// * `standaloneSecondary` describes the RAW bytes that remain in the CineGlass vault when
///   PhotoKit pairing is not valid; the saver never creates a second standalone Photos tile.
struct PhotoKitSavePlan: Sendable, Equatable {
    let primary: PhotoKitResourceSpec?
    let alternate: PhotoKitResourceSpec?
    let standaloneSecondary: PhotoKitResourceSpec?

    /// Resources attached to ONE `PHAssetCreationRequest` (primary `.photo` + valid `.alternatePhoto`).
    var resources: [PhotoKitResourceSpec] {
        [primary, alternate].compactMap { $0 }
    }

    var isPaired: Bool {
        primary != nil && alternate != nil
    }

    var primaryPhotoData: Data? {
        primary?.data
    }

    var alternateResources: [PhotoKitResourceSpec] {
        alternate.map { [$0] } ?? []
    }
}

/// HEVC-coded HEIF brands that map to `UTType.heic`, generic HEIF brands that map to
/// `UTType.heif` (never mislabeled as JPEG), and AVIF brands that are always rejected.
private let photoKitHEICBrands: Set<String> = [
    "heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"
]
private let photoKitGenericHEIFBrands: Set<String> = ["mif1", "msf1"]
private let photoKitAVIFBrands: Set<String> = ["avif", "avis"]

/// Result of inspecting a Photos asset's `PHAdjustmentData` for the CineGlass vault (Slice 9D).
struct PhotoKitAdjustmentInspection: Sendable, Equatable {
    let assetIdentifier: String?
    let decodeResult: CineGlassAdjustmentDecodeResult
    let sidecars: CineGlassAdjustmentPayload.SidecarAvailability
}

/// Result of saving or editing a Photos asset: the real Photos `localIdentifier` (never
/// `"unknown"`) and whether an existing asset was edited in place via `PHContentEditingOutput`.
struct PhotoKitSaveOutcome: Sendable, Equatable {
    let assetIdentifier: String
    let editedExisting: Bool
    let usedAdjustment: Bool
}

/// PhotoKit saver + custom cinema EXIF encoder for Film V2 renders.
///
/// Off-MainActor actor: requests add-only Photos authorization, embeds lens/film metadata
/// (`ExifLensModel`, 35mm focal length, aperture, shutter, ISO, `TIFFSoftware == "CineGlass"`,
/// structured JSON `ExifUserComment`) and saves the encoded HEIC / JPEG bytes through
/// `PHAssetCreationRequest` so the embedded EXIF survives intact in Apple Photos.
///
/// Slice 9D-Fix-1 canonical two-step PhotoKit edit flow: Step A creates ONE base `PHAsset` per
/// shutter press (processed HEIF/JPEG as `.photo`, optional DNG as `.alternatePhoto` in the same
/// `PHAssetCreationRequest`) and persists the real `localIdentifier`; Step B edits that same asset
/// through `PHContentEditingOutput.renderedContentURL` (JPEG only — HEIC triggers error 3300) with
/// the compact `CineGlassAdjustmentPayload` as `PHAdjustmentData`, so Apple Photos keeps the
/// original version ("Revert to Original") and Darkroom re-edits update the SAME asset in place
/// instead of creating duplicates.
actor PhotoKitSaver {
    static let shared = PhotoKitSaver()

    // MARK: Save

    /// Saves encoded image bytes (HEIC with JPEG fallback) to the Photos library and returns the
    /// real created `PHAsset` local identifier.
    @discardableResult
    func save(encodedData: Data) async throws -> String? {
        try await save(encodedData: encodedData, rawDNGData: nil, rawIsPrimary: false)
    }

    /// Saves ONE Photos asset per shutter press from a canonical base resource set:
    /// * the processed HEIF/JPEG/PNG is always the `.photo` resource (Photos rejects a DNG
    ///   primary paired with a HEIF `.alternatePhoto` with `PHPhotosErrorDomain` 3300);
    /// * a valid DNG is attached as `.alternatePhoto` in the SAME `PHAssetCreationRequest` when
    ///   the pair is strictly PhotoKit-valid (validated containers, distinct formats, identical
    ///   pixel dimensions), so Photos stores one unified RAW+HEIF asset instead of two tiles;
    /// * never saves the RAW as a second standalone asset (that split one press into two tiles).
    /// * `rawIsPrimary` is accepted for source compatibility only: Photos' canonical order always
    ///   keeps the processed image as `.photo` and the RAW as `.alternatePhoto`.
    /// * Processed HEIC/JPEG/PNG bytes are passed in-memory (`addResource(with:data:options:)`);
    ///   RAW DNG resources are staged as temporary `.dng` files and added with
    ///   `addResource(with:fileURL:options:)` + `shouldMoveFile = true` (Photos rejects in-memory
    ///   DNG data with `PHPhotosErrorDomain` 3300) and the staging directory is removed afterwards.
    @discardableResult
    func save(encodedData: Data?, rawDNGData: Data?, rawIsPrimary: Bool) async throws -> String? {
        guard let plan = Self.savePlan(encodedData: encodedData, rawDNGData: rawDNGData, rawIsPrimary: rawIsPrimary),
              let primary = plan.primary,
              !primary.data.isEmpty,
              let primaryUTI = primary.uniformTypeIdentifier,
              !primaryUTI.isEmpty else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed PhotoKitSaveError.encodingFailed — no valid HEIC/JPEG/PNG/DNG container in plan",
                flushImmediately: true
            )
            throw PhotoKitSaveError.encodingFailed
        }
        // Explicit add-only authorization check: request once when undetermined, otherwise honour
        // the current status and surface an actionable reason instead of an opaque failure.
        let status = await Self.requestAddAuthorization()
        let authLabel = Self.authorizationLabel(status)
        let dims = Self.imagePixelDimensions(for: primary.data)
        let dimsText = dims.map { "\($0.width)x\($0.height)" } ?? "unknown"
        let dngIdentifier = UTType.dng.identifier
        let rawBytes = plan.alternate?.data.count
            ?? ((primary.uniformTypeIdentifier == dngIdentifier) ? primary.data.count : 0)
        AppSessionLogger.shared.log(
            .capture,
            "save:request auth=\(authLabel) photoBytes=\(primary.data.count) uti=\(primaryUTI) dims=\(dimsText) rawBytes=\(rawBytes) paired=\(plan.isPaired) album=false",
            flushImmediately: true
        )
        guard status == .authorized || status == .limited else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:denied auth=\(authLabel)",
                flushImmediately: true
            )
            throw PhotoKitSaveError.permissionDenied
        }

        var resources: [PhotoKitResourceSpec] = [primary.asStandalonePhoto()]
        if let alternate = plan.alternate {
            resources.append(alternate)
        }
        let started = ContinuousClock.now
        do {
            let creation = try await Self.createBaseAsset(resources: resources)
            AppSessionLogger.shared.log(
                .capture,
                "save:ok assetId=\(creation.identifier) elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=\(creation.usedSingleFallback ? "single" : "none") secondary=none",
                flushImmediately: true
            )
            return creation.identifier
        } catch {
            let nsError = error as NSError
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed \(Self.detailedErrorDescription(nsError))",
                flushImmediately: true
            )
            if let typed = error as? PhotoKitSaveError { throw typed }
            throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(nsError))
        }
    }

    // MARK: Slice 9D non-destructive PHAdjustmentData vault

    /// Saves a new capture through Apple's canonical two-step PhotoKit edit flow:
    ///
    /// **Step A — one base asset:** a single `PHAssetCreationRequest` stores the processed
    /// HEIF/JPEG as `.photo` and (when PhotoKit-valid) the untouched DNG as `.alternatePhoto`
    /// (HEIF first, DNG second — Photos rejects a DNG `.photo` + HEIF `.alternatePhoto` pair with
    /// `PHPhotosErrorDomain` 3300). The created `placeholderForCreatedAsset.localIdentifier` is
    /// captured immediately and persisted as the real asset id (never `"unknown"`).
    ///
    /// **Step B — non-destructive edit:** the created asset is fetched by that identifier and the
    /// rendered output is written as **JPEG** to `PHContentEditingOutput.renderedContentURL`
    /// (PhotoKit rejects HEIC at `renderedContentURL` with error 3300) together with the compact
    /// `CineGlassAdjustmentPayload` as `PHAdjustmentData`. Photos shows native **Revert to
    /// Original** and later CineGlass re-edits update this same asset.
    ///
    /// `rawIsPrimary` is accepted for source compatibility only; Photos' canonical order always
    /// places the processed image first and the DNG second. If the edit commit fails after the
    /// base asset was created, the real asset identifier is still returned (no duplicate asset is
    /// ever created), so the Darkroom can retry the in-place edit later.
    @discardableResult
    func saveWithAdjustment(
        encodedData: Data?,
        originalBaseData: Data?,
        rawDNGData: Data?,
        rawIsPrimary: Bool,
        adjustment: CineGlassAdjustmentPayload?
    ) async throws -> String? {
        guard let adjustment else {
            return try await save(encodedData: encodedData, rawDNGData: rawDNGData, rawIsPrimary: rawIsPrimary)
        }
        let outcome = try await performAdjustedSave(
            renderedData: encodedData,
            originalBaseData: originalBaseData,
            rawDNGData: rawDNGData,
            adjustment: adjustment
        )
        return outcome.assetIdentifier
    }

    /// Saves a Darkroom re-edit back to the existing Photos asset it came from through
    /// `PHContentEditingOutput(contentEditingInput:)` with the rendered output encoded as **JPEG**
    /// and a fresh `CineGlassAdjustmentPayload` (no duplicate library entry, native Revert to
    /// Original). Only creates a new adjusted asset when `existingAssetIdentifier` is missing or
    /// the asset no longer exists in Photos; an in-place edit failure on an existing asset throws
    /// instead of silently duplicating it.
    @discardableResult
    func saveEdit(
        encodedData: Data,
        originalBaseData: Data?,
        rawDNGData: Data? = nil,
        adjustment: CineGlassAdjustmentPayload,
        existingAssetIdentifier: String?
    ) async throws -> PhotoKitSaveOutcome {
        guard !encodedData.isEmpty else { throw PhotoKitSaveError.encodingFailed }
        let adjustmentData = try Self.validatedAdjustmentData(adjustment)
        let sessionLabel = adjustment.sessionID
        let normalizedExisting: String? = {
            guard let raw = existingAssetIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty, raw.lowercased() != "unknown" else {
                return nil
            }
            return raw
        }()
        if let existingAssetIdentifier = normalizedExisting {
            let status = await Self.requestReadWriteAuthorization()
            guard status == .authorized || status == .limited else {
                AppSessionLogger.shared.log(
                    .export,
                    level: .error,
                    "save:denied auth=\(Self.authorizationLabel(status))",
                    flushImmediately: true
                )
                throw PhotoKitSaveError.permissionDenied
            }
            let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [existingAssetIdentifier], options: nil)
            if fetched.firstObject != nil {
                let started = ContinuousClock.now
                do {
                    let jpegData = try Self.makeEditJPEGData(from: encodedData)
                    try await Self.performContentEdit(
                        assetIdentifier: existingAssetIdentifier,
                        jpegData: jpegData,
                        adjustmentData: adjustmentData
                    )
                    AppSessionLogger.shared.log(
                        .export,
                        "save:ok assetId=\(existingAssetIdentifier) elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=none edited=true",
                        flushImmediately: true
                    )
                    AppSessionLogger.shared.log(
                        .capture,
                        "vault:save assetId=\(existingAssetIdentifier) sessionId=\(sessionLabel) bytes=\(adjustmentData.count) mode=edited",
                        flushImmediately: true
                    )
                    return PhotoKitSaveOutcome(
                        assetIdentifier: existingAssetIdentifier,
                        editedExisting: true,
                        usedAdjustment: true
                    )
                } catch {
                    let nsError = error as NSError
                    AppSessionLogger.shared.log(
                        .export,
                        level: .error,
                        "save:edit-failed assetId=\(existingAssetIdentifier) \(Self.detailedErrorDescription(nsError)) — keeping asset unchanged (no duplicate)",
                        flushImmediately: true
                    )
                    if let typed = error as? PhotoKitSaveError { throw typed }
                    throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(nsError))
                }
            }
            AppSessionLogger.shared.log(
                .export,
                level: .warning,
                "save:edit-missing assetId=\(existingAssetIdentifier) — creating new adjusted asset",
                flushImmediately: true
            )
        }
        let outcome = try await performAdjustedSave(
            renderedData: encodedData,
            originalBaseData: originalBaseData ?? encodedData,
            rawDNGData: rawDNGData,
            adjustment: adjustment
        )
        return PhotoKitSaveOutcome(
            assetIdentifier: outcome.assetIdentifier,
            editedExisting: false,
            usedAdjustment: outcome.usedAdjustment
        )
    }

    // MARK: Canonical two-step base creation + JPEG content edit

    /// Step A + Step B for a newly created asset: create ONE base asset (processed HEIF/JPEG
    /// `.photo` + optional DNG `.alternatePhoto`), persist the real local identifier, then commit
    /// the rendered JPEG + `PHAdjustmentData` as a non-destructive edit on that same asset.
    private func performAdjustedSave(
        renderedData: Data?,
        originalBaseData: Data?,
        rawDNGData: Data?,
        adjustment: CineGlassAdjustmentPayload
    ) async throws -> PhotoKitSaveOutcome {
        let adjustmentData = try Self.validatedAdjustmentData(adjustment)
        let sessionLabel = adjustment.sessionID
        let readWrite = await Self.requestReadWriteAuthorization()
        let addOnly = await Self.requestAddAuthorization()
        let canEdit = readWrite == .authorized || readWrite == .limited
        let canAdd = addOnly == .authorized || addOnly == .limited
        let authLabel = Self.authorizationLabel(canEdit ? readWrite : addOnly)
        guard canEdit || canAdd else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:denied auth=\(authLabel)",
                flushImmediately: true
            )
            throw PhotoKitSaveError.permissionDenied
        }

        let timestamp = Date()
        let renderedUTI = renderedData.flatMap { $0.isEmpty ? nil : Self.encodedUniformTypeIdentifier(for: $0) }
        let resources = Self.baseAssetResourcePlan(
            renderedData: renderedData,
            originalBaseData: originalBaseData,
            rawDNGData: rawDNGData,
            timestamp: timestamp
        )
        let rawBytes = resources.first(where: {
            $0.kind == .alternatePhoto || $0.uniformTypeIdentifier == UTType.dng.identifier
        })?.data.count ?? 0
        guard let primary = resources.first else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed PhotoKitSaveError.encodingFailed — no valid HEIC/JPEG/PNG/DNG base resource",
                flushImmediately: true
            )
            throw PhotoKitSaveError.encodingFailed
        }
        let dims = Self.imagePixelDimensions(for: primary.data)
        let dimsText = dims.map { "\($0.width)x\($0.height)" } ?? "unknown"
        AppSessionLogger.shared.log(
            .capture,
            "save:request auth=\(authLabel) photoBytes=\(primary.data.count) uti=\(primary.uniformTypeIdentifier ?? "none") dims=\(dimsText) rawBytes=\(rawBytes) paired=\(resources.count > 1) album=false adjusted=true",
            flushImmediately: true
        )

        let started = ContinuousClock.now
        let creation: (identifier: String, usedSingleFallback: Bool)
        do {
            creation = try await Self.createBaseAsset(resources: resources)
        } catch {
            let nsError = error as NSError
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "save:failed \(Self.detailedErrorDescription(nsError))",
                flushImmediately: true
            )
            if let typed = error as? PhotoKitSaveError { throw typed }
            throw PhotoKitSaveError.saveFailed(Self.describeSaveFailure(nsError))
        }
        let assetID = creation.identifier

        var edited = false
        var modeLabel = "base-only"
        if canEdit, let renderedData, !renderedData.isEmpty, renderedUTI != nil {
            do {
                let jpegData = try Self.makeEditJPEGData(from: renderedData)
                try await Self.performContentEdit(
                    assetIdentifier: assetID,
                    jpegData: jpegData,
                    adjustmentData: adjustmentData
                )
                edited = true
                modeLabel = "adjusted"
            } catch {
                let nsError = error as NSError
                AppSessionLogger.shared.log(
                    .capture,
                    level: .warning,
                    "save:edit-failed assetId=\(assetID) \(Self.detailedErrorDescription(nsError)) — base asset kept (no duplicate)",
                    flushImmediately: true
                )
                modeLabel = "edit-failed"
            }
        } else if !canEdit {
            AppSessionLogger.shared.log(
                .capture,
                level: .warning,
                "save:edit-skipped assetId=\(assetID) auth=\(authLabel) — base asset kept"
            )
            modeLabel = "base-only"
        }
        AppSessionLogger.shared.log(
            .capture,
            "save:ok assetId=\(assetID) elapsedMs=\(Self.elapsedMilliseconds(since: started)) fallback=\(creation.usedSingleFallback ? "single" : "none") edited=\(edited) secondary=none",
            flushImmediately: true
        )
        AppSessionLogger.shared.log(
            .capture,
            "vault:save assetId=\(assetID) sessionId=\(sessionLabel) bytes=\(adjustmentData.count) mode=\(modeLabel)",
            flushImmediately: true
        )
        return PhotoKitSaveOutcome(
            assetIdentifier: assetID,
            editedExisting: false,
            usedAdjustment: edited
        )
    }

    /// Pure Step A base-resource plan: `.photo` processed HEIF/JPEG/PNG first, optional
    /// `.alternatePhoto` DNG second (ProRAW Max / Native Film always attempt one unified
    /// RAW+HEIF `PHAssetCreationRequest`), or a single `.photo` DNG when no processed image exists.
    /// The RAW alternate goes through the exact same strict pairing gate as `savePlan` (distinct
    /// formats + identical dimensions): unpaired RAW stays in the CineGlass vault, never a second
    /// Photos tile and never a mismatched `.alternatePhoto` (PHPhotosErrorDomain 3300).
    nonisolated static func baseAssetResourcePlan(
        renderedData: Data?,
        originalBaseData: Data?,
        rawDNGData: Data?,
        timestamp: Date = Date()
    ) -> [PhotoKitResourceSpec] {
        let stem = filenameStem(timestamp: timestamp)
        let renderedUTI = renderedData.flatMap { $0.isEmpty ? nil : encodedUniformTypeIdentifier(for: $0) }
        // The base `.photo` is always a processed image when one exists: a DNG passed as
        // `originalBaseData` is never selected as the base over rendered output.
        let basePhoto: (data: Data, uti: String)? = {
            if let originalBaseData, !originalBaseData.isEmpty,
               !isValidDNGContainer(originalBaseData),
               let uti = encodedUniformTypeIdentifier(for: originalBaseData) {
                return (originalBaseData, uti)
            }
            if let renderedData, !renderedData.isEmpty, let renderedUTI {
                return (renderedData, renderedUTI)
            }
            return nil
        }()
        let rawBytes: Data? = {
            if let rawDNGData, !rawDNGData.isEmpty, isValidDNGContainer(rawDNGData) {
                return rawDNGData
            }
            if let originalBaseData, !originalBaseData.isEmpty, isValidDNGContainer(originalBaseData) {
                return originalBaseData
            }
            return nil
        }()
        let rawSpec: PhotoKitResourceSpec? = rawBytes.map { data in
            PhotoKitResourceSpec(
                kind: .photo,
                data: data,
                uniformTypeIdentifier: UTType.dng.identifier,
                originalFilename: originalFilename(
                    stem: stem + "-RAW",
                    uniformTypeIdentifier: UTType.dng.identifier
                )
            )
        }
        guard let basePhoto else {
            return rawSpec.map { [$0] } ?? []
        }
        let photoSpec = PhotoKitResourceSpec(
            kind: .photo,
            data: basePhoto.data,
            uniformTypeIdentifier: basePhoto.uti,
            originalFilename: originalFilename(stem: stem, uniformTypeIdentifier: basePhoto.uti)
        )
        guard let rawSpec,
              let alternate = pairedAlternateSpec(photo: photoSpec, raw: rawSpec) else {
            return [photoSpec]
        }
        return [photoSpec, alternate]
    }

    /// Returns the validated `.alternatePhoto` DNG spec for a `.photo` base resource, or `nil`
    /// when PhotoKit pairing is not provably valid (distinct formats, matching dimensions).
    nonisolated static func pairedAlternateSpec(
        photo: PhotoKitResourceSpec,
        raw: PhotoKitResourceSpec
    ) -> PhotoKitResourceSpec? {
        guard isPhotoKitPairedSaveValid(
            primaryUTI: photo.uniformTypeIdentifier,
            primaryDimensions: imagePixelDimensions(for: photo.data),
            alternateUTI: raw.uniformTypeIdentifier,
            alternateDimensions: imagePixelDimensions(for: raw.data)
        ) else {
            return nil
        }
        return PhotoKitResourceSpec(
            kind: .alternatePhoto,
            data: raw.data,
            uniformTypeIdentifier: raw.uniformTypeIdentifier,
            originalFilename: raw.originalFilename
        )
    }

    /// Step B: fetch the Photos asset, request a content-editing input, write the rendered JPEG
    /// to `output.renderedContentURL` with the CineGlass `PHAdjustmentData`, and commit the edit.
    nonisolated private static func performContentEdit(
        assetIdentifier: String,
        jpegData: Data,
        adjustmentData: Data
    ) async throws {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [assetIdentifier], options: nil)
        guard let asset = fetched.firstObject else {
            throw PhotoKitSaveError.saveFailed("The linked Photos asset no longer exists.")
        }
        let inputBox = try await requestContentEditingInput(for: asset)
        guard let input = inputBox.value else {
            throw PhotoKitSaveError.saveFailed("Photos did not provide an editable input for this asset.")
        }
        // Photos rejects non-JPEG edit output with PHPhotosErrorDomain 3302 (invalidResource).
        guard encodedUniformTypeIdentifier(for: jpegData) == UTType.jpeg.identifier else {
            throw PhotoKitSaveError.encodingFailed
        }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(
            formatIdentifier: CineGlassAdjustmentPayload.formatIdentifier,
            formatVersion: CineGlassAdjustmentPayload.formatVersion,
            data: adjustmentData
        )
        try jpegData.write(to: output.renderedContentURL, options: .atomic)
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetChangeRequest(for: asset)
            request.contentEditingOutput = output
        }
    }

    /// Transcodes rendered output bytes (HEIC/HEIF or JPEG) into the **JPEG** payload that
    /// `PHContentEditingOutput.renderedContentURL` requires (PhotoKit rejects HEIC with 3300 and
    /// invalid edit output with 3302).
    ///
    /// The image is decoded with its EXIF orientation baked in (Apple requires edited content to
    /// be upright with orientation "up") and re-encoded as a clean JPEG carrying only
    /// `kCGImagePropertyOrientation = 1` — never copying HEIC-specific source property
    /// dictionaries that can produce an invalid edit resource (`PHPhotosErrorDomain` 3302).
    nonisolated static func makeEditJPEGData(from data: Data) throws -> Data {
        guard !data.isEmpty else { throw PhotoKitSaveError.encodingFailed }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw PhotoKitSaveError.encodingFailed
        }
        let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let sourceOrientation = (sourceProperties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // JPEGs pass through verbatim only when already upright with orientation 1; a rotated
        // JPEG (imported / external) is baked upright and re-encoded clean like HEIC input.
        if encodedUniformTypeIdentifier(for: data) == UTType.jpeg.identifier, sourceOrientation == 1 {
            return data
        }
        let image = try uprightEditImage(from: source)
        let properties: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        // Stage 13A: preserve an embedded ISO 21496-1 / Apple HDR gain map across the JPEG edit
        // transcode. Core Image's SDR+HDR writer regenerates the ISO 21496-1 gain map container
        // while keeping the SDR base exact (ImageIO's direct ISOGainMap auxiliary path rejects
        // valid dictionaries on iOS 26 Simulator).
        let hasGainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            0,
            kCGImageAuxiliaryDataTypeISOGainMap
        ) != nil || CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            0,
            kCGImageAuxiliaryDataTypeHDRGainMap
        ) != nil
        if hasGainMap, sourceOrientation == 1 {
            let sdrCI = CIImage(cgImage: image).settingProperties([kCGImagePropertyOrientation as String: 1])
            let colorSpace = image.colorSpace
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()
            func writePreservingGainMap(_ hdrCI: CIImage) -> Data? {
                guard let jpeg = writeCoreImageRepresentation(
                    sdrCI: sdrCI,
                    hdrCI: hdrCI,
                    typeIdentifier: UTType.jpeg.identifier as CFString,
                    colorSpace: colorSpace,
                    format: .RGBA8,
                    quality: 0.95
                ), encodedUniformTypeIdentifier(for: jpeg) == UTType.jpeg.identifier,
                   HDRGainMapExporter.containsGainMapAuxiliaryData(jpeg) else {
                    return nil
                }
                return jpeg
            }
            // Prefer Core Image's gain-map reader; fall back to expanding the HDR source, then
            // to rebuilding the HDR image from the ISO 21496-1 auxiliary bitmap.
            if let gainMapCI = CIImage(data: data, options: [.auxiliaryHDRGainMap: true]) {
                let applied = sdrCI.applyingGainMap(gainMapCI)
                if applied !== sdrCI, let jpeg = writePreservingGainMap(applied) {
                    return jpeg
                }
            }
            if let expanded = CIImage(data: data, options: [.expandToHDR: true]),
               let jpeg = writePreservingGainMap(expanded) {
                return jpeg
            }
            if let rebuilt = makeEditHDRFromAuxiliary(source: source, sdrCI: sdrCI),
               let jpeg = writePreservingGainMap(rebuilt) {
                return jpeg
            }
        }
        guard let jpeg = encode(
            image,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: 0.95,
            gainMap: nil
        ),
              encodedUniformTypeIdentifier(for: jpeg) == UTType.jpeg.identifier else {
            throw PhotoKitSaveError.encodingFailed
        }
        return jpeg
    }

    /// Decodes the source image with any EXIF orientation applied (upright pixels), preferring the
    /// full-resolution image when already upright and ImageIO's transform-aware thumbnail path
    /// otherwise.
    nonisolated private static func uprightEditImage(from source: CGImageSource) throws -> CGImage {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxPixelSize = max(max(pixelWidth, pixelHeight), 1)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        // A rotated source must be baked upright; never fall back to un-rotated pixels with
        // orientation 1 (that would emit a sideways edit).
        guard let transformed = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PhotoKitSaveError.encodingFailed
        }
        return transformed
    }

    /// Reads the `PHAdjustmentData` recipe for a Photos asset and resolves the vault sidecar
    /// availability for CineGlass payloads. Never throws: foreign / missing / version-mismatched
    /// adjustment data returns a typed result so the Darkroom opens a standard non-destructive edit.
    func inspectAdjustment(
        forAssetIdentifier identifier: String,
        sessionStore: DarkroomSessionStore
    ) async -> PhotoKitAdjustmentInspection {
        let status = await Self.requestReadWriteAuthorization()
        guard status == .authorized || status == .limited else {
            return PhotoKitAdjustmentInspection(assetIdentifier: identifier, decodeResult: .missing, sidecars: .none)
        }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = fetched.firstObject else {
            return PhotoKitAdjustmentInspection(assetIdentifier: identifier, decodeResult: .missing, sidecars: .none)
        }
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            CineGlassAdjustmentCodec.canHandle(
                formatIdentifier: data.formatIdentifier,
                formatVersion: data.formatVersion
            )
        }
        let inputBox = await withCheckedContinuation { (continuation: CheckedContinuation<ContentEditingInputBox, Never>) in
            asset.requestContentEditingInput(with: options) { contentInput, _ in
                continuation.resume(returning: ContentEditingInputBox(value: contentInput))
            }
        }
        let adjustment = inputBox.value?.adjustmentData
        let result = CineGlassAdjustmentCodec.decode(
            formatIdentifier: adjustment?.formatIdentifier,
            formatVersion: adjustment?.formatVersion,
            data: adjustment?.data
        )
        var sidecars: CineGlassAdjustmentPayload.SidecarAvailability = .none
        if let payload = result.restoredPayload, let sessionID = UUID(uuidString: payload.sessionID) {
            sidecars = await sessionStore.sidecarAvailability(for: sessionID)
        }
        return PhotoKitAdjustmentInspection(assetIdentifier: identifier, decodeResult: result, sidecars: sidecars)
    }

    nonisolated private static func validatedAdjustmentData(_ payload: CineGlassAdjustmentPayload) throws -> Data {
        let data = try CineGlassAdjustmentCodec.encode(payload)
        guard data.count <= CineGlassAdjustmentPayload.maximumEncodedBytes else {
            throw PhotoKitSaveError.encodingFailed
        }
        return data
    }

    /// Creates ONE base `PHAsset` from the ordered resources (`.photo` processed image first,
    /// optional `.alternatePhoto` DNG second). If the paired request is rejected by Photos (e.g.
    /// error 3300), retries with the `.photo` base alone so the shutter press never creates two
    /// separate Photos tiles. Returns the real `localIdentifier` (never `"unknown"`).
    nonisolated private static func createBaseAsset(
        resources: [PhotoKitResourceSpec]
    ) async throws -> (identifier: String, usedSingleFallback: Bool) {
        do {
            let identifier = try await createAsset(resources: resources)
            return (identifier, false)
        } catch let error as PhotoKitSaveError {
            // Identifier validation failure after performChanges does NOT mean no asset was
            // created — never retry (that would create a duplicate asset).
            throw error
        } catch where resources.count > 1 && (error as NSError).domain == PHPhotosErrorDomain {
            let nsError = error as NSError
            AppSessionLogger.shared.log(
                .capture,
                level: .warning,
                "save:paired-failed \(detailedErrorDescription(nsError)) — retrying single base asset",
                flushImmediately: true
            )
            let identifier = try await createAsset(resources: Array(resources.prefix(1)))
            return (identifier, true)
        } catch {
            throw error
        }
    }

    /// Performs one `PHAssetCreationRequest` with `.photo` added before any `.alternatePhoto`
    /// resource (canonical PhotoKit RAW+HEIF order) and captures the created asset identifier.
    ///
    /// Processed HEIC/JPEG/PNG resources are added in-memory (`addResource(with:data:options:)`);
    /// RAW DNG resources are staged as temporary `.dng` files and added with
    /// `addResource(with:fileURL:options:)` + `shouldMoveFile = true` (Photos rejects in-memory DNG
    /// data with `PHPhotosErrorDomain` 3300 `invalidResource`). The staging directory is removed
    /// after the change block completes.
    nonisolated private static func createAsset(resources: [PhotoKitResourceSpec]) async throws -> String {
        let stagingDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassPhotoKit-\(UUID().uuidString)", isDirectory: true)
        // Register cleanup before staging so a partial DNG write can never leak the temp directory.
        defer { try? FileManager.default.removeItem(at: stagingDirectory) }
        let staged = try stageResources(resources, directory: stagingDirectory)
        let box = AssetCreationIdentifierBox()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            for resource in staged {
                guard let uti = resource.spec.uniformTypeIdentifier, !uti.isEmpty else { continue }
                let options = PHAssetResourceCreationOptions()
                let type: PHAssetResourceType = resource.spec.kind == .alternatePhoto ? .alternatePhoto : .photo
                switch resource.transport {
                case .inMemoryData:
                    options.uniformTypeIdentifier = uti
                    options.originalFilename = resource.spec.originalFilename
                    request.addResource(with: type, data: resource.spec.data, options: options)
                case .stagedFileURL(let shouldMoveFile):
                    // File-URL resources carry their format through the `.dng` extension (Apple's
                    // canonical ProRAW pairing sample sets only `shouldMoveFile`).
                    options.shouldMoveFile = shouldMoveFile
                    guard let fileURL = resource.fileURL else { continue }
                    request.addResource(with: type, fileURL: fileURL, options: options)
                }
            }
            if let identifier = request.placeholderForCreatedAsset?.localIdentifier {
                box.set(identifier)
            }
        }
        return try validatedAssetIdentifier(box.get())
    }

    /// Materializes `resources` for one `PHAssetCreationRequest`: `.inMemoryData` resources are
    /// passed through untouched; `.stagedFileURL` resources (RAW DNG) are written to `directory`
    /// with a `.dng` extension. Pure file staging, unit-testable without PhotoKit.
    nonisolated static func stageResources(
        _ resources: [PhotoKitResourceSpec],
        directory: URL
    ) throws -> [StagedPhotoKitResource] {
        var staged: [StagedPhotoKitResource] = []
        var needsDirectory = false
        for resource in resources {
            if case .stagedFileURL = resource.transport {
                needsDirectory = true
            }
        }
        if needsDirectory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for resource in resources {
            switch resource.transport {
            case .inMemoryData:
                staged.append(StagedPhotoKitResource(spec: resource, transport: .inMemoryData, fileURL: nil))
            case .stagedFileURL(let shouldMoveFile):
                let url = directory.appendingPathComponent(stagedFilename(for: resource), isDirectory: false)
                try resource.data.write(to: url, options: .atomic)
                staged.append(
                    StagedPhotoKitResource(
                        spec: resource,
                        transport: .stagedFileURL(shouldMoveFile: shouldMoveFile),
                        fileURL: url
                    )
                )
            }
        }
        return staged
    }

    /// Ensures a staged RAW file always carries the `.dng` extension matching its UTI (Photos
    /// identifies a file-URL RAW resource by its `.dng` extension).
    nonisolated static func stagedFilename(for resource: PhotoKitResourceSpec) -> String {
        let original = resource.originalFilename
        let stem = (original as NSString).deletingPathExtension
        let base = stem.isEmpty ? "CineGlass-RAW" : stem
        return "\(base).dng"
    }

    /// Rejects missing, empty or sentinel (`"unknown"`) Photos identifiers so a created asset id
    /// is always real and persistable on the session record.
    nonisolated static func validatedAssetIdentifier(_ identifier: String?) throws -> String {
        guard let identifier else {
            throw PhotoKitSaveError.saveFailed("Photos did not return a created asset identifier.")
        }
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "unknown" else {
            throw PhotoKitSaveError.saveFailed("Photos returned an invalid asset identifier.")
        }
        return trimmed
    }

    nonisolated private static func requestReadWriteAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    nonisolated private static func requestContentEditingInput(for asset: PHAsset) async throws -> ContentEditingInputBox {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            CineGlassAdjustmentCodec.canHandle(
                formatIdentifier: data.formatIdentifier,
                formatVersion: data.formatVersion
            )
        }
        let box = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ContentEditingInputBox, Error>) in
            asset.requestContentEditingInput(with: options) { input, info in
                if let input {
                    continuation.resume(returning: ContentEditingInputBox(value: input))
                } else {
                    let message = (info[PHContentEditingInputErrorKey] as? NSError)?.localizedDescription
                        ?? "Photos did not provide an editable input for this asset."
                    continuation.resume(throwing: PhotoKitSaveError.saveFailed(message))
                }
            }
        }
        return box
    }

    /// Concise human-readable reason for a rejected Photos save (never opaque): domain + code when
    /// available, always paired with the underlying localized description.
    nonisolated static func describeSaveFailure(_ error: NSError) -> String {
        let message = error.localizedDescription
        let code = error.domain == PHPhotosErrorDomain
            ? "PHPhotosError \(error.code)"
            : "\(error.domain) \(error.code)"
        return message.isEmpty ? code : "\(message) (\(code))"
    }

    /// Full diagnostic text for a Photos save failure: domain, code, localized description and
    /// every `userInfo` key, including nested underlying errors.
    nonisolated static func detailedErrorDescription(_ error: NSError) -> String {
        Self.errorSegments(error, depth: 0).joined(separator: " | ")
    }

    nonisolated private static func errorSegments(_ error: NSError, depth: Int) -> [String] {
        guard depth <= 2 else { return [] }
        let keys = error.userInfo.keys.sorted().joined(separator: ",")
        let label = depth == 0 ? "error" : "underlying\(depth - 1)"
        var segments = [
            "\(label)=domain:\(error.domain) code:\(error.code) desc:\(error.localizedDescription) userInfoKeys:[\(keys)]"
        ]
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            segments.append(contentsOf: Self.errorSegments(underlying, depth: depth + 1))
        }
        if let multiple = error.userInfo["NSMultipleUnderlyingErrorsKey"] as? [NSError] {
            for (index, nested) in multiple.enumerated() where index < 3 {
                segments.append(contentsOf: Self.errorSegments(nested, depth: depth + 1))
            }
        }
        return segments
    }

    /// Pure resource planner shared by `save` and tests.
    ///
    /// Encoded bytes are accepted only when they start with a valid HEIC/HEIF (`ftyp`), JPEG
    /// (`FF D8 FF`) or PNG container header, and RAW bytes only with a valid TIFF/DNG header.
    /// Any such bytes are assigned a UTI and filename extension that match the detected format.
    ///
    /// Photos' canonical resource order is always `.photo` = processed image (HEIC/JPEG/PNG) first,
    /// `.alternatePhoto` = DNG second; a DNG primary with a HEIF `.alternatePhoto` is rejected with
    /// `PHPhotosErrorDomain` 3300, so `rawIsPrimary` never inverts that order. `.alternatePhoto`
    /// pairing is planned only when both resources are valid and have identical ImageIO pixel
    /// dimensions; otherwise the rendered image stays a single standalone `.photo` and the RAW
    /// is kept out of Photos (`standaloneSecondary` — never saved as a second duplicate tile).
    static func savePlan(
        encodedData: Data?,
        rawDNGData: Data?,
        rawIsPrimary: Bool,
        timestamp: Date = Date()
    ) -> PhotoKitSavePlan? {
        let encoded = encodedData.flatMap { $0.isEmpty ? nil : $0 }
        let raw = rawDNGData.flatMap { $0.isEmpty ? nil : $0 }
        let encodedUTI = encoded.flatMap { encodedUniformTypeIdentifier(for: $0) }
        let rawUTI = raw.flatMap { isValidDNGContainer($0) ? UTType.dng.identifier : nil }
        guard encodedUTI != nil || rawUTI != nil else { return nil }

        let stem = filenameStem(timestamp: timestamp)
        let encodedSpec: PhotoKitResourceSpec? = {
            guard let encoded, let encodedUTI else { return nil }
            return PhotoKitResourceSpec(
                kind: .photo,
                data: encoded,
                uniformTypeIdentifier: encodedUTI,
                originalFilename: originalFilename(stem: stem, uniformTypeIdentifier: encodedUTI)
            )
        }()
        let rawSpec: PhotoKitResourceSpec? = {
            guard let raw, let rawUTI else { return nil }
            return PhotoKitResourceSpec(
                kind: .photo,
                data: raw,
                uniformTypeIdentifier: rawUTI,
                originalFilename: originalFilename(stem: stem + "-RAW", uniformTypeIdentifier: rawUTI)
            )
        }()

        let primary: PhotoKitResourceSpec
        let candidateAlternate: PhotoKitResourceSpec?
        if let encodedSpec {
            // Processed image is ALWAYS `.photo`; `rawIsPrimary` never promotes the DNG over it.
            primary = encodedSpec
            candidateAlternate = rawSpec
        } else if let rawSpec {
            primary = rawSpec
            candidateAlternate = nil
        } else {
            return nil
        }

        if let candidateAlternate,
           let alternate = pairedAlternateSpec(photo: primary, raw: candidateAlternate) {
            return PhotoKitSavePlan(primary: primary, alternate: alternate, standaloneSecondary: nil)
        }
        return PhotoKitSavePlan(
            primary: primary,
            alternate: nil,
            standaloneSecondary: candidateAlternate?.asStandalonePhoto()
        )
    }

    /// Strict gate for attaching a second image/RAW resource to the same `PHAsset` as
    /// `.alternatePhoto`: both UTIs must be known distinct image/DNG formats and their pixel
    /// dimensions must be identical (mismatched dimensions/aspect ratio triggers
    /// `PHPhotosErrorDomain` 3300). Unknown dimensions are never paired.
    nonisolated static func isPhotoKitPairedSaveValid(
        primaryUTI: String?,
        primaryDimensions: PhotoKitPixelDimensions?,
        alternateUTI: String?,
        alternateDimensions: PhotoKitPixelDimensions?
    ) -> Bool {
        guard let primaryUTI, let alternateUTI,
              let primaryDimensions, let alternateDimensions else {
            return false
        }
        guard primaryDimensions.width > 0, primaryDimensions.height > 0 else { return false }
        let supportedUTIs: Set<String> = [
            UTType.heic.identifier,
            UTType.heif.identifier,
            UTType.jpeg.identifier,
            UTType.png.identifier,
            UTType.dng.identifier
        ]
        guard supportedUTIs.contains(primaryUTI), supportedUTIs.contains(alternateUTI) else { return false }
        guard primaryUTI != alternateUTI else { return false }
        return primaryDimensions == alternateDimensions
    }

    /// Detects the Photos uniform type identifier of encoded image bytes from their magic numbers:
    /// ISO-BMFF `ftyp` HEIC brands → `UTType.heic`, generic HEIF brands (major or compatible) →
    /// `UTType.heif`, JPEG (`FF D8 FF`) → `UTType.jpeg`, PNG signature → `UTType.png`. Returns `nil`
    /// for unrecognized or truncated containers (e.g. AVIF, random bytes) so mislabeled data is
    /// never handed to PhotoKit.
    nonisolated static func encodedUniformTypeIdentifier(for data: Data) -> String? {
        let bytes = [UInt8](data.prefix(64))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return UTType.jpeg.identifier
        }
        if bytes.count >= 8, Array(bytes[0..<8]) == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] {
            return UTType.png.identifier
        }
        guard bytes.count >= 12,
              bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 else {
            return nil
        }
        let majorBrand = String(bytes: bytes[8..<12], encoding: .ascii)?.lowercased() ?? ""
        if photoKitAVIFBrands.contains(majorBrand) {
            return nil
        }
        if photoKitHEICBrands.contains(majorBrand) {
            return UTType.heic.identifier
        }
        // Inspect compatible brands inside the ftyp box (after size/type/major/minor) before
        // falling back to the generic HEIF brand, so `mif1` + compatible `heic` maps to HEIC.
        // Any AVIF compatible brand rejects the whole file.
        let boxSize = (Int(bytes[0]) << 24) | (Int(bytes[1]) << 16) | (Int(bytes[2]) << 8) | Int(bytes[3])
        let boxEnd = min(max(boxSize, 0), bytes.count)
        var sawGenericHEIFBrand = photoKitGenericHEIFBrands.contains(majorBrand)
        if boxEnd >= 20 {
            var offset = 16
            while offset + 4 <= boxEnd {
                let brand = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii)?.lowercased() ?? ""
                if photoKitAVIFBrands.contains(brand) {
                    return nil
                }
                if photoKitHEICBrands.contains(brand) {
                    return UTType.heic.identifier
                }
                if photoKitGenericHEIFBrands.contains(brand) {
                    sawGenericHEIFBrand = true
                }
                offset += 4
            }
        }
        return sawGenericHEIFBrand ? UTType.heif.identifier : nil
    }

    /// Validates the TIFF container header (`II*\0` little-endian or `MM\0*` big-endian) used by
    /// DNG RAW files before any RAW bytes are handed to PhotoKit.
    nonisolated static func isValidDNGContainer(_ data: Data) -> Bool {
        let header = [UInt8](data.prefix(4))
        guard header.count == 4 else { return false }
        return header == [0x49, 0x49, 0x2A, 0x00] || header == [0x4D, 0x4D, 0x00, 0x2A]
    }

    /// Reads pixel dimensions from an encoded image container with ImageIO. Returns `nil` for
    /// unrecognized / header-only data so pairing is never assumed without real dimensions.
    nonisolated static func imagePixelDimensions(for data: Data) -> PhotoKitPixelDimensions? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let rawProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) else {
            return nil
        }
        let properties = rawProperties as NSDictionary
        let width = (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue ?? 0
        guard width > 0, height > 0 else { return nil }
        return PhotoKitPixelDimensions(width: width, height: height)
    }

    /// Filename extension matching the detected UTI so `originalFilename` and
    /// `uniformTypeIdentifier` can never disagree (`.heic` / `.heif` vs `.jpg`).
    nonisolated static func filenameExtension(forUniformTypeIdentifier uti: String) -> String {
        switch uti {
        case UTType.heic.identifier: "heic"
        case UTType.heif.identifier: "heif"
        case UTType.jpeg.identifier: "jpg"
        case UTType.png.identifier: "png"
        case UTType.dng.identifier: "dng"
        default: "bin"
        }
    }

    nonisolated static func authorizationLabel(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .limited: "limited"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "notDetermined"
        @unknown default: "unknown"
        }
    }

    nonisolated private static func filenameStem(timestamp: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "CineGlass-\(formatter.string(from: timestamp))"
    }

    nonisolated private static func originalFilename(stem: String, uniformTypeIdentifier: String) -> String {
        "\(stem).\(filenameExtension(forUniformTypeIdentifier: uniformTypeIdentifier))"
    }

    nonisolated private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: ContinuousClock.now).components
        let seconds = Double(components.seconds) * 1_000.0
        let attoseconds = Double(components.attoseconds) / 1_000_000_000_000_000.0
        let value = seconds + attoseconds
        return value.isFinite ? max(0, Int(value.rounded())) : 0
    }

    private static func requestAddAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }

    // MARK: Encoding with custom EXIF

    /// Encodes display-encoded sRGB pixels into 10-bit HEIC (16-bit source) with automatic
    /// fallback to 8-bit HEIC and finally high-quality JPEG, always embedding custom EXIF.
    static func encodeImageWithMetadata(
        displayRGB: [Float],
        width: Int,
        height: Int,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag,
        gainMap: HDRGainMapBitmap? = nil
    ) throws -> Data {
        let properties = try metadataProperties(metadata: metadata, filmTag: filmTag)
        if let deepImage = makeDeepSRGBImage(fromRGB: displayRGB, width: width, height: height),
           let heic = encode(
               deepImage,
               typeIdentifier: UTType.heic.identifier as CFString,
               properties: properties,
               quality: 0.95,
               gainMap: gainMap
           ) {
            return heic
        }
        let flatImage = try makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        if let heic = encode(
            flatImage,
            typeIdentifier: UTType.heic.identifier as CFString,
            properties: properties,
            quality: 0.95,
            gainMap: gainMap
        ) {
            return heic
        }
        if let jpeg = encode(
            flatImage,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: 0.95,
            gainMap: gainMap
        ) {
            return jpeg
        }
        throw PhotoKitSaveError.encodingFailed
    }

    /// Encodes an existing `CGImage` into HEIC with JPEG fallback and custom EXIF metadata.
    static func encodeImageWithMetadata(
        _ image: CGImage,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag,
        gainMap: HDRGainMapBitmap? = nil
    ) throws -> Data {
        let properties = try metadataProperties(metadata: metadata, filmTag: filmTag)
        if let heic = encode(
            image,
            typeIdentifier: UTType.heic.identifier as CFString,
            properties: properties,
            quality: 0.95,
            gainMap: gainMap
        ) {
            return heic
        }
        if let jpeg = encode(
            image,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: 0.95,
            gainMap: gainMap
        ) {
            return jpeg
        }
        throw PhotoKitSaveError.encodingFailed
    }

    /// Encodes an existing `CGImage` (e.g. the Display P3 Darkroom export) as **JPEG** with custom
    /// EXIF metadata — the only container PhotoKit accepts at `PHContentEditingOutput.renderedContentURL`.
    nonisolated static func encodeJPEGWithMetadata(
        _ image: CGImage,
        metadata: CaptureMetadata,
        filmTag: FilmExifTag,
        quality: Double = 0.95,
        gainMap: HDRGainMapBitmap? = nil
    ) throws -> Data {
        let properties = try metadataProperties(metadata: metadata, filmTag: filmTag)
        guard let jpeg = encode(
            image,
            typeIdentifier: UTType.jpeg.identifier as CFString,
            properties: properties,
            quality: quality,
            gainMap: gainMap
        ) else {
            throw PhotoKitSaveError.encodingFailed
        }
        return jpeg
    }

    /// Color-managed conversion of an sRGB-rendered `CGImage` into a Display P3 `CGImage`
    /// (preserving exact frame dimensions) so primary Photos exports carry a Display P3 profile.
    nonisolated static func makeDisplayP3Image(from image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo.rawValue
        ) else {
            return nil
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: CGImage creation from Film V2 display pixels

    /// Converts display-encoded sRGB floats `[0, 1]` into an 8-bit opaque sRGB `CGImage`.
    ///
    /// Uses the canonical RGBA-8888 layout (`byteOrder32Big | noneSkipLast`: R, G, B, pad in
    /// memory) and sanitizes every sample first — NaN becomes 0, +Inf saturates to 1, −Inf and
    /// negatives become 0 — so HDR spikes or non-finite values can never wrap around into
    /// horizontal glitch stripes or neon chroma noise.
    static func makeSRGBImage(fromRGB rgb: [Float], width: Int, height: Int) throws -> CGImage {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw PhotoKitSaveError.encodingFailed
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw PhotoKitSaveError.encodingFailed
        }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            bytes[target] = Self.quantize8(rgb[source])
            bytes[target + 1] = Self.quantize8(rgb[source + 1])
            bytes[target + 2] = Self.quantize8(rgb[source + 2])
            bytes[target + 3] = 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else {
            throw PhotoKitSaveError.encodingFailed
        }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        guard let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else {
            throw PhotoKitSaveError.encodingFailed
        }
        return image
    }

    /// Converts display-encoded sRGB floats into a 16-bit-per-component sRGB `CGImage` used for
    /// the 10-bit HEIC encode attempt.
    ///
    /// Primary layout: IEEE-754 half-float RGBA (`premultipliedLast | floatComponents | byteOrder16Little`,
    /// 64 bits per pixel, `bytesPerRow = width × 8`, opaque alpha 1.0), which preserves the full
    /// display-encoded `[0, 1]` range without 8-bit quantization. If CoreGraphics rejects the float
    /// image, falls back to a 16-bit unsigned integer RGBA image with the same stride.
    static func makeDeepSRGBImage(fromRGB rgb: [Float], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            return nil
        }
        if let floatImage = makeHalfFloatSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: colorSpace) {
            return floatImage
        }
        return make16BitIntegerSRGBImage(fromRGB: rgb, width: width, height: height, colorSpace: colorSpace)
    }

    /// 16-bit IEEE half-float RGBA sRGB `CGImage` (display-encoded values sanitized to `[0, 1]`).
    static func makeHalfFloatSRGBImage(
        fromRGB rgb: [Float],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        var words = [UInt16](repeating: Float16(1.0).bitPattern, count: width * height * 4)
        let one = Float16(1.0).bitPattern
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            words[target] = Float16(Self.sanitizedDisplayValue(rgb[source])).bitPattern
            words[target + 1] = Float16(Self.sanitizedDisplayValue(rgb[source + 1])).bitPattern
            words[target + 2] = Float16(Self.sanitizedDisplayValue(rgb[source + 2])).bitPattern
            words[target + 3] = one
        }
        let data = words.withUnsafeBytes { raw -> Data in
            guard let base = raw.baseAddress else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        // RGBA16Float with an opaque alpha (premultiplied == straight for alpha 1.0). The alpha-skip
        // RGBX64 layout is avoided because ImageIO's HEIC encoder misreads skip-alpha 16-bit data.
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder16Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// 16-bit unsigned integer RGBA sRGB `CGImage` fallback for the deep HEIC encode attempt.
    static func make16BitIntegerSRGBImage(
        fromRGB rgb: [Float],
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> CGImage? {
        guard width > 0, height > 0, rgb.count == width * height * 3 else { return nil }
        var words = [UInt16](repeating: 65535, count: width * height * 4)
        for index in 0..<(width * height) {
            let source = index * 3
            let target = index * 4
            words[target] = Self.quantize16(rgb[source])
            words[target + 1] = Self.quantize16(rgb[source + 1])
            words[target + 2] = Self.quantize16(rgb[source + 2])
            words[target + 3] = 65535
        }
        let data = words.withUnsafeBytes { raw -> Data in
            guard let base = raw.baseAddress else { return Data() }
            return Data(bytes: base, count: raw.count)
        }
        guard let provider = CGDataProvider(data: data as CFData) else {
            return nil
        }
        // RGBA64 (alpha included, opaque) — the common 16-bit layout ImageIO encodes correctly.
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 8,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    // MARK: EXIF metadata

    /// Builds the ImageIO property dictionary with custom CineGlass cinema EXIF.
    static func metadataProperties(
        metadata: CaptureMetadata,
        filmTag: FilmExifTag
    ) throws -> [CFString: Any] {
        let comment = try filmTag.jsonString()
        let dateText = exifDateString(metadata.timestamp)
        let exif: [CFString: Any] = [
            kCGImagePropertyExifLensModel: metadata.lensEngraving,
            kCGImagePropertyExifFocalLenIn35mmFilm: Int(metadata.exifFocalLength35mm.rounded()),
            kCGImagePropertyExifFNumber: metadata.aperture,
            kCGImagePropertyExifExposureTime: metadata.shutterSeconds,
            kCGImagePropertyExifISOSpeedRatings: [Int(metadata.iso.rounded())],
            kCGImagePropertyExifUserComment: comment,
            kCGImagePropertyExifDateTimeOriginal: dateText,
            kCGImagePropertyExifDateTimeDigitized: dateText
        ]
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFSoftware: "CineGlass",
            kCGImagePropertyTIFFMake: "CineGlass",
            kCGImagePropertyTIFFModel: metadata.lensEngraving
        ]
        return [
            kCGImagePropertyExifDictionary: exif,
            kCGImagePropertyTIFFDictionary: tiff,
            kCGImagePropertyOrientation: 1
        ]
    }

    // MARK: Private helpers

    private static func encode(
        _ image: CGImage,
        typeIdentifier: CFString,
        properties: [CFString: Any],
        quality: Double,
        gainMap: HDRGainMapBitmap? = nil
    ) -> Data? {
        if let gainMap, let data = encodeWithHDRGainMap(
            image,
            typeIdentifier: typeIdentifier,
            properties: properties,
            quality: quality,
            gainMap: gainMap
        ) {
            return data
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, typeIdentifier, 1, nil) else {
            return nil
        }
        var options = properties
        options[kCGImageDestinationLossyCompressionQuality] = quality
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    /// Encodes an SDR base + ISO 21496-1 HDR gain map through Core Image's SDR+HDR writer.
    ///
    /// ImageIO's direct `kCGImageAuxiliaryDataTypeISOGainMap` auxiliary path rejects valid
    /// dictionaries with `kCMPhotoError_InvalidParameter` (-16990) on the iOS 26 Simulator, while
    /// Core Image's `.hdrImage` path writes the same ISO 21496-1 gain map container and keeps the
    /// SDR base pixels bit-identical to a plain ImageIO encode.
    private static func encodeWithHDRGainMap(
        _ image: CGImage,
        typeIdentifier: CFString,
        properties: [CFString: Any],
        quality: Double,
        gainMap: HDRGainMapBitmap
    ) -> Data? {
        guard image.width > 0, image.height > 0 else { return nil }
        var ciProperties: [String: Any] = [:]
        for (key, value) in properties {
            ciProperties[key as String] = value
        }
        let sdrCI = CIImage(cgImage: image).settingProperties(ciProperties)
        guard let hdrCI = makeHDRGainMapCIImage(sdrCI: sdrCI, gainMap: gainMap) else { return nil }
        let colorSpace = image.colorSpace
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()
        let format: CIFormat
        if image.bitsPerComponent > 8 {
            format = image.bitmapInfo.contains(.floatComponents) ? .RGBAh : .RGBA16
        } else {
            format = .RGBA8
        }
        return writeCoreImageRepresentation(
            sdrCI: sdrCI,
            hdrCI: hdrCI,
            typeIdentifier: typeIdentifier,
            colorSpace: colorSpace,
            format: format,
            quality: quality
        )
    }

    /// Builds the HDR CIImage corresponding to the SDR base and the quarter-res encoded gain map:
    /// `HDR = SDR_linear * 2^(headroomStops * gainByte/255)` with `contentHeadroom = 2^stops`.
    private static func makeHDRGainMapCIImage(
        sdrCI: CIImage,
        gainMap: HDRGainMapBitmap
    ) -> CIImage? {
        guard gainMap.width > 0, gainMap.height > 0,
              gainMap.pixels.count >= gainMap.bytesPerRow * gainMap.height,
              let extendedLinear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) else {
            return nil
        }
        let mapSize = CGSize(width: gainMap.width, height: gainMap.height)
        let baseExtent = sdrCI.extent
        guard baseExtent.width > 0, baseExtent.height > 0 else { return nil }
        let gainMapCI = CIImage(
            bitmapData: gainMap.pixels,
            bytesPerRow: gainMap.bytesPerRow,
            size: mapSize,
            format: .L8,
            colorSpace: nil
        )
        let scale = CGAffineTransform(
            scaleX: baseExtent.width / mapSize.width,
            y: baseExtent.height / mapSize.height
        )
        let scaledGain = gainMapCI.transformed(by: scale).samplingLinear()
        let stops = ProOpticsSettings.sanitizedHeadroom(gainMap.headroomStops)
        let maxGain = Float(pow(2.0, stops))
        var gradient = [Float](repeating: 1, count: 256 * 4)
        for index in 0..<256 {
            let encoded = Float(index) / 255.0
            let factor = Float(pow(Double(maxGain), Double(encoded)))
            let offset = index * 4
            gradient[offset] = factor
            gradient[offset + 1] = factor
            gradient[offset + 2] = factor
            gradient[offset + 3] = 1
        }
        let gradientData = gradient.withUnsafeBufferPointer { Data(buffer: $0) }
        let gradientCI = CIImage(
            bitmapData: gradientData,
            bytesPerRow: 256 * 16,
            size: CGSize(width: 256, height: 1),
            format: .RGBAf,
            colorSpace: extendedLinear
        )
        guard let mapped = CIFilter(name: "CIColorMap", parameters: [
            kCIInputImageKey: scaledGain,
            "inputGradientImage": gradientCI
        ])?.outputImage,
              let hdr = CIFilter(name: "CIMultiplyCompositing", parameters: [
                kCIInputImageKey: mapped,
                kCIInputBackgroundImageKey: sdrCI
              ])?.outputImage else {
            return nil
        }
        let headroom = max(gainMap.maxLinearGain, maxGain, 1.0)
        let cropped = hdr.cropped(to: baseExtent)
        if #available(iOS 26.0, *) {
            return cropped.settingContentHeadroom(headroom)
        }
        return cropped
    }

    /// Rebuilds an HDR CIImage from the ISO 21496-1 auxiliary bitmap when Core Image cannot read
    /// the source HDR rendition directly. Uses the default 2.5-stop headroom (the file's gain map
    /// values are preserved; only the headroom scale falls back to the default).
    private static func makeEditHDRFromAuxiliary(
        source: CGImageSource,
        sdrCI: CIImage
    ) -> CIImage? {
        guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
            source,
            0,
            kCGImageAuxiliaryDataTypeISOGainMap
        ) as? [CFString: Any],
              let pixels = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
              let width = (description[kCGImagePropertyWidth] as? NSNumber)?.intValue,
              let height = (description[kCGImagePropertyHeight] as? NSNumber)?.intValue,
              let bytesPerRow = (description[kCGImagePropertyBytesPerRow] as? NSNumber)?.intValue,
              let pixelFormat = (description[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value,
              pixelFormat == kCVPixelFormatType_OneComponent8,
              width > 0, height > 0, bytesPerRow > 0,
              pixels.count >= bytesPerRow * height else {
            return nil
        }
        let stops: Float = 2.5
        let bitmap = HDRGainMapBitmap(
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            pixels: pixels,
            headroomStops: stops,
            maxLinearGain: Float(pow(2.0, stops))
        )
        return makeHDRGainMapCIImage(sdrCI: sdrCI, gainMap: bitmap)
    }

    /// Writes an SDR + HDR CIImage pair as JPEG/HEIF with an ISO 21496-1 gain map.
    private static func writeCoreImageRepresentation(
        sdrCI: CIImage,
        hdrCI: CIImage,
        typeIdentifier: CFString,
        colorSpace: CGColorSpace,
        format: CIFormat,
        quality: Double
    ) -> Data? {
        let isHEIC = (typeIdentifier as String) == (UTType.heic.identifier as String)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "cineglass-hdr-\(UUID().uuidString).\(isHEIC ? "heic" : "jpg")"
        )
        var options: [CIImageRepresentationOption: Any] = [.hdrImage: hdrCI]
        options[CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)] = quality
        let context = CIContext(options: nil)
        do {
            if isHEIC {
                try context.writeHEIFRepresentation(of: sdrCI, to: url, format: format, colorSpace: colorSpace, options: options)
            } else {
                try context.writeJPEGRepresentation(of: sdrCI, to: url, colorSpace: colorSpace, options: options)
            }
            let data = try Data(contentsOf: url)
            try? FileManager.default.removeItem(at: url)
            return data
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// Clamps any display-encoded sample to a finite `[0, 1]` value: NaN → 0, +Inf → 1, −Inf → 0.
    static func sanitizedDisplayValue(_ value: Float) -> Float {
        guard value.isFinite else {
            return value > 0 ? 1.0 : 0.0
        }
        return min(max(value, 0.0), 1.0)
    }

    static func quantize8(_ value: Float) -> UInt8 {
        let clamped = sanitizedDisplayValue(value)
        return UInt8(clamping: Int((clamped * 255.0).rounded()))
    }

    static func quantize16(_ value: Float) -> UInt16 {
        let clamped = sanitizedDisplayValue(value)
        return UInt16(clamping: Int((clamped * 65535.0).rounded()))
    }

    private static func exifDateString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

/// Lock-protected handoff for the Photos asset local identifier read inside the synchronous
/// `PHPhotoLibrary.performChanges` change block (Swift 6 `@Sendable` closure).
private final class AssetCreationIdentifierBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    func set(_ identifier: String?) {
        lock.lock()
        value = identifier
        lock.unlock()
    }

    func get() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Transfer box for the non-Sendable `PHContentEditingInput` delivered from a Photos completion
/// handler back into the saver actor (cleanup / edit path only).
private final class ContentEditingInputBox: @unchecked Sendable {
    let value: PHContentEditingInput?

    init(value: PHContentEditingInput?) {
        self.value = value
    }
}


