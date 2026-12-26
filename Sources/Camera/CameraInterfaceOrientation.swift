import Foundation

/// UIKit-free mirror of `UIInterfaceOrientation` so camera rotation mapping and viewfinder layout
/// decisions stay unit-testable on every platform.
///
/// `landscapeLeft` follows UIKit's meaning: the Home indicator is on the **left** side. The
/// equivalent `UIDeviceOrientation` is the opposite case (`.landscapeRight`).
enum CameraInterfaceOrientation: String, Sendable, Equatable, CaseIterable, Codable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
    case unknown

    /// `true` for the two supported landscape orientations.
    var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}
