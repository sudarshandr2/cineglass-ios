import Foundation

/// Pure layout math shared by the Darkroom canvas and its unit tests (Foundation-only).
enum DarkroomCanvasGeometry {
    /// Rectangle in points, centered inside its container.
    struct FitRect: Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    /// Largest centered rectangle with `aspect` (width / height) that fits inside `width × height`.
    static func aspectFitRect(aspect: Double, inWidth width: Double, inHeight height: Double) -> FitRect {
        guard width > 0, height > 0, aspect.isFinite, aspect > 0 else {
            return FitRect(x: 0, y: 0, width: max(width, 0), height: max(height, 0))
        }
        let containerAspect = width / height
        let fitWidth: Double
        let fitHeight: Double
        if aspect > containerAspect {
            fitWidth = width
            fitHeight = width / aspect
        } else {
            fitHeight = height
            fitWidth = height * aspect
        }
        return FitRect(
            x: (width - fitWidth) / 2,
            y: (height - fitHeight) / 2,
            width: fitWidth,
            height: fitHeight
        )
    }

    /// Pixel tap coordinate for a normalized focus point within a `width × height` working frame.
    static func pixelCoordinate(
        for point: FocusPointRecord,
        width: Int,
        height: Int
    ) -> (x: Int, y: Int)? {
        guard width > 0, height > 0 else { return nil }
        let x = Int((min(max(point.x, 0), 1) * Double(width)).rounded())
        let y = Int((min(max(point.y, 0), 1) * Double(height)).rounded())
        return (min(max(x, 0), width - 1), min(max(y, 0), height - 1))
    }
}
