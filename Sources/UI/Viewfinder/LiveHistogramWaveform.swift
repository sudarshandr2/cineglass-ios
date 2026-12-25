import SwiftUI

/// Filled luminance histogram curve for the live histogram pill.
///
/// Draws a smooth closed mountain path over the 64 normalized bins (`0...1`) with a gentle power
/// lift so quiet shadows stay visible while tall midtones remain crisp. The path is smoothed with
/// midpoint quadratic curves so the 6 fps stream reads as a flowing waveform rather than bars.
struct LiveHistogramWaveform: Shape {
    var bins: [Float]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }
        let values = bins.isEmpty ? LiveHistogramMath.placeholderBins() : bins
        let count = values.count
        guard count > 0 else { return path }

        let step = rect.width / CGFloat(count)
        let usableHeight = max(rect.height - 1, 1)

        func height(for value: Float) -> CGFloat {
            let clamped = value.isFinite ? min(max(CGFloat(value), 0), 1) : 0
            let shaped = pow(clamped, 0.72)
            return rect.maxY - 0.5 - shaped * usableHeight
        }

        var points: [CGPoint] = []
        points.reserveCapacity(count + 2)
        points.append(CGPoint(x: rect.minX, y: height(for: values[0])))
        for index in 0..<count {
            let x = rect.minX + step * (CGFloat(index) + 0.5)
            points.append(CGPoint(x: x, y: height(for: values[index])))
        }
        points.append(CGPoint(x: rect.maxX, y: height(for: values[count - 1])))

        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: points[0])
        if points.count > 2 {
            for index in 1..<(points.count - 1) {
                let current = points[index]
                let next = points[index + 1]
                let midpoint = CGPoint(x: (current.x + next.x) / 2, y: (current.y + next.y) / 2)
                path.addQuadCurve(to: midpoint, control: current)
            }
            path.addQuadCurve(to: points[points.count - 1], control: points[points.count - 2])
        } else {
            path.addLine(to: points[points.count - 1])
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
