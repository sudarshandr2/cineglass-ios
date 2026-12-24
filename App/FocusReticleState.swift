import CoreGraphics
import Foundation

/// Visual + telemetry state for the animated tap-to-focus reticle overlay.
struct FocusReticleState: Equatable, Sendable {
    /// Monotonic tap token; new taps create a new identity so the spring scale-in replays.
    let token: Int
    /// Tap location in the full-screen viewfinder coordinate space.
    let location: CGPoint
    /// Approximate subject distance in meters (Stage 2 estimate; replaced by Stage 5 depth).
    let distanceMeters: Double?
    /// Live EV100 at the moment of focus.
    let ev100: Double
    /// `true` once auto-focus has settled on the tap point.
    var isLocked: Bool
}
