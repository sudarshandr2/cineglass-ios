import SwiftUI

/// Miniature 35 mm golden metallic film canister: cylindrical gold-gradient body, dark top
/// spool / cap, bottom rim, and a tiny dark film tongue. Vector-drawn in a square `Canvas` so it
/// stays crisp from 14 pt to 28 pt. Purely decorative (`accessibilityHidden(true)` at call sites).
struct FilmCanisterIcon: View {
    var size: CGFloat = 20

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            guard side > 0 else { return }
            let originX = (canvasSize.width - side) / 2
            let originY = (canvasSize.height - side) / 2
            let unit = { (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) in
                CGRect(x: originX + x * side, y: originY + y * side, width: width * side, height: height * side)
            }

            // Film tongue peeking from the right side with two tiny sprocket highlights.
            context.fill(
                Path(roundedRect: unit(0.72, 0.43, 0.21, 0.33), cornerRadius: side * 0.03),
                with: .color(Color(red: 0.12, green: 0.10, blue: 0.07))
            )
            let sprocket = Color(red: 0.86, green: 0.68, blue: 0.36).opacity(0.55)
            context.fill(Path(roundedRect: unit(0.82, 0.48, 0.05, 0.05), cornerRadius: side * 0.015), with: .color(sprocket))
            context.fill(Path(roundedRect: unit(0.82, 0.62, 0.05, 0.05), cornerRadius: side * 0.015), with: .color(sprocket))

            // Top spool knob.
            context.fill(
                Path(roundedRect: unit(0.36, 0.05, 0.22, 0.11), cornerRadius: side * 0.035),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.50, green: 0.38, blue: 0.18),
                        Color(red: 0.15, green: 0.11, blue: 0.06)
                    ]),
                    startPoint: CGPoint(x: originX + 0.36 * side, y: originY),
                    endPoint: CGPoint(x: originX + 0.58 * side, y: originY)
                )
            )

            // Cylindrical gold body.
            let body = Path(roundedRect: unit(0.22, 0.15, 0.50, 0.70), cornerRadius: side * 0.09)
            context.fill(
                body,
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.99, green: 0.87, blue: 0.55), location: 0.0),
                        .init(color: Color(red: 0.96, green: 0.65, blue: 0.14), location: 0.42),
                        .init(color: Color(red: 0.69, green: 0.41, blue: 0.08), location: 1.0)
                    ]),
                    startPoint: CGPoint(x: originX + 0.22 * side, y: originY + 0.15 * side),
                    endPoint: CGPoint(x: originX + 0.72 * side, y: originY + 0.85 * side)
                )
            )

            // Specular highlight stripe + engraved groove.
            context.fill(
                Path(roundedRect: unit(0.305, 0.23, 0.065, 0.54), cornerRadius: side * 0.03),
                with: .color(.white.opacity(0.38))
            )
            context.fill(
                Path(roundedRect: unit(0.24, 0.38, 0.46, 0.05), cornerRadius: side * 0.02),
                with: .color(.black.opacity(0.20))
            )

            // Dark top cap.
            let cap = Path(roundedRect: unit(0.16, 0.14, 0.62, 0.145), cornerRadius: side * 0.06)
            context.fill(
                cap,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.27, green: 0.21, blue: 0.12),
                        Color(red: 0.06, green: 0.05, blue: 0.035)
                    ]),
                    startPoint: CGPoint(x: originX + 0.16 * side, y: originY + 0.14 * side),
                    endPoint: CGPoint(x: originX + 0.78 * side, y: originY + 0.285 * side)
                )
            )
            context.fill(
                Path(roundedRect: unit(0.22, 0.155, 0.32, 0.028), cornerRadius: side * 0.014),
                with: .color(.white.opacity(0.22))
            )

            // Bottom rim.
            let rim = Path(roundedRect: unit(0.19, 0.825, 0.56, 0.10), cornerRadius: side * 0.045)
            context.fill(
                rim,
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.86, green: 0.58, blue: 0.16),
                        Color(red: 0.40, green: 0.24, blue: 0.05)
                    ]),
                    startPoint: CGPoint(x: originX + 0.19 * side, y: originY),
                    endPoint: CGPoint(x: originX + 0.75 * side, y: originY)
                )
            )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
