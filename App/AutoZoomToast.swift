import Foundation

/// Floating auto-zoom confirmation pill shown for 1.4 s after a lens switch.
///
/// Each lens switch mints a new `token`; dismissal tasks compare tokens so rapid switching is
/// cancellation-safe and the pill never flickers or dismisses early.
struct AutoZoomToast: Equatable, Identifiable, Sendable {
    let token: Int
    let focalLength35mm: Double
    /// Lens short name (e.g. `"HC 80"`) for the compact Stage 8 HUD copy.
    let lensName: String?

    init(token: Int, focalLength35mm: Double, lensName: String? = nil) {
        self.token = token
        self.focalLength35mm = focalLength35mm
        self.lensName = lensName
    }

    var id: Int { token }

    /// Legacy pill copy, e.g. `"51mm · AUTO ZOOM"`.
    var message: String {
        let focal = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        return "\(focal)mm · AUTO ZOOM"
    }

    /// Compact Stage 8 floating toast copy, e.g. `"HC 80 · 51mm AUTO"`.
    var hudTitle: String {
        let focal = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        guard let lensName, !lensName.isEmpty else { return "\(focal)mm · AUTO" }
        return "\(lensName) · \(focal)mm AUTO"
    }

    /// Spoken expansion for VoiceOver.
    var accessibilityMessage: String {
        let focal = focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        guard let lensName, !lensName.isEmpty else { return "\(focal) millimeter, auto zoom" }
        return "\(lensName), \(focal) millimeter, auto zoom"
    }
}
