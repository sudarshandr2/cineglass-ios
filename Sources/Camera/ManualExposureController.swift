import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

/// Safe hardware control helpers for zoom, exposure, focus, and white balance.
///
/// The pure math helpers are `static` and unit-testable; the device-mutating helpers are only
/// ever called from inside `CameraActor` (never on `MainActor`).
enum ManualExposureController {
    /// Smooth zoom ramp rate used when auto-focal switches lenses.
    static let zoomRampRate: Float = 8.0

    /// Manual aperture bounds from PLAN.md §1.2, used when no lens profile is bound.
    static let fallbackApertureRange: ClosedRange<Double> = 0.95...16.0

    // MARK: - Pure math (unit-tested)

    /// EV100 from physical aperture `N`, shutter duration `t` (seconds), and ISO:
    /// `log2(N² / t) − log2(ISO / 100)`.
    static func ev100(iso: Double, shutterSeconds: Double, aperture: Double) -> Double {
        guard iso > 0, shutterSeconds > 0, aperture > 0 else { return 0 }
        return log2((aperture * aperture) / shutterSeconds) - log2(iso / 100.0)
    }

    static func clampedISO(_ iso: Float, minISO: Float, maxISO: Float) -> Float {
        let lower = Swift.min(minISO, maxISO)
        let upper = Swift.max(minISO, maxISO)
        return Swift.min(Swift.max(iso, lower), upper)
    }

    static func clampedExposureSeconds(_ seconds: Double, minSeconds: Double, maxSeconds: Double) -> Double {
        let lower = Swift.min(minSeconds, maxSeconds)
        let upper = Swift.max(minSeconds, maxSeconds)
        return Swift.min(Swift.max(seconds, lower), upper)
    }

    /// Clamps a requested exposure duration to the active format's supported `CMTime` range.
    static func clampExposureDuration(_ duration: CMTime, min minDuration: CMTime, max maxDuration: CMTime) -> CMTime {
        if CMTimeCompare(duration, minDuration) < 0 { return minDuration }
        if CMTimeCompare(duration, maxDuration) > 0 { return maxDuration }
        return duration
    }

    static func clampedLensPosition(_ lensPosition: Float) -> Float {
        Swift.min(Swift.max(lensPosition, 0.0), 1.0)
    }

    /// Clamps a focus/exposure point of interest to the device's normalized `0...1` coordinate space.
    static func clampedDevicePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: Swift.min(Swift.max(point.x, 0.0), 1.0),
            y: Swift.min(Swift.max(point.y, 0.0), 1.0)
        )
    }

    /// Clamps a physical f-number to the bound lens's `[physicalMinAperture, maxAperture]` range
    /// (or the PLAN.md `f/0.95 – f/16` range when no lens is bound).
    static func clampedAperture(_ aperture: Double, for lens: LensProfile?) -> Double {
        guard let lens else {
            return Swift.min(Swift.max(aperture, fallbackApertureRange.lowerBound), fallbackApertureRange.upperBound)
        }
        let lower = Swift.min(lens.physicalMinAperture, lens.maxAperture)
        let upper = Swift.max(lens.physicalMinAperture, lens.maxAperture)
        return Swift.min(Swift.max(aperture, lower), upper)
    }

    /// Clamps white-balance gains to `[1.0, maxGain]` and enforces Apple's max/min ratio limit.
    static func clampedWhiteBalanceGains(
        red: Float,
        green: Float,
        blue: Float,
        maxGain: Float
    ) -> (red: Float, green: Float, blue: Float) {
        let ceiling = Swift.max(maxGain, 1.0)
        var r = Swift.min(Swift.max(red, 1.0), ceiling)
        var g = Swift.min(Swift.max(green, 1.0), ceiling)
        var b = Swift.min(Swift.max(blue, 1.0), ceiling)
        let smallest = Swift.min(r, Swift.min(g, b))
        let largest = Swift.max(r, Swift.max(g, b))
        if smallest > 0, largest / smallest > ceiling {
            let allowedMax = Swift.min(smallest * ceiling, ceiling)
            r = Swift.min(r, allowedMax)
            g = Swift.min(g, allowedMax)
            b = Swift.min(b, allowedMax)
        }
        return (r, g, b)
    }

    /// Approximate focus distance in meters from a hardware lens position (0 = infinity, 1 = closest).
    static func approximateFocusDistanceMeters(lensPosition: Float) -> Double? {
        let clamped = clampedLensPosition(lensPosition)
        guard clamped > 0.001 else { return nil }
        return Double(1.0 / clamped)
    }

    // MARK: - Device configuration (called only from CameraActor)

    /// Locks the device for configuration, runs `body`, and always unlocks afterwards.
    static func withLockedConfiguration<T>(on device: AVCaptureDevice, _ body: () throws -> T) throws -> T {
        do {
            try device.lockForConfiguration()
        } catch {
            throw CameraError.configurationFailed("Could not lock the capture device for configuration.")
        }
        defer { device.unlockForConfiguration() }
        return try body()
    }

    /// Strictly clamps zoom to `1.0 ... min(activeFormat.videoMaxZoomFactor, 15.0)` (also bounded
    /// by `maxAvailableVideoZoomFactor`) so `videoZoomFactor` can never raise `NSRangeException`
    /// on Pro formats with a lower advertised zoom ceiling.
    static func clampedZoomFactor(_ zoomFactor: CGFloat, for device: AVCaptureDevice) -> CGFloat {
        let clamped = CameraSessionPolicy.clampedZoomFactor(
            requested: Double(zoomFactor),
            activeFormatMaxZoom: Double(device.activeFormat.videoMaxZoomFactor),
            deviceMaxZoom: Double(device.maxAvailableVideoZoomFactor)
        )
        return CGFloat(clamped)
    }

    /// Auto-Focal mode: smoothly ramps hardware zoom at `zoomRampRate` (8.0).
    static func rampZoom(on device: AVCaptureDevice, to zoomFactor: CGFloat) throws {
        try withLockedConfiguration(on: device) {
            let clamped = clampedZoomFactor(zoomFactor, for: device)
            device.cancelVideoZoomRamp()
            device.ramp(toVideoZoomFactor: clamped, withRate: zoomRampRate)
        }
    }

    /// Manual Focal mode: applies `videoZoomFactor` instantly for zero-latency scrubbing.
    static func setZoomImmediately(on device: AVCaptureDevice, to zoomFactor: CGFloat) throws {
        try withLockedConfiguration(on: device) {
            let clamped = clampedZoomFactor(zoomFactor, for: device)
            device.cancelVideoZoomRamp()
            device.videoZoomFactor = clamped
        }
    }

    /// Continuous AE with EV bias.
    @discardableResult
    static func configureAutoExposure(on device: AVCaptureDevice, biasEV: Double) throws -> Float {
        try withLockedConfiguration(on: device) {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            let minBias = Double(device.minExposureTargetBias)
            let maxBias = Double(device.maxExposureTargetBias)
            let clampedBias = Float(Swift.min(Swift.max(biasEV, Swift.min(minBias, maxBias)), Swift.max(minBias, maxBias)))
            device.setExposureTargetBias(clampedBias, completionHandler: nil)
            return clampedBias
        }
    }

    /// Manual shutter + ISO, clamped to the active format's supported duration and ISO ranges.
    @discardableResult
    static func configureManualExposure(
        on device: AVCaptureDevice,
        duration: CMTime,
        iso: Float
    ) throws -> (duration: CMTime, seconds: Double, iso: Float) {
        guard device.isExposureModeSupported(.custom) else {
            throw CameraError.unsupportedManualControl("shutter and ISO")
        }
        let format = device.activeFormat
        let clampedDuration = clampExposureDuration(
            duration,
            min: format.minExposureDuration,
            max: format.maxExposureDuration
        )
        let clampedISOValue = clampedISO(iso, minISO: format.minISO, maxISO: format.maxISO)
        try withLockedConfiguration(on: device) {
            device.setExposureModeCustom(duration: clampedDuration, iso: clampedISOValue, completionHandler: nil)
        }
        return (clampedDuration, CMTimeGetSeconds(clampedDuration), clampedISOValue)
    }

    /// Tap-to-Focus + Tap-to-Expose at a normalized device point: one-shot `.autoFocus` and
    /// `.autoExpose` with safe fallbacks to continuous modes when unsupported, plus subject-area
    /// change monitoring so focus/exposure re-evaluate when the scene changes.
    @discardableResult
    static func focusAndExpose(
        on device: AVCaptureDevice,
        at devicePoint: CGPoint
    ) throws -> (afSupported: Bool, aeSupported: Bool) {
        let point = clampedDevicePoint(devicePoint)
        var afSupported = false
        var aeSupported = false
        try withLockedConfiguration(on: device) {
            if device.isSubjectAreaChangeMonitoringEnabled == false {
                device.isSubjectAreaChangeMonitoringEnabled = true
            }
            if device.isFocusPointOfInterestSupported {
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .autoFocus
                    afSupported = true
                } else if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusPointOfInterest = point
                    device.focusMode = .continuousAutoFocus
                    afSupported = true
                }
            }
            if device.isExposurePointOfInterestSupported {
                if device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .autoExpose
                    aeSupported = true
                } else if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = point
                    device.exposureMode = .continuousAutoExposure
                    aeSupported = true
                }
            }
        }
        return (afSupported, aeSupported)
    }

    /// Manual focus: locks the lens at a normalized `0...1` lens position.
    @discardableResult
    static func lockFocus(on device: AVCaptureDevice, lensPosition: Float) throws -> Float {
        guard device.isFocusModeSupported(.locked) else {
            throw CameraError.unsupportedManualControl("focus")
        }
        let clamped = clampedLensPosition(lensPosition)
        try withLockedConfiguration(on: device) {
            device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
        }
        return clamped
    }

    /// Auto white balance.
    static func configureAutoWhiteBalance(on device: AVCaptureDevice) throws {
        try withLockedConfiguration(on: device) {
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    /// Locks white balance to the supplied device gains (used to enter Manual mode from the live
    /// AWB state without a visible color jump), clamped to `[1.0, maxWhiteBalanceGain]`.
    static func lockWhiteBalanceGains(
        on device: AVCaptureDevice,
        gains: AVCaptureDevice.WhiteBalanceGains
    ) throws {
        guard device.isWhiteBalanceModeSupported(.locked) else {
            throw CameraError.unsupportedManualControl("white balance")
        }
        let clamped = clampedWhiteBalanceGains(
            red: gains.redGain,
            green: gains.greenGain,
            blue: gains.blueGain,
            maxGain: device.maxWhiteBalanceGain
        )
        let safeGains = AVCaptureDevice.WhiteBalanceGains(
            redGain: clamped.red,
            greenGain: clamped.green,
            blueGain: clamped.blue
        )
        try withLockedConfiguration(on: device) {
            device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
        }
    }

    /// Manual Kelvin / Tint white balance, converted to device gains and clamped to
    /// `[1.0, maxWhiteBalanceGain]`.
    @discardableResult
    static func configureManualWhiteBalance(
        on device: AVCaptureDevice,
        kelvin: Double,
        tint: Double
    ) throws -> (kelvin: Double, tint: Double) {
        guard device.isWhiteBalanceModeSupported(.locked) else {
            throw CameraError.unsupportedManualControl("white balance")
        }
        let clampedKelvin = Swift.min(Swift.max(kelvin, 2000.0), 10000.0)
        let clampedTint = Swift.min(Swift.max(tint, -150.0), 150.0)
        let requested = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
            temperature: Float(clampedKelvin),
            tint: Float(clampedTint)
        )
        let rawGains = device.deviceWhiteBalanceGains(for: requested)
        let clamped = clampedWhiteBalanceGains(
            red: rawGains.redGain,
            green: rawGains.greenGain,
            blue: rawGains.blueGain,
            maxGain: device.maxWhiteBalanceGain
        )
        let gains = AVCaptureDevice.WhiteBalanceGains(
            redGain: clamped.red,
            greenGain: clamped.green,
            blueGain: clamped.blue
        )
        try withLockedConfiguration(on: device) {
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
        return (clampedKelvin, clampedTint)
    }
}
