import CoreMotion
import Foundation
import Observation
import UIKit

/// One horizon-level reading produced by `HorizonLevelTracker` (or the live `CoreMotion` monitor).
struct HorizonLevelReading: Equatable, Sendable {
    /// Device-frame tilt angle in degrees: `0°` level in Portrait, `+90°` in Landscape Left and
    /// `-90°` in Landscape Right when the phone is held level.
    let rawTiltDegrees: Double
    /// Signed tilt relative to the active interface orientation's target angle (shortest arc).
    let relativeTiltDegrees: Double
    /// Screen-normal pitch: `0°` upright, `90°` flat overhead / tabletop.
    let pitchDegrees: Double
    /// Hysteresis-locked dead-level state (`±0.5°` lock-in, `±1.2°` unlock).
    let isLevel: Bool
    /// Overlay opacity (fades to `0` above `65°` pitch).
    let opacity: Double
    /// `true` only on the unlocked → locked transition that fires the light haptic.
    let lockInEvent: Bool

    var isVisible: Bool { opacity > 0.001 }

    static let hidden = HorizonLevelReading(
        rawTiltDegrees: 0,
        relativeTiltDegrees: 0,
        pitchDegrees: 0,
        isLevel: false,
        opacity: 0,
        lockInEvent: false
    )
}

/// Pure, hardware-free horizon angle + hysteresis helper. All math is unit-testable without
/// `CMMotionManager`: gravity `(gx, gy, gz)` is supplied in device coordinates (`+x` right,
/// `+y` up in Portrait, `+z` out of the screen).
struct HorizonLevelTracker: Equatable, Sendable {
    static let lockInThresholdDegrees = 0.5
    static let unlockThresholdDegrees = 1.2
    static let overheadPitchThresholdDegrees = 65.0
    static let overheadFadeStartDegrees = 58.0

    private(set) var isLocked = false

    /// Target raw tilt angle for a level phone in each interface orientation.
    static func targetTiltDegrees(for orientation: CameraInterfaceOrientation) -> Double {
        switch orientation {
        case .portrait: 0
        case .portraitUpsideDown: 180
        case .landscapeLeft: 90
        case .landscapeRight: -90
        case .unknown: 0
        }
    }

    /// Device-frame horizon tilt from gravity: `atan2(gx, -gy)` in degrees. A portrait-upright
    /// phone (`gravity = (0, -1, 0)`) reads `0°`; landscape level reads `±90°`.
    static func rawTiltDegrees(gx: Double, gy: Double) -> Double {
        guard gx.isFinite, gy.isFinite else { return 0 }
        guard abs(gx) > 1e-12 || abs(gy) > 1e-12 else { return 0 }
        return atan2(gx, -gy) * 180.0 / .pi
    }

    /// Signed shortest-arc difference between `rawTiltDegrees` and the orientation target.
    static func relativeTiltDegrees(
        rawTiltDegrees: Double,
        orientation: CameraInterfaceOrientation
    ) -> Double {
        let delta = rawTiltDegrees - targetTiltDegrees(for: orientation)
        var wrapped = delta.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped <= -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// Pitch angle from the screen-normal gravity component: `0°` upright, `90°` flat.
    static func pitchDegrees(gz: Double) -> Double {
        let c = min(max(abs(gz.isFinite ? gz : 0), 0), 1)
        return asin(c) * 180.0 / .pi
    }

    /// Overlay opacity: fully visible upright, smooth fade between `58°` and `65°`, hidden past
    /// `65°` pitch so overhead / tabletop shots stay clear.
    static func overlayOpacity(pitchDegrees: Double) -> Double {
        guard pitchDegrees.isFinite, pitchDegrees < overheadPitchThresholdDegrees else { return 0 }
        let span = overheadPitchThresholdDegrees - overheadFadeStartDegrees
        guard span > 1e-6 else { return 1 }
        let t = min(max((pitchDegrees - overheadFadeStartDegrees) / span, 0), 1)
        return 1.0 - t * t * (3.0 - 2.0 * t)
    }

    mutating func reset() {
        isLocked = false
    }

    /// Updates hysteresis with one gravity sample. Lock-in fires once per entry into `±0.5°`;
    /// the state only unlocks after crossing `±1.2°`, so hand jitter never buzzes repeatedly.
    mutating func update(
        gx: Double,
        gy: Double,
        gz: Double,
        orientation: CameraInterfaceOrientation
    ) -> HorizonLevelReading {
        let raw = Self.rawTiltDegrees(gx: gx, gy: gy)
        let relative = Self.relativeTiltDegrees(rawTiltDegrees: raw, orientation: orientation)
        let magnitude = abs(relative)
        let wasLocked = isLocked
        if isLocked {
            if magnitude >= Self.unlockThresholdDegrees - 1e-9 {
                isLocked = false
            }
        } else if magnitude <= Self.lockInThresholdDegrees + 1e-9 {
            isLocked = true
        }
        let pitch = Self.pitchDegrees(gz: gz)
        let opacity = Self.overlayOpacity(pitchDegrees: pitch)
        let lockInEvent = !wasLocked && isLocked && opacity > 0
        return HorizonLevelReading(
            rawTiltDegrees: raw,
            relativeTiltDegrees: relative,
            pitchDegrees: pitch,
            isLevel: isLocked,
            opacity: opacity,
            lockInEvent: lockInEvent
        )
    }
}

/// Lifecycle-gated `CoreMotion` horizon monitor (Stage 12A).
///
/// Runs `CMMotionManager` device-motion updates at `30 Hz` ONLY while the horizon assist is
/// enabled AND the camera is active (not in Gallery, Settings, or the background). Any lifecycle
/// exit stops motion updates immediately to protect battery.
@MainActor
@Observable
final class HorizonLevelMonitor {
    private(set) var reading: HorizonLevelReading = .hidden
    private(set) var isRunning = false

    @ObservationIgnored private var tracker = HorizonLevelTracker()
    @ObservationIgnored private var motionManager: CMMotionManager?
    @ObservationIgnored private var orientation: CameraInterfaceOrientation = .portrait
    @ObservationIgnored private let haptic = UIImpactFeedbackGenerator(style: .light)

    /// Pure lifecycle gate: motion updates run only when the assist is enabled and the camera is
    /// active/resumed.
    nonisolated static func shouldRunMotion(levelEnabled: Bool, shouldResumeCamera: Bool) -> Bool {
        levelEnabled && shouldResumeCamera
    }

    /// Single lifecycle entry point. Starts or stops `CMMotionManager` immediately to match the
    /// gate and updates the orientation used for the target tilt angle.
    func update(
        isLevelEnabled: Bool,
        shouldResumeCamera: Bool,
        orientation: CameraInterfaceOrientation
    ) {
        self.orientation = orientation == .unknown ? .portrait : orientation
        let shouldRun = Self.shouldRunMotion(
            levelEnabled: isLevelEnabled,
            shouldResumeCamera: shouldResumeCamera
        )
        if shouldRun {
            startIfNeeded()
        } else {
            stop()
        }
    }

    private func startIfNeeded() {
        guard !isRunning else { return }
        let manager = motionManager ?? CMMotionManager()
        motionManager = manager
        guard manager.isDeviceMotionAvailable else {
            reading = .hidden
            return
        }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        tracker.reset()
        isRunning = true
        haptic.prepare()
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            let gx = motion.gravity.x
            let gy = motion.gravity.y
            let gz = motion.gravity.z
            Task { @MainActor [weak self] in
                self?.process(gx: gx, gy: gy, gz: gz)
            }
        }
    }

    private func process(gx: Double, gy: Double, gz: Double) {
        guard isRunning else { return }
        let updated = tracker.update(gx: gx, gy: gy, gz: gz, orientation: orientation)
        reading = updated
        if updated.lockInEvent {
            haptic.impactOccurred()
        }
    }

    /// Stops motion updates and resets the overlay reading. Safe to call repeatedly.
    func stop() {
        if isRunning {
            motionManager?.stopDeviceMotionUpdates()
        }
        isRunning = false
        tracker.reset()
        reading = .hidden
    }
}
