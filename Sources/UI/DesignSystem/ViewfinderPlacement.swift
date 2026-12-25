import SwiftUI

extension View {
    /// Places the view inside an absolute full-screen frame resolved by `ViewfinderLayoutMetrics`.
    /// The frame is sized first and then centered on the rect's midpoint, so the rendered bounds
    /// are exactly `rect` (never overflowing the screen).
    func viewfinderPlacement(_ rect: CGRect) -> some View {
        frame(width: max(rect.width, 0), height: max(rect.height, 0))
            .position(x: rect.midX, y: rect.midY)
    }
}
