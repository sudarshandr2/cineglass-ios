import SwiftUI

/// Minimal thin-stroke open-center crosshair (`+` with a clean center gap) used by the tap-to-
/// focus reticle. The center stays empty so the subject under the focus point is never covered.
struct OpenCenterCrosshairShape: Shape {
    var armLength: CGFloat = 24
    var centerGap: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let centerX = rect.midX
        let centerY = rect.midY
        let arm = min(armLength, min(rect.width, rect.height) / 2)
        let gap = min(centerGap, arm)
        guard arm > gap else { return path }

        // Top arm.
        path.move(to: CGPoint(x: centerX, y: centerY - arm))
        path.addLine(to: CGPoint(x: centerX, y: centerY - gap))
        // Bottom arm.
        path.move(to: CGPoint(x: centerX, y: centerY + gap))
        path.addLine(to: CGPoint(x: centerX, y: centerY + arm))
        // Left arm.
        path.move(to: CGPoint(x: centerX - arm, y: centerY))
        path.addLine(to: CGPoint(x: centerX - gap, y: centerY))
        // Right arm.
        path.move(to: CGPoint(x: centerX + gap, y: centerY))
        path.addLine(to: CGPoint(x: centerX + arm, y: centerY))
        return path
    }
}
