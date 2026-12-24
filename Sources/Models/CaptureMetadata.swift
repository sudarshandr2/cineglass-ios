import Foundation

/// Metadata attached to a captured frame: EXIF focal length, EV100, and the lens/exposure context.
struct CaptureMetadata: Sendable, Codable, Equatable {
    let lensID: String
    let lensEngraving: String
    /// EXIF focal length reported for the capture (35mm-equivalent of the active lens target).
    let exifFocalLength35mm: Double
    /// Hardware zoom factor applied at the moment of capture.
    let hardwareZoomFactor: Double
    /// Physical f-number of the simulated lens aperture.
    let aperture: Double
    let shutterSeconds: Double
    let iso: Float
    /// Exposure value at ISO 100 computed from physical aperture, shutter, and ISO.
    let ev100: Double
    let focusMode: CameraControlState.FocusMode
    let focusDistanceMeters: Double?
    let whiteBalanceKelvin: Double?
    let whiteBalanceTint: Double?
    let timestamp: Date
}

/// Output of a single still capture: RAW DNG (when available), companion HEIF, depth map, and metadata.
struct CapturedFramePayload: Sendable, Equatable {
    /// Apple ProRAW / Bayer RAW DNG data (`nil` when the device has no RAW support).
    let rawDNGData: Data?
    /// Companion processed HEIF data (or JPEG fallback when HEVC is unavailable).
    let heifData: Data?
    /// Binary-plist encoded `DepthMapArchive` from native `AVDepthData` (`nil` when unavailable).
    let depthMapData: Data?
    let metadata: CaptureMetadata
    let pixelWidth: Int
    let pixelHeight: Int

    /// EXIF focal length (35mm-equivalent) reported for the capture.
    var exifFocalLength35mm: Double { metadata.exifFocalLength35mm }
    /// Exposure value at ISO 100 for the capture.
    var ev100: Double { metadata.ev100 }
    /// Capture completion time.
    var timestamp: Date { metadata.timestamp }
    var rawByteCount: Int { rawDNGData?.count ?? 0 }
    var heifByteCount: Int { heifData?.count ?? 0 }
    var hasRaw: Bool { rawDNGData != nil }
    var hasDepth: Bool { depthMapData != nil }
}
