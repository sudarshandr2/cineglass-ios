import SwiftUI

/// Bokeh-style horizontal bottom editing dock (Stage 9B-Fix-1C).
///
/// Replaces the tall vertical scrolling panel with a clean horizontal top-level tab row
/// (`PRESETS · FILM · LENS · BLUR · CHROMA · SWIRL · SHAPE`) above a compact horizontal panel,
/// so the photo canvas keeps ~65–70% of the screen. At accessibility text sizes the panel body
/// falls back to a bounded vertical scroll so nothing is ever clipped.
struct DarkroomBottomPanel: View {
    @Bindable var darkroom: DarkroomState

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 6) {
            DarkroomTabBar(
                selection: $darkroom.activeTab,
                hasCustomFilmLab: darkroom.filmLabHasCustomTiming
            )
            panelContent
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .cineGlassDeck()
    }

    @ViewBuilder
    private var panelContent: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView(.vertical, showsIndicators: false) {
                activePanel
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            activePanel
        }
    }

    @ViewBuilder
    private var activePanel: some View {
        switch darkroom.activeTab {
        case .presets:
            PresetsPanel(darkroom: darkroom)
        case .film:
            FilmLabDarkroomPanel(darkroom: darkroom)
        case .lens:
            LensEditorPanel(darkroom: darkroom)
        case .blur:
            DarkroomOpticalTabPanel(darkroom: darkroom, tab: .blur)
        case .chroma:
            DarkroomOpticalTabPanel(darkroom: darkroom, tab: .chroma)
        case .swirl:
            DarkroomOpticalTabPanel(darkroom: darkroom, tab: .swirl)
        case .shape:
            DarkroomOpticalTabPanel(darkroom: darkroom, tab: .shape)
        }
    }
}
