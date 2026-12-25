import SwiftUI

/// Clean `AF` / `MF` glyph framed inside four crisp corner brackets for the focus-mode button.
/// Inherits `foregroundStyle` from its parent button; purely decorative for VoiceOver.
struct AutoFocusBracketIcon: View {
    enum Mode: Equatable {
        case auto
        case manual

        var label: String {
            switch self {
            case .auto: "AF"
            case .manual: "MF"
            }
        }
    }

    let mode: Mode

    var body: some View {
        ZStack {
            CornerBracketsShape(cornerLength: 5.5)
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            Text(mode.label)
                .font(.system(size: 11, weight: .heavy, design: .rounded))
                .tracking(0.1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(width: 25, height: 25)
        .accessibilityHidden(true)
    }
}
