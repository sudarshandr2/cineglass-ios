import Foundation

/// Complete Auto / Manual camera control state for the active lens.
struct CameraControlState: Sendable, Codable, Equatable {
    enum FocusMode: String, Sendable, Codable, Equatable {
        case auto
        case manual
    }

    enum WhiteBalanceMode: String, Sendable, Codable, Equatable {
        case auto
        case manual
    }

    static let defaultShutterSeconds = 1.0 / 125.0
    static let defaultISO: Float = 100
    static let defaultWhiteBalanceKelvin = 5500.0

    var lensID: String
    var isFocalLengthManual: Bool
    var targetFocalLength35mm: Double
    /// Physical f-number of the simulated lens aperture (e.g. `2.8` for HC 80mm F2.8).
    var aperture: Double
    var focusMode: FocusMode
    var focusDistanceMeters: Double?
    var focusLensPosition: Float?
    var isExposureManual: Bool
    var shutterSeconds: Double
    var iso: Float
    var whiteBalanceMode: WhiteBalanceMode
    var whiteBalanceKelvin: Double
    var whiteBalanceTint: Double
    var exposureBiasEV: Double

    /// Auto state for a freshly mounted lens: auto focal length, signature open stop, continuous AE/AF/WB.
    static func auto(for lens: LensProfile) -> CameraControlState {
        CameraControlState(
            lensID: lens.id,
            isFocalLengthManual: false,
            targetFocalLength35mm: lens.equivalentFocalLength35mm,
            aperture: lens.defaultAperture,
            focusMode: .auto,
            focusDistanceMeters: nil,
            focusLensPosition: nil,
            isExposureManual: false,
            shutterSeconds: defaultShutterSeconds,
            iso: defaultISO,
            whiteBalanceMode: .auto,
            whiteBalanceKelvin: defaultWhiteBalanceKelvin,
            whiteBalanceTint: 0,
            exposureBiasEV: 0
        )
    }

    /// Neutral state used before any lens profile has been loaded.
    static let neutral = CameraControlState(
        lensID: "",
        isFocalLengthManual: false,
        targetFocalLength35mm: 28,
        aperture: 2.8,
        focusMode: .auto,
        focusDistanceMeters: nil,
        focusLensPosition: nil,
        isExposureManual: false,
        shutterSeconds: defaultShutterSeconds,
        iso: defaultISO,
        whiteBalanceMode: .auto,
        whiteBalanceKelvin: defaultWhiteBalanceKelvin,
        whiteBalanceTint: 0,
        exposureBiasEV: 0
    )
}
