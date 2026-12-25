import SwiftUI

/// Zone 3 Row 1 scrollable strip of every discovered physical hardware focal stop
/// (`13 · 24 · 28 · 35 · 48 · 100 · 200` on iPhone 17 Pro Max). The active stop sits inside the
/// glowing Tungsten Amber halo; tapping a stop routes the physical lens + clean optical crop.
/// Shows six 44+ pt cells when space allows and scrolls cleanly when more stops exist.
struct HardwareFocalStopsStrip: View {
    let appState: AppState
    let height: CGFloat

    private var stops: [HardwareFocalStopSelection] {
        var result: [HardwareFocalStopSelection] = []
        for lens in appState.physicalLenses {
            for stop in lens.opticalCropStops {
                result.append(
                    HardwareFocalStopSelection(
                        id: "\(lens.id)-\(Int((stop.focalLength35mm * 10).rounded()))",
                        lensID: lens.id,
                        lensKind: lens.kind,
                        focalLength35mm: stop.focalLength35mm,
                        zoomFactor: stop.zoomFactor
                    )
                )
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.focalLength35mm != rhs.focalLength35mm {
                return lhs.focalLength35mm < rhs.focalLength35mm
            }
            return lhs.id < rhs.id
        }
    }

    private var activeStopID: String? {
        guard let activeID = appState.activePhysicalLensID else {
            return stops.first?.id
        }
        let zoom = max(appState.telemetry.zoomFactor, 1.0)
        let lens = appState.physicalLenses.first(where: { $0.id == activeID })
        let achieved = (lens?.nativeFocalLength35mm ?? 24.0) * zoom
        let candidates = stops.filter { $0.lensID == activeID }
        return candidates.min(by: {
            abs($0.focalLength35mm - achieved) < abs($1.focalLength35mm - achieved)
        })?.id ?? candidates.first?.id
    }

    var body: some View {
        Group {
            if stops.isEmpty {
                Text("NO HARDWARE STOPS")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    let visibleCells: CGFloat = 6
                    let inset: CGFloat = 4
                    let cellWidth = max(
                        ThemeTokens.Layout.minTouchTarget,
                        (proxy.size.width - inset * 2) / visibleCells
                    )
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            ForEach(stops) { stop in
                                stopButton(stop, cellWidth: cellWidth)
                            }
                        }
                        .padding(.horizontal, inset)
                    }
                    .scrollIndicators(.hidden)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassPill(tone: .control)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Physical hardware focal stops")
    }

    private func stopButton(
        _ stop: HardwareFocalStopSelection,
        cellWidth: CGFloat
    ) -> some View {
        let isActive = stop.id == activeStopID
        let haloDiameter = max(36, min(40, height - 6))
        return Button {
            appState.selectPhysicalLens(
                stop.lensID,
                cropFocalLength35mm: stop.focalLength35mm
            )
        } label: {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.black.opacity(0.30))
                        .frame(width: haloDiameter, height: haloDiameter)
                        .amberActiveRing(lineWidth: 1.5)
                }
                Text(stop.label)
                    .font(ThemeTokens.monoDigits(.footnote, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(width: cellWidth, height: max(height, ThemeTokens.Layout.minTouchTarget))
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(stop.label) millimeter \(stop.lensKind.displayName) focal stop")
        .accessibilityValue(isActive ? "Active" : "Tap to select this physical focal stop")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
