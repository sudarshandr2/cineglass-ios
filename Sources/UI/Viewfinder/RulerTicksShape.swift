import SwiftUI

/// Mechanical ruler ticks laid out along the x axis of a ruler strip, anchored to the bottom edge.
///
/// `marks` are expressed in the shape's own coordinate space (points from the leading edge), so
/// callers can translate the whole strip with a GPU `.offset` during 1:1 finger tracking and
/// spring snapping.
struct RulerTicksShape: Shape {
    struct Mark: Sendable, Equatable {
        let x: CGFloat
        let height: CGFloat
    }

    let marks: [Mark]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }
        for mark in marks {
            let clampedHeight = min(max(mark.height, 0), rect.height)
            path.move(to: CGPoint(x: mark.x, y: rect.maxY))
            path.addLine(to: CGPoint(x: mark.x, y: rect.maxY - clampedHeight))
        }
        return path
    }
}
