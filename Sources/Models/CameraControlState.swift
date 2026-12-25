import Foundation

/// Complete Auto / Manual camera control state for the active lens.
///
/// The mutating override / reset helpers are pure state transitions (no hardware calls), so the
/// Auto ↔ Manual contract is unit-tested independently of `CameraActor`.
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
    static let minimumWhiteBalanceKelvin = 2500.0
    static let maximumWhiteBalanceKelvin = 9000.0
    /// Upper bound of the manual aperture range (PLAN.md §1.2: `f/0.95 – f/16`).
    static let maximumManualAperture = 16.0
    /// Slowest shutter offered by the manual scrubber.
    static let minimumManualShutterSeconds = 1.0 / 8000.0
    /// Exposure-compensation range offered by the telemetry `EV` scrubber.
    static let exposureBiasRange: ClosedRange<Double> = -3.0...3.0

    var lensID: String
    var isFocalLengthManual: Bool
    var targetFocalLength35mm: Double
    /// Physical f-number of the simulated lens aperture (e.g. `2.8` for HC 80mm F2.8).
    var aperture: Double
    /// `true` when the aperture has been manually overridden away from the lens's Auto open stop.
    var isApertureManual: Bool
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
            isApertureManual: false,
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
        isApertureManual: false,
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

    // MARK: - Manual override state transitions (pure)

    /// `true` when any focal, aperture, exposure, or white-balance override is active.
    var hasManualOverrides: Bool {
        isFocalLengthManual || isApertureManual || isExposureManual || whiteBalanceMode == .manual
    }

    /// Aperture override range for the mounted lens: its open stop up to `f/16`
    /// (PLAN.md §1.2), or `f/0.95...f/16` when no lens profile is bound.
    static func apertureRange(for lens: LensProfile?) -> ClosedRange<Double> {
        guard let lens else {
            return 0.95...maximumManualAperture
        }
        let lower = min(max(lens.physicalMinAperture, 0.95), maximumManualAperture)
        return lower...max(lower, maximumManualAperture)
    }

    /// Mounts a lens in full Auto mode (auto focal, signature open stop, auto exposure / WB / AF).
    mutating func mount(_ lens: LensProfile) {
        self = .auto(for: lens)
    }

    @discardableResult
    mutating func setManualAperture(_ value: Double, for lens: LensProfile?) -> Double {
        let range = Self.apertureRange(for: lens)
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        aperture = clamped
        isApertureManual = true
        return clamped
    }

    mutating func resetApertureToAuto(for lens: LensProfile?) {
        aperture = lens?.defaultAperture ?? CameraControlState.neutral.aperture
        isApertureManual = false
    }

    @discardableResult
    mutating func setManualFocal(_ focalLength35mm: Double) -> Double {
        let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength35mm)
        targetFocalLength35mm = clamped
        isFocalLengthManual = true
        return clamped
    }

    mutating func resetFocalToAuto(for lens: LensProfile?) {
        isFocalLengthManual = false
        if let lens {
            targetFocalLength35mm = lens.equivalentFocalLength35mm
        }
    }

    @discardableResult
    mutating func setManualShutterSeconds(_ seconds: Double) -> Double {
        let clamped = seconds.isFinite ? max(seconds, Self.minimumManualShutterSeconds) : Self.defaultShutterSeconds
        shutterSeconds = clamped
        isExposureManual = true
        return clamped
    }

    @discardableResult
    mutating func setManualISO(_ value: Float) -> Float {
        let clamped = value.isFinite ? max(value, 25) : Self.defaultISO
        iso = clamped
        isExposureManual = true
        return clamped
    }

    /// Sets shutter and ISO together (the hardware exposure lock couples both).
    mutating func setManualExposure(shutterSeconds seconds: Double, iso value: Float) {
        shutterSeconds = seconds.isFinite ? max(seconds, Self.minimumManualShutterSeconds) : Self.defaultShutterSeconds
        iso = value.isFinite ? max(value, 25) : Self.defaultISO
        isExposureManual = true
    }

    mutating func resetExposureToAuto() {
        isExposureManual = false
        shutterSeconds = Self.defaultShutterSeconds
        iso = Self.defaultISO
    }

    /// Sets Auto-exposure compensation (`-3 ... +3 EV`), clamped and finite-sanitized.
    @discardableResult
    mutating func setExposureBias(_ ev: Double) -> Double {
        let clamped = ev.isFinite
            ? min(max(ev, Self.exposureBiasRange.lowerBound), Self.exposureBiasRange.upperBound)
            : 0
        exposureBiasEV = clamped
        return clamped
    }

    @discardableResult
    mutating func setManualWhiteBalance(kelvin: Double, tint: Double? = nil) -> (kelvin: Double, tint: Double) {
        let clampedKelvin = kelvin.isFinite
            ? min(max(kelvin, Self.minimumWhiteBalanceKelvin), Self.maximumWhiteBalanceKelvin)
            : Self.defaultWhiteBalanceKelvin
        let requestedTint = tint ?? whiteBalanceTint
        let clampedTint = requestedTint.isFinite ? min(max(requestedTint, -150), 150) : 0
        whiteBalanceKelvin = clampedKelvin
        whiteBalanceTint = clampedTint
        whiteBalanceMode = .manual
        return (clampedKelvin, clampedTint)
    }

    mutating func resetWhiteBalanceToAuto() {
        whiteBalanceMode = .auto
        whiteBalanceKelvin = Self.defaultWhiteBalanceKelvin
        whiteBalanceTint = 0
    }

    /// Resets every manual override back to the mounted lens's Auto state.
    mutating func resetAllToAuto(for lens: LensProfile?) {
        resetFocalToAuto(for: lens)
        resetApertureToAuto(for: lens)
        resetExposureToAuto()
        resetWhiteBalanceToAuto()
        focusMode = .auto
        focusDistanceMeters = nil
        focusLensPosition = nil
        exposureBiasEV = 0
    }
}
