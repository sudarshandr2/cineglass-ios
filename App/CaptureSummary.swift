import Foundation

/// Lightweight summary of the most recent capture, shown in the Capture Inspector sheet.
struct CaptureSummary: Sendable, Equatable {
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
    }

    var rawKilobytes: Int { rawByteCount / 1024 }
    var heifKilobytes: Int { heifByteCount / 1024 }
    var depthKilobytes: Int { depthByteCount / 1024 }

    var summaryText: String {
        let rawText = hasRaw ? "\(rawKilobytes) KB" : "—"
        let heifText = heifByteCount > 0 ? "\(heifKilobytes) KB" : "—"
        let depthText = hasDepth ? "yes" : "no"
        return "DNG \(rawText) · HEIF \(heifText) · Depth \(depthText)"
    }
}
