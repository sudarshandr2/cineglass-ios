import SwiftUI

/// Even-odd matte shape: fills `outerRect` except the `cutoutRect` window.
///
/// Used for the translucent cinema letterboxing outside the active aspect frame and for the
/// extra dimming outside the rangefinder brightline crop. Must be filled with
/// `FillStyle(eoFill: true)`.
struct FrameMatteShape: Shape {
    let outerRect: CGRect
    let cutoutRect: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addRect(outerRect)
        path.addRect(cutoutRect)
        return path
    }
}
