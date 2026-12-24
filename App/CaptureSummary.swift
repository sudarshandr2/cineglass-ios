import Foundation

/// Lightweight summary of the most recent capture shown in the Stage 1 hardware test harness.
struct CaptureSummary: Sendable, Equatable {
    let rawByteCount: Int
    let heifByteCount: Int
    let hasRaw: Bool
    let hasDepth: Bool
    let focalLength35mm: Double
    let ev100: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let timestamp: Date

    init(payload: CapturedFramePayload) {
        self.rawByteCount = payload.rawByteCount
        self.heifByteCount = payload.heifByteCount
        self.hasRaw = payload.hasRaw
        self.hasDepth = payload.hasDepth
        self.focalLength35mm = payload.exifFocalLength35mm
        self.ev100 = payload.ev100
        self.pixelWidth = payload.pixelWidth
        self.pixelHeight = payload.pixelHeight
        self.timestamp = payload.timestamp
    }

    var rawKilobytes: Int { rawByteCount / 1024 }
    var heifKilobytes: Int { heifByteCount / 1024 }

    var summaryText: String {
        let rawText = hasRaw ? "\(rawKilobytes) KB" : "—"
        let heifText = heifByteCount > 0 ? "\(heifKilobytes) KB" : "—"
        let depthText = hasDepth ? "yes" : "no"
        return "DNG \(rawText) · HEIF \(heifText) · Depth \(depthText)"
    }
}
