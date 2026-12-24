import SwiftUI

/// Classic rule-of-thirds grid: two vertical and two horizontal hairlines inside `rect`.
struct RuleOfThirdsShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let fractions: [CGFloat] = [1.0 / 3.0, 2.0 / 3.0]
        for fraction in fractions {
            let x = rect.minX + rect.width * fraction
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))

            let y = rect.minY + rect.height * fraction
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}
