import CoreGraphics
import Foundation

/// Safe-area insets in full-screen coordinates (UIKit-free so the viewfinder layout can be
/// resolved and tested on any platform).
struct ViewfinderSafeInsets: Sendable, Equatable {
    var top: CGFloat
    var leading: CGFloat
    var bottom: CGFloat
    var trailing: CGFloat

    static let zero = ViewfinderSafeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)

    /// Non-negative, finite insets that never exceed the screen size.
    func clamped(for size: CGSize) -> ViewfinderSafeInsets {
        let width = size.width.isFinite ? max(size.width, 0) : 0
        let height = size.height.isFinite ? max(size.height, 0) : 0
        return ViewfinderSafeInsets(
            top: min(max(top.isFinite ? top : 0, 0), height),
            leading: min(max(leading.isFinite ? leading : 0, 0), width),
            bottom: min(max(bottom.isFinite ? bottom : 0, 0), height),
            trailing: min(max(trailing.isFinite ? trailing : 0, 0), width)
        )
    }
}
