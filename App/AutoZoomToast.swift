import Foundation

/// Floating auto-zoom confirmation pill shown for 1.4 s after a lens switch.
///
/// Each lens switch mints a new `token`; dismissal tasks compare tokens so rapid switching is
/// cancellation-safe and the pill never flickers or dismisses early.
struct AutoZoomToast: Equatable, Identifiable, Sendable {
    let token: Int
    let focalLength35mm: Double

    var id: Int { token }

    /// Pill text, e.g. `"51mm · AUTO ZOOM"`.
    var message: String {
        let focal = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(focal)mm · AUTO ZOOM"
    }
}
