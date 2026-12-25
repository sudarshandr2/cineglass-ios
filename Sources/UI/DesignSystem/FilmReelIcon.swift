import SwiftUI

/// Circular golden cinema film reel with five sprocket holes, a recessed inner ring, a darker hub,
/// and a crisp specular arc. Vector-drawn in a square `Canvas`; purely decorative.
struct FilmReelIcon: View {
    var size: CGFloat = 22

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            guard side > 0 else { return }
            let originX = (canvasSize.width - side) / 2
            let originY = (canvasSize.height - side) / 2
            let center = CGPoint(x: originX + side / 2, y: originY + side / 2)
            let discRect = CGRect(x: originX + side * 0.05, y: originY + side * 0.05, width: side * 0.90, height: side * 0.90)
            let disc = Path(ellipseIn: discRect)

            // Golden disc.
            context.fill(
                disc,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 1.0, green: 0.88, blue: 0.56), location: 0.0),
                        .init(color: Color(red: 0.96, green: 0.65, blue: 0.14), location: 0.5),
                        .init(color: Color(red: 0.66, green: 0.39, blue: 0.07), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: originX + side * 0.1, y: originY + side * 0.05),
                    endPoint: CGPoint(x: originX + side * 0.95, y: originY + side * 0.95)
                )
            )

            // Recessed inner ring.
            let innerRect = CGRect(x: originX + side * 0.17, y: originY + side * 0.17, width: side * 0.66, height: side * 0.66)
            context.stroke(
                Path(ellipseIn: innerRect),
                with: .color(.black.opacity(0.28)),
                lineWidth: side * 0.05
            )

            // Five sprocket holes evenly spaced around the reel.
            let holeRadius = side * 0.105
            let orbit = side * 0.29
            let holeColor = Color(red: 0.10, green: 0.075, blue: 0.03).opacity(0.92)
            for index in 0..<5 {
                let angle = -CGFloat.pi / 2 + CGFloat(index) * (2 * .pi / 5)
                let holeCenter = CGPoint(
                    x: center.x + cos(angle) * orbit,
                    y: center.y + sin(angle) * orbit
                )
                let holeRect = CGRect(
                    x: holeCenter.x - holeRadius,
                    y: holeCenter.y - holeRadius,
                    width: holeRadius * 2,
                    height: holeRadius * 2
                )
                context.fill(Path(ellipseIn: holeRect), with: .color(holeColor))
                context.stroke(
                    Path(ellipseIn: holeRect.insetBy(dx: -side * 0.012, dy: -side * 0.012)),
                    with: .color(Color(red: 1.0, green: 0.84, blue: 0.48).opacity(0.45)),
                    lineWidth: side * 0.022
                )
            }

            // Hub + center bore.
            let hubRadius = side * 0.135
            let hubRect = CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)
            context.fill(
                Path(ellipseIn: hubRect),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 1.0, green: 0.90, blue: 0.62),
                        Color(red: 0.78, green: 0.50, blue: 0.10)
                    ]),
                    startPoint: CGPoint(x: hubRect.minX, y: hubRect.minY),
                    endPoint: CGPoint(x: hubRect.maxX, y: hubRect.maxY)
                )
            )
            let boreRadius = side * 0.052
            let boreRect = CGRect(x: center.x - boreRadius, y: center.y - boreRadius, width: boreRadius * 2, height: boreRadius * 2)
            context.fill(Path(ellipseIn: boreRect), with: .color(holeColor))

            // Specular arc along the top-left rim.
            var arc = Path()
            arc.addArc(
                center: center,
                radius: side * 0.40,
                startAngle: .degrees(205),
                endAngle: .degrees(255),
                clockwise: false
            )
            context.stroke(arc, with: .color(.white.opacity(0.5)), style: StrokeStyle(lineWidth: side * 0.045, lineCap: .round))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
