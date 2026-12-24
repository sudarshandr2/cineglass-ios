import SwiftUI

/// Optical corner brackets drawn inside `rect`: four L-shaped 90° corners pointing inward.
/// Shared by the frame-guide corners, rangefinder brightline crop, and tap-to-focus reticle.
struct CornerBracketsShape: Shape {
    var cornerLength: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let length = max(0, min(cornerLength, min(rect.width, rect.height) / 2))
        guard length > 0 else { return path }

        // Top-leading
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + length))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + length, y: rect.minY))

        // Top-trailing
        path.move(to: CGPoint(x: rect.maxX - length, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + length))

        // Bottom-trailing
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - length))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - length, y: rect.maxY))

        // Bottom-leading
        path.move(to: CGPoint(x: rect.minX + length, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - length))

        return path
    }
}
