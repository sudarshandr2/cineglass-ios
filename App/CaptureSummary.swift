import Foundation

/// Lightweight summary of the most recent capture, shown in the Capture Inspector sheet
/// and surfaced as the thumbnail accessibility value.
///
/// Stage 4 adds Film V2 telemetry (active stock, print curve, render duration, printer lights,
/// and PhotoKit save status); the legacy payload-only initializer keeps Stage 1/2 call sites intact.
struct CaptureSummary: Sendable, Equatable {
    /// PhotoKit save lifecycle for the rendered Film V2 image.
    enum PhotoSaveStatus: String, Sendable, Equatable {
        case notAttempted
        case saving
        case saved
        case permissionDenied
        case failed

        /// Compact badge text shown in the Capture Inspector.
        var badgeLabel: String {
            switch self {
            case .notAttempted: "NOT SAVED"
            case .saving: "SAVING…"
            case .saved: "SAVED TO PHOTOS"
            case .permissionDenied: "PHOTOS DENIED"
            case .failed: "SAVE FAILED"
            }
        }

        /// Longer spoken description for VoiceOver.
        var accessibleLabel: String {
            switch self {
            case .notAttempted: "Not saved to Photos"
            case .saving: "Saving to Photos"
            case .saved: "Saved to Photos"
            case .permissionDenied: "Not saved, Photos access denied"
            case .failed: "Not saved, Photos save failed"
            }
        }

        var systemImage: String {
            switch self {
            case .notAttempted, .saving: "photo.on.rectangle"
            case .saved: "checkmark.circle.fill"
            case .permissionDenied: "exclamationmark.triangle.fill"
            case .failed: "xmark.circle.fill"
            }
        }
    }

    let rawByteCount: Int
    let heifByteCount: Int
    let depthByteCount: Int
    let hasRaw: Bool
    let hasDepth: Bool
    let lensEngraving: String
    let focalLength35mm: Double
    let hardwareZoomFactor: Double
    let aperture: Double
    let shutterSeconds: Double
    let iso: Float
    let ev100: Double
    let focusMode: CameraControlState.FocusMode
    let focusDistanceMeters: Double?
    let whiteBalanceKelvin: Double?
    let pixelWidth: Int
    let pixelHeight: Int
    let timestamp: Date

    // MARK: Stage 4 Film V2 telemetry

    let filmStockID: String?
    let filmStockName: String?
    let filmStockBadge: String?
    let printStockName: String?
    let printCurveLabel: String?
    let renderMilliseconds: Double?
    let printerLightsRGB: [Float]?
    var photoSaveStatus: PhotoSaveStatus

    init(payload: CapturedFramePayload) {
        self.rawByteCount = payload.rawByteCount
        self.heifByteCount = payload.heifByteCount
        self.depthByteCount = payload.depthMapData?.count ?? 0
        self.hasRaw = payload.hasRaw
        self.hasDepth = payload.hasDepth
        self.lensEngraving = payload.metadata.lensEngraving
        self.focalLength35mm = payload.exifFocalLength35mm
        self.hardwareZoomFactor = payload.metadata.hardwareZoomFactor
        self.aperture = payload.metadata.aperture
        self.shutterSeconds = payload.metadata.shutterSeconds
        self.iso = payload.metadata.iso
        self.ev100 = payload.ev100
        self.focusMode = payload.metadata.focusMode
        self.focusDistanceMeters = payload.metadata.focusDistanceMeters
        self.whiteBalanceKelvin = payload.metadata.whiteBalanceKelvin
        self.pixelWidth = payload.pixelWidth
        self.pixelHeight = payload.pixelHeight
        self.timestamp = payload.timestamp
        self.filmStockID = nil
        self.filmStockName = nil
        self.filmStockBadge = nil
        self.printStockName = nil
        self.printCurveLabel = nil
        self.renderMilliseconds = nil
        self.printerLightsRGB = nil
        self.photoSaveStatus = .notAttempted
    }

    init(payload: CapturedFramePayload, filmStock: FilmStockProfile, render: FilmRenderOutput) {
        self.rawByteCount = payload.rawByteCount
        self.heifByteCount = render.encodedData?.count ?? payload.heifByteCount
        self.depthByteCount = payload.depthMapData?.count ?? 0
        self.hasRaw = payload.hasRaw
        self.hasDepth = payload.hasDepth
        self.lensEngraving = payload.metadata.lensEngraving
        self.focalLength35mm = payload.exifFocalLength35mm
        self.hardwareZoomFactor = payload.metadata.hardwareZoomFactor
        self.aperture = payload.metadata.aperture
        self.shutterSeconds = payload.metadata.shutterSeconds
        self.iso = payload.metadata.iso
        self.ev100 = payload.ev100
        self.focusMode = payload.metadata.focusMode
        self.focusDistanceMeters = payload.metadata.focusDistanceMeters
        self.whiteBalanceKelvin = payload.metadata.whiteBalanceKelvin
        self.pixelWidth = render.width
        self.pixelHeight = render.height
        self.timestamp = payload.timestamp
        self.filmStockID = filmStock.id
        self.filmStockName = filmStock.displayName
        self.filmStockBadge = filmStock.shortBadge
        self.printStockName = render.printStockName
        self.printCurveLabel = render.printCurveLabel
        self.renderMilliseconds = render.renderMilliseconds
        let lights = render.timing.printerLightsRGB
        self.printerLightsRGB = [lights.x, lights.y, lights.z]
        self.photoSaveStatus = .saving
    }

    var rawKilobytes: Int { rawByteCount / 1024 }
    var heifKilobytes: Int { heifByteCount / 1024 }
    var depthKilobytes: Int { depthByteCount / 1024 }

    /// Whether this summary carries a Film V2 rendered result.
    var hasFilmV2Render: Bool {
        filmStockName != nil && renderMilliseconds != nil
    }

    var summaryText: String {
        let rawText = hasRaw ? "\(rawKilobytes) KB" : "—"
        let heifText = heifByteCount > 0 ? "\(heifKilobytes) KB" : "—"
        let depthText = hasDepth ? "yes" : "no"
        let base = "DNG \(rawText) · HEIF \(heifText) · Depth \(depthText)"
        if let filmStockBadge, let renderMilliseconds {
            return "\(filmStockBadge) · \(Int(renderMilliseconds.rounded())) ms · \(base)"
        }
        return base
    }
}
