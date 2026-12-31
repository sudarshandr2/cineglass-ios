import CoreGraphics
import Foundation
import Testing
@testable import CineGlass

@Suite("Stage 9A.1 framed viewfinder layout bounds, live histogram & Hugging Face tree parser")
struct ViewfinderLayoutBoundsTests {
    // MARK: - Fixtures

    private struct ScreenFixture: Sendable, CustomStringConvertible {
        let name: String
        let size: CGSize
        let safeArea: ViewfinderSafeInsets

        var description: String { "\(name) \(Int(size.width))x\(Int(size.height))" }
    }

    private static let portraitScreens: [ScreenFixture] = [
        ScreenFixture(
            name: "iPhone SE 3",
            size: CGSize(width: 375, height: 667),
            safeArea: ViewfinderSafeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)
        ),
        ScreenFixture(
            name: "iPhone 16 Pro",
            size: CGSize(width: 393, height: 852),
            safeArea: ViewfinderSafeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        ),
        ScreenFixture(
            name: "iPhone 16 Pro Max",
            size: CGSize(width: 430, height: 932),
            safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        ),
        ScreenFixture(
            name: "iPhone 17 Pro Max",
            size: CGSize(width: 440, height: 956),
            safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        )
    ]

    private static let landscapeScreens: [ScreenFixture] = [
        ScreenFixture(
            name: "iPhone 16 Pro landscape left",
            size: CGSize(width: 852, height: 393),
            safeArea: ViewfinderSafeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        ),
        ScreenFixture(
            name: "iPhone 16 Pro Max landscape right",
            size: CGSize(width: 932, height: 430),
            safeArea: ViewfinderSafeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        )
    ]

    private static let portraitControlIDs: [ViewfinderElementID] = [
        .modeSwitch, .formatPickerPill, .hdrToggle, .flashButton, .settingsButton,
        .lensTile, .filmTile, .manualModeButton, .depthButton,
        .thumbnailButton, .shutterButton
    ]

    private static let landscapeControlIDs: [ViewfinderElementID] = [
        .modeSwitch, .formatPickerPill, .hdrToggle, .flashButton, .settingsButton,
        .landscapeLensTile, .landscapeFilmTile, .landscapeShutterButton,
        .landscapeThumbnailButton, .landscapeManualModeButton, .landscapeDepthButton
    ]

    private static func assertStrictlyInside(
        _ rect: CGRect,
        safeArea: ViewfinderSafeInsets,
        screen: CGSize,
        label: String
    ) {
        let eps: CGFloat = 0.001
        let tolerance: CGFloat = 0.01
        let padding = ViewfinderLayoutMetrics.horizontalPadding
        #expect(rect.width > 0 && rect.height > 0, "\(label) must have a positive size")
        #expect(rect.minX >= safeArea.leading + padding - eps, "\(label) breaches leading \(padding) pt padding: \(rect.minX)")
        #expect(rect.maxX <= screen.width - safeArea.trailing - padding + eps, "\(label) breaches trailing \(padding) pt padding: \(rect.maxX)")
        #expect(rect.minY >= safeArea.top - eps, "\(label) breaches top safe area: \(rect.minY)")
        #expect(rect.maxY <= screen.height - safeArea.bottom + eps, "\(label) breaches bottom safe area: \(rect.maxY)")
        #expect(rect.minX >= -tolerance && rect.minY >= -tolerance, "\(label) has a negative origin")
        #expect(rect.maxX <= screen.width + tolerance && rect.maxY <= screen.height + tolerance, "\(label) overflows the screen")
        #expect(rect.width.isFinite && rect.height.isFinite && rect.width <= screen.width && rect.height <= screen.height, "\(label) has an invalid size")
    }

    private static func assertNoOverlap(_ lhs: CGRect, _ rhs: CGRect, _ label: String) {
        let overlap = lhs.insetBy(dx: 0.25, dy: 0.25).intersects(rhs.insetBy(dx: 0.25, dy: 0.25))
        #expect(!overlap, "\(label) overlaps: \(lhs) vs \(rhs)")
    }

    // MARK: - Portrait three-zone layout

    @Test("Portrait Rams layout fits SE, 16 Pro, 16 Pro Max and 17 Pro Max inside the safe area")
    func portraitLayoutFitsEveryScreen() {
        for fixture in Self.portraitScreens {
            let layout = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea)
            #expect(layout.orientation == .portrait, "\(fixture) orientation")
            #expect(layout.topBarRect.minX == fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding)
            #expect(layout.topBarRect.maxX == fixture.size.width - fixture.safeArea.trailing - ViewfinderLayoutMetrics.horizontalPadding)
            #expect(ViewfinderLayoutMetrics.horizontalPadding == 16, "strict 16 pt horizontal margins")

            // Zone 1: single 44 pt top instrument bar below the status bar / Dynamic Island safe
            // area, with the safe area applied exactly ONCE (4...16 pt gap).
            #expect(layout.topBarRect.minY >= fixture.safeArea.top - 0.001, "\(fixture) top bar breaches safe area")
            let topGap = layout.topBarRect.minY - fixture.safeArea.top
            #expect(topGap >= 4 && topGap <= 16, "\(fixture) top bar starts \(topGap) pt below the safe area (expected 4...16 pt)")
            #expect(layout.topBarRect.height == ViewfinderLayoutMetrics.topBarHeight, "\(fixture) single 44 pt top instrument bar")
            #expect(layout.topBarRect.height == 44)

            let frames = layout.elementFrames
            for id in Self.portraitControlIDs {
                guard let rect = frames[id] else {
                    Issue.record("\(fixture): missing frame for \(id.rawValue)")
                    continue
                }
                Self.assertStrictlyInside(rect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) \(id.rawValue)")
                #expect(rect.height >= 44 - 0.001, "\(fixture) \(id.rawValue) height \(rect.height) below 44 pt")
            }
            Self.assertStrictlyInside(layout.topBarRect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) topBar")
            Self.assertStrictlyInside(layout.portraitDeckRect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) portraitDeck")

            // Single top bar: [ Film | Normal ] · format key · HDR · Flash · Settings — zero overlap.
            Self.assertNoOverlap(layout.modeSwitch, layout.formatPickerPill, "\(fixture) mode/format")
            Self.assertNoOverlap(layout.formatPickerPill, layout.hdrToggle, "\(fixture) format/hdr")
            Self.assertNoOverlap(layout.hdrToggle, layout.flashButton, "\(fixture) hdr/flash")
            Self.assertNoOverlap(layout.flashButton, layout.settingsButton, "\(fixture) flash/settings")
            #expect(layout.modeSwitch.width >= 88 && layout.modeSwitch.height == 44)
            #expect(layout.formatPickerPill.width >= 44 && layout.formatPickerPill.height == 44)
            #expect(layout.hdrToggle.width >= 44 && layout.hdrToggle.height >= 44)
            #expect(layout.flashButton.width >= 44 && layout.flashButton.height >= 44)
            #expect(layout.settingsButton.width >= 44 && layout.settingsButton.height >= 44)
            #expect(layout.formatPopoverRect.height >= 224, "\(fixture) format popover must fit four 44 pt rows")
            #expect(layout.formatPopoverRect.height <= layout.panelRegion.height + 0.001)

            // Transient warning banners float 16 pt INSIDE the viewfinder top-centre.
            let toast = layout.toastRect
            #expect(toast.minX >= layout.viewfinderRect.minX + ViewfinderLayoutMetrics.toastInset - 0.001, "\(fixture) toast breaches viewfinder inset")
            #expect(toast.maxX <= layout.viewfinderRect.maxX - ViewfinderLayoutMetrics.toastInset + 0.001, "\(fixture) toast breaches viewfinder inset")
            #expect(toast.minY >= layout.viewfinderRect.minY + ViewfinderLayoutMetrics.toastInset - 0.001, "\(fixture) toast must sit inside the viewfinder")
            #expect(toast.minY > layout.topBarRect.maxY, "\(fixture) toast must clear the top bar")

            // Zone 2: untouchable optical viewfinder frame strictly separated from both decks.
            let viewfinder = layout.viewfinderRect
            Self.assertStrictlyInside(viewfinder, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) viewfinderWindow")
            #expect(viewfinder.width > 100 && viewfinder.height > 100, "\(fixture) viewfinder too small: \(viewfinder)")
            #expect(!viewfinder.intersects(layout.topBarRect), "\(fixture) viewfinder intersects top bar")
            #expect(!viewfinder.intersects(layout.portraitDeckRect), "\(fixture) viewfinder intersects lower deck")
            #expect(viewfinder.minY >= layout.topBarRect.maxY + ViewfinderLayoutMetrics.viewfinderGap - 0.1, "\(fixture) viewfinder must clear top bar by the viewfinder gap")
            #expect(viewfinder.maxY <= layout.portraitDeckRect.minY - ViewfinderLayoutMetrics.viewfinderGap + 0.1, "\(fixture) viewfinder must clear lower deck by the viewfinder gap")
            let portraitRatio = Double(viewfinder.width / max(viewfinder.height, 1))
            let expectedRatio = 1.0 / layout.viewfinderAspectRatio
            #expect(abs(portraitRatio - expectedRatio) < 0.01, "\(fixture) viewfinder aspect mismatch: \(portraitRatio) vs \(expectedRatio)")
            #expect(frames[.viewfinderWindow] == viewfinder)

            // Zone 3: two-row lower camera deck cleanly above the home indicator (≥ 12 pt breathing).
            #expect(layout.portraitDeckRect.maxY <= fixture.size.height - fixture.safeArea.bottom - 12 + 0.01,
                    "\(fixture) lower deck breaches 12 pt breathing room")
            #expect(layout.portraitDeckRect.maxY <= fixture.size.height - fixture.safeArea.bottom)
            Self.assertNoOverlap(layout.lensTile, layout.filmTile, "\(fixture) lens/film tile")
            #expect(layout.lensTile.height >= 44 && layout.filmTile.height >= 44)
            #expect(abs(layout.lensTile.width - layout.filmTile.width) < 0.5, "\(fixture) balanced LENS/FILM tiles")
            #expect(layout.lensTile.width >= 140, "\(fixture) instrument tile too narrow: \(layout.lensTile.width)")
            #expect(layout.shutterButton.minY >= layout.lensTile.maxY + ViewfinderLayoutMetrics.rowSpacing - 0.1, "\(fixture) shutter dock must clear the instrument strip")
            #expect(layout.shutterButton.width >= 72 && layout.shutterButton.height >= 72)
            #expect(layout.thumbnailButton.width >= 44 && layout.thumbnailButton.height >= 44)
            #expect(layout.manualModeButton.width >= 44 && layout.manualModeButton.height >= 44)
            #expect(layout.depthButton.width >= 44 && layout.depthButton.height >= 44)
            Self.assertNoOverlap(layout.thumbnailButton, layout.shutterButton, "\(fixture) thumb/shutter")
            Self.assertNoOverlap(layout.shutterButton, layout.manualModeButton, "\(fixture) shutter/manual")
            Self.assertNoOverlap(layout.manualModeButton, layout.depthButton, "\(fixture) manual/depth")
            #expect(layout.manualModeButton.midY == layout.depthButton.midY)
            #expect(abs(layout.shutterButton.midX - fixture.size.width / 2) < 1.0, "\(fixture) shutter centered")

            // Drawers, format popover and manual tray all live inside panelRegion (never move the frame).
            #expect(layout.panelRegion.minY >= layout.topBarRect.maxY)
            #expect(layout.panelRegion.maxY <= layout.portraitDeckRect.minY)
            #expect(layout.panelRegion.height > 180, "\(fixture) panel region too short: \(layout.panelRegion.height)")
            for rect in [layout.manualOverlayRect, layout.lensDrawerRect, layout.filmDrawerRect, layout.formatPopoverRect] {
                #expect(rect.width > 100 && rect.height > 0, "\(fixture) empty drawer rect")
                #expect(rect.minX >= layout.panelRegion.minX - 0.01 && rect.maxX <= layout.panelRegion.maxX + 0.01)
                #expect(rect.minY >= layout.panelRegion.minY - 0.01 && rect.maxY <= layout.panelRegion.maxY + 0.01)
                #expect(!rect.intersects(layout.topBarRect))
                #expect(!rect.intersects(layout.portraitDeckRect))
            }
            #expect(abs(layout.formatPopoverRect.minY - layout.panelRegion.minY) < 0.001, "format popover anchors below the top bar")
            #expect(abs(layout.manualOverlayRect.maxY - layout.panelRegion.maxY) < 0.001, "manual tray anchors above the deck")
        }
    }

    @Test("Portrait viewfinder window tracks 4:3, 3:2, 16:9 and 1:1 aspects without touching chrome")
    func portraitViewfinderAspectVariants() {
        let fixture = ScreenFixture(
            name: "iPhone 17 Pro Max",
            size: CGSize(width: 440, height: 956),
            safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        )
        for ratio in [4.0 / 3.0, 3.0 / 2.0, 16.0 / 9.0, 1.0] {
            let layout = ViewfinderLayoutMetrics(
                screenSize: fixture.size,
                safeArea: fixture.safeArea,
                viewfinderAspectRatio: ratio
            )
            let viewfinder = layout.viewfinderRect
            #expect(abs(layout.viewfinderAspectRatio - ratio) < 1e-9)
            #expect(abs(Double(viewfinder.width / max(viewfinder.height, 1)) - (1.0 / ratio)) < 0.01)
            #expect(!viewfinder.intersects(layout.topBarRect))
            #expect(!viewfinder.intersects(layout.portraitDeckRect))
            #expect(abs(viewfinder.midX - fixture.size.width / 2) < 1.0, "viewfinder stays horizontally centered")
            #expect(abs(viewfinder.midY - (layout.topBarRect.maxY + layout.portraitDeckRect.minY) / 2) < 1.0)
        }
        // Invalid aspect ratios fall back to 3:2.
        let invalid = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea, viewfinderAspectRatio: .nan)
        #expect(abs(invalid.viewfinderAspectRatio - 1.5) < 1e-9)
    }

    @Test("Accessibility text sizes keep portrait controls in bounds and preserve 44 pt targets")
    func portraitAccessibilityLayout() {
        for fixture in Self.portraitScreens {
            let layout = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea, isAccessibilitySize: true)
            for id in Self.portraitControlIDs {
                guard let rect = layout.elementFrames[id] else {
                    Issue.record("\(fixture) AX: missing frame for \(id.rawValue)")
                    continue
                }
                Self.assertStrictlyInside(rect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) AX \(id.rawValue)")
                #expect(rect.height >= 44 - 0.001, "\(fixture) AX \(id.rawValue) height \(rect.height) below 44 pt")
            }
            Self.assertNoOverlap(layout.modeSwitch, layout.formatPickerPill, "\(fixture) AX mode/format")
            Self.assertNoOverlap(layout.formatPickerPill, layout.hdrToggle, "\(fixture) AX format/hdr")
            Self.assertNoOverlap(layout.hdrToggle, layout.flashButton, "\(fixture) AX hdr/flash")
            Self.assertNoOverlap(layout.flashButton, layout.settingsButton, "\(fixture) AX flash/settings")
            #expect(layout.formatPickerPill.width >= 44, "\(fixture) AX format key stays tappable")
            #expect(layout.hdrToggle.width >= 44 && layout.hdrToggle.height >= 44)
            #expect(layout.formatPopoverRect.height <= layout.panelRegion.height + 0.001)
            #expect(!layout.viewfinderRect.intersects(layout.topBarRect))
            #expect(!layout.viewfinderRect.intersects(layout.portraitDeckRect))
            #expect(layout.shutterButton.width >= 72)
            #expect(layout.lensTile.width >= 88)
            #expect(layout.portraitDeckRect.maxY <= fixture.size.height - fixture.safeArea.bottom - 12 + 0.01)
        }
    }

    // MARK: - Landscape layout

    @Test("Landscape Rams layout fits 852x393 and 932x430 with Dynamic Island clearance for panels")
    func landscapeLayoutFitsEveryScreen() {
        for fixture in Self.landscapeScreens {
            let layout = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea)
            #expect(layout.orientation == .landscape, "\(fixture) orientation")
            #expect(layout.topBarRect.minX == fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding, "\(fixture) leading Dynamic Island clearance")
            #expect(layout.topBarRect.maxX == fixture.size.width - fixture.safeArea.trailing - ViewfinderLayoutMetrics.horizontalPadding)
            #expect(layout.topBarRect.height == 44)

            let frames = layout.elementFrames
            for id in Self.landscapeControlIDs {
                guard let rect = frames[id] else {
                    Issue.record("\(fixture) landscape: missing frame for \(id.rawValue)")
                    continue
                }
                Self.assertStrictlyInside(rect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) \(id.rawValue)")
                #expect(rect.height >= 44 - 0.001, "\(fixture) \(id.rawValue) height \(rect.height) below 44 pt")
            }
            Self.assertStrictlyInside(layout.landscapeRailRect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) rail")

            // Top bar row order.
            Self.assertNoOverlap(layout.modeSwitch, layout.formatPickerPill, "\(fixture) mode/format")
            Self.assertNoOverlap(layout.formatPickerPill, layout.hdrToggle, "\(fixture) format/hdr")
            Self.assertNoOverlap(layout.hdrToggle, layout.flashButton, "\(fixture) hdr/flash")
            Self.assertNoOverlap(layout.flashButton, layout.settingsButton, "\(fixture) flash/settings")
            #expect(layout.formatPickerPill.width >= 44, "\(fixture) landscape format key stays tappable")
            #expect(layout.formatPopoverRect.height <= layout.panelRegion.height + 0.001, "\(fixture) format popover must fit the panel region")

            // Right thumb rail: LENS / FILM tiles, 72 pt shutter, bottom row thumbnail + A/M + depth.
            Self.assertNoOverlap(layout.landscapeLensTile, layout.landscapeFilmTile, "\(fixture) rail lens/film")
            Self.assertNoOverlap(layout.landscapeFilmTile, layout.landscapeShutterButton, "\(fixture) rail film/shutter")
            Self.assertNoOverlap(layout.landscapeShutterButton, layout.landscapeThumbnailButton, "\(fixture) rail shutter/thumb")
            Self.assertNoOverlap(layout.landscapeThumbnailButton, layout.landscapeManualModeButton, "\(fixture) rail thumb/manual")
            Self.assertNoOverlap(layout.landscapeManualModeButton, layout.landscapeDepthButton, "\(fixture) rail manual/depth")
            #expect(layout.landscapeShutterButton.width >= 72 && layout.landscapeShutterButton.height >= 72)
            #expect(layout.landscapeLensTile.height >= 44 && layout.landscapeFilmTile.height >= 44)
            for rect in [
                layout.landscapeLensTile, layout.landscapeFilmTile, layout.landscapeShutterButton,
                layout.landscapeThumbnailButton, layout.landscapeManualModeButton, layout.landscapeDepthButton
            ] {
                let rail = layout.landscapeRailRect
                let insideRailColumn = rect.minX >= rail.minX - 0.01 && rect.maxX <= rail.maxX + 0.01
                    && rect.minY >= rail.minY - 0.01 && rect.maxY <= rail.maxY + 0.01
                #expect(insideRailColumn, "\(fixture) rail item outside rail column: \(rect)")
            }
            Self.assertNoOverlap(layout.landscapeRailRect, layout.topBarRect, "\(fixture) rail/topBar")

            // Optical frame: fitted between content leading edge and rail clearance.
            let frame = layout.viewfinderRect
            #expect(frame.width > 100 && frame.height > 100)
            #expect(abs(Double(frame.width / frame.height) - layout.viewfinderAspectRatio) < 0.02)
            #expect(frame.minX >= layout.contentRect.minX - 0.5)
            #expect(frame.maxX <= layout.landscapeRailRect.minX - ViewfinderLayoutMetrics.viewfinderGap + 0.5)
            #expect(frame.minY >= layout.topBarRect.maxY + ViewfinderLayoutMetrics.viewfinderGap - 0.5)
            #expect(frame.maxY <= fixture.size.height - fixture.safeArea.bottom - ViewfinderLayoutMetrics.bottomInset + 0.5)

            // Panel region is bounded to the leading side and strictly clears both Dynamic Island
            // insets + 16 pt margins and the right thumb rail.
            #expect(layout.panelRegion.minX >= fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding - 0.001,
                    "\(fixture) panel region must clear the left Dynamic Island inset")
            #expect(layout.panelRegion.maxX <= fixture.size.width - fixture.safeArea.trailing - ViewfinderLayoutMetrics.horizontalPadding + 0.001)
            #expect(layout.panelRegion.maxX <= layout.landscapeRailRect.minX)
            #expect(layout.panelRegion.maxY <= fixture.size.height - fixture.safeArea.bottom - ViewfinderLayoutMetrics.bottomInset + 0.001)
            #expect(layout.panelRegion.width >= 300 && layout.panelRegion.width <= 420)
            #expect(layout.panelRegion.height >= 200, "\(fixture) landscape panel region too short: \(layout.panelRegion.height)")
        }
    }

    @Test("Landscape accessibility sizes still fit inside both landscape screens")
    func landscapeAccessibilityLayout() {
        for fixture in Self.landscapeScreens {
            let layout = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea, isAccessibilitySize: true)
            for id in Self.landscapeControlIDs {
                guard let rect = layout.elementFrames[id] else {
                    Issue.record("\(fixture) AX landscape: missing frame for \(id.rawValue)")
                    continue
                }
                Self.assertStrictlyInside(rect, safeArea: fixture.safeArea, screen: fixture.size, label: "\(fixture) AX \(id.rawValue)")
            }
            Self.assertNoOverlap(layout.landscapeLensTile, layout.landscapeFilmTile, "\(fixture) AX rail lens/film")
            Self.assertNoOverlap(layout.landscapeFilmTile, layout.landscapeShutterButton, "\(fixture) AX rail film/shutter")
            Self.assertNoOverlap(layout.landscapeShutterButton, layout.landscapeThumbnailButton, "\(fixture) AX rail shutter/thumb")
            Self.assertNoOverlap(layout.landscapeThumbnailButton, layout.landscapeManualModeButton, "\(fixture) AX rail thumb/manual")
            Self.assertNoOverlap(layout.landscapeManualModeButton, layout.landscapeDepthButton, "\(fixture) AX rail manual/depth")
            #expect(layout.panelRegion.minX >= fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding - 0.001)
        }
    }

    @Test("Portrait 4:3 and 3:2 viewfinders fill >= 88% of available content width on 430x932 and larger iPhones")
    func portraitWideViewfinderFillsAvailableWidth() {
        let fixtures = [
            ScreenFixture(
                name: "iPhone 17 Pro Max 430x932",
                size: CGSize(width: 430, height: 932),
                safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
            ),
            ScreenFixture(
                name: "iPhone 17 Pro Max 440x956",
                size: CGSize(width: 440, height: 956),
                safeArea: ViewfinderSafeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
            )
        ]
        for fixture in fixtures {
            for ratio in [4.0 / 3.0, 3.0 / 2.0] {
                let layout = ViewfinderLayoutMetrics(
                    screenSize: fixture.size,
                    safeArea: fixture.safeArea,
                    viewfinderAspectRatio: ratio
                )
                let availableWidth = layout.contentRect.width
                let fill = layout.viewfinderRect.width / max(availableWidth, 1)
                #expect(fill >= 0.88, "\(fixture) \(ratio): viewfinder fills only \(fill * 100)% of available width (\(layout.viewfinderRect))")
                #expect(abs(layout.viewfinderRect.midX - fixture.size.width / 2) < 1.0, "\(fixture) \(ratio): viewfinder must stay centered")
                #expect(!layout.viewfinderRect.intersects(layout.topBarRect), "\(fixture) \(ratio): viewfinder touches top deck")
                #expect(!layout.viewfinderRect.intersects(layout.portraitDeckRect), "\(fixture) \(ratio): viewfinder touches bottom deck")
                #expect(layout.viewfinderRect.minX >= fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding - 0.001, "\(fixture) \(ratio): left margin below 12 pt")
                #expect(layout.viewfinderRect.maxX <= fixture.size.width - fixture.safeArea.trailing - ViewfinderLayoutMetrics.horizontalPadding + 0.001, "\(fixture) \(ratio): right margin below 12 pt")
            }
            // Single safe-area application: top deck starts 4...16 pt below the safe area.
            let layout = ViewfinderLayoutMetrics(screenSize: fixture.size, safeArea: fixture.safeArea)
            let topGap = layout.topBarRect.minY - fixture.safeArea.top
            #expect(topGap >= 4 && topGap <= 16, "\(fixture) top safe-area gap \(topGap) pt outside 4...16 pt (double inset bug)")
            #expect(layout.contentRect.minY == fixture.safeArea.top)
            #expect(layout.contentRect.minX == fixture.safeArea.leading + ViewfinderLayoutMetrics.horizontalPadding)
            #expect(layout.portraitDeckRect.maxY <= fixture.size.height - fixture.safeArea.bottom - 12 + 0.01)
        }
    }

    @Test("Degenerate sizes never yield negative rects or NaN values")
    func degenerateLayoutSanitizesInputs() {
        for size in [CGSize.zero, CGSize(width: 100, height: 100), CGSize(width: CGFloat.nan, height: 400)] {
            let layout = ViewfinderLayoutMetrics(screenSize: size, safeArea: ViewfinderSafeInsets(top: 999, leading: 999, bottom: -40, trailing: .infinity))
            for (id, rect) in layout.elementFrames {
                #expect(!rect.width.isNaN && !rect.height.isNaN, "NaN frame for \(id.rawValue)")
                #expect(rect.width >= 0 && rect.height >= 0, "Negative frame for \(id.rawValue)")
            }
            #expect(!layout.shutterButton.width.isNaN)
            #expect(!layout.viewfinderRect.width.isNaN && !layout.viewfinderRect.height.isNaN)
        }
    }

    // MARK: - LiveHistogramMath

    @Test("LiveHistogramMath produces 64 normalized bins from a strided Y plane")
    func histogramNormalization() {
        #expect(LiveHistogramMath.binCount == 64)

        // Placeholder mountain curve: 64 finite bins, peak exactly 1.0, all within 0...1.
        let placeholder = LiveHistogramMath.placeholderBins()
        #expect(placeholder.count == 64)
        #expect(placeholder.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(abs((placeholder.max() ?? 0) - 1.0) < 1e-6)
        #expect(LiveHistogramMath.peakBinIndex(placeholder) > 16 && LiveHistogramMath.peakBinIndex(placeholder) < 40)

        // Mid-gray plane (luma 128) → single peak in bin 32 (128 * 64 / 256).
        let width = 160
        let height = 120
        let bytesPerRow = width + 24
        var plane = [UInt8](repeating: 7, count: bytesPerRow * height) // padding bytes must be ignored
        for row in 0..<height {
            for column in 0..<width {
                plane[row * bytesPerRow + column] = 128
            }
        }
        let gray = LiveHistogramMath.histogram(yBytes: plane, width: width, height: height, bytesPerRow: bytesPerRow)
        #expect(gray.count == 64)
        #expect(gray[32] == 1.0)
        #expect(gray.filter { $0 > 0 }.count == 1)
        #expect(abs(gray.reduce(0, +) - 1.0) < 1e-5)

        // Black plane → bin 0 dominates; white plane → bin 63 dominates.
        let black = LiveHistogramMath.histogram(yBytes: [UInt8](repeating: 0, count: 64 * 48), width: 64, height: 48)
        #expect(black[0] == 1.0 && black[63] == 0)
        let white = LiveHistogramMath.histogram(yBytes: [UInt8](repeating: 255, count: 64 * 48), width: 64, height: 48)
        #expect(white[63] == 1.0 && white[0] == 0)

        // A two-level plane (quarter at luma 0, three quarters at luma 200) normalizes to 1.0 and 1/3.
        var mixed = [UInt8](repeating: 200, count: 64 * 48)
        let targetBin = 200 * 64 / 256
        for index in 0..<mixed.count where index % 4 == 0 {
            mixed[index] = 0
        }
        let bins = LiveHistogramMath.histogram(yBytes: mixed, width: 64, height: 48)
        #expect(bins[0] > 0 && bins[targetBin] == 1.0)
        #expect(bins.filter { $0 > 0 && $0 < 1.0 }.allSatisfy { abs($0 - bins[0]) < 1e-6 })

        // Malformed inputs fall back to the placeholder instead of crashing.
        #expect(LiveHistogramMath.histogram(yBytes: [], width: 0, height: 10) == placeholder)
        #expect(LiveHistogramMath.histogram(yBytes: [1, 2, 3], width: 10, height: 10) == placeholder)
        #expect(LiveHistogramMath.normalized([0, 0, 0]).allSatisfy { $0 == 0 })
    }

    @Test("LiveHistogramMath frame pacing caps sampling at 6 fps")
    func histogramFramePacing() {
        #expect(abs(LiveHistogramMath.maximumFramesPerSecond - 6.0) < 1e-9)
        #expect(abs(LiveHistogramMath.minimumSampleInterval - 1.0 / 6.0) < 1e-9)

        #expect(LiveHistogramMath.shouldSample(now: 100, lastSampleTime: 0))
        #expect(!LiveHistogramMath.shouldSample(now: 100.10, lastSampleTime: 100))
        #expect(!LiveHistogramMath.shouldSample(now: 100.16, lastSampleTime: 100))
        #expect(LiveHistogramMath.shouldSample(now: 100.167, lastSampleTime: 100))
        #expect(!LiveHistogramMath.shouldSample(now: .nan, lastSampleTime: 0))
    }

    // MARK: - Camera rotation

    @Test("Video rotation angles keep portrait and both landscape orientations upright")
    func cameraVideoRotationMapping() {
        #expect(CameraVideoRotation.rotationAngle(for: .portrait) == 90)
        #expect(CameraVideoRotation.rotationAngle(for: .portraitUpsideDown) == 270)
        #expect(CameraVideoRotation.rotationAngle(for: .landscapeLeft) == 180)
        #expect(CameraVideoRotation.rotationAngle(for: .landscapeRight) == 0)
        #expect(CameraVideoRotation.rotationAngle(for: .unknown) == 90)

        #expect(CameraVideoRotation.resolvedOrientation(for: CGSize(width: 393, height: 852), reported: .unknown) == .portrait)
        #expect(CameraVideoRotation.resolvedOrientation(for: CGSize(width: 852, height: 393), reported: .unknown) == .landscapeRight)
        #expect(CameraVideoRotation.resolvedOrientation(for: CGSize(width: 393, height: 852), reported: .landscapeLeft) == .landscapeLeft)

        #expect(CameraVideoRotation.normalizedAngle(0) == 0)
        #expect(CameraVideoRotation.normalizedAngle(89) == 90)
        #expect(CameraVideoRotation.normalizedAngle(181) == 180)
        #expect(CameraVideoRotation.normalizedAngle(-90) == 270)
        #expect(CameraVideoRotation.normalizedAngle(450) == 90)
        #expect(CameraVideoRotation.normalizedAngle(.nan) == 90)
        #expect(CameraVideoRotation.isLandscapePreview(size: CGSize(width: 852, height: 393)))
        #expect(!CameraVideoRotation.isLandscapePreview(size: CGSize(width: 393, height: 852)))
    }

    // MARK: - New control-state & formatting helpers

    @Test("Exposure bias, manual focus scale, flash mode and Stage 8/9A.1 HUD copy helpers")
    func stage8HelperMath() {
        // Exposure-bias scale: 19 third-stop detents from -3.0 to +3.0 with 0.0 at the midpoint.
        let ev = ParameterScale.exposureBias
        #expect(ev.count == 19)
        #expect(abs(ev.values[0] + 3.0) < 1e-9)
        #expect(abs(ev.values[ev.defaultIndex]) < 1e-9)
        #expect(abs(ev.values[18] - 3.0) < 1e-9)
        #expect(ParameterScale.formatExposureBias(0) == "0.0")
        #expect(ParameterScale.formatExposureBias(0.3333) == "+0.3")
        #expect(ParameterScale.formatExposureBias(-1.0) == "-1.0")

        // Clamping + finite sanitizing on CameraControlState.
        var state = CameraControlState.neutral
        #expect(state.setExposureBias(5.0) == 3.0)
        #expect(state.exposureBiasEV == 3.0)
        #expect(state.setExposureBias(-12.0) == -3.0)
        #expect(state.setExposureBias(.nan) == 0.0)
        #expect(state.exposureBiasEV == 0.0)
        // Exposure compensation alone is not part of the legacy `hasManualOverrides` flag.
        _ = state.setExposureBias(1.0)
        #expect(!state.hasManualOverrides)

        // Manual-focus scale: 51 detents from infinity (0.0) to closest focus (1.0).
        let focus = ParameterScale.manualFocus
        #expect(focus.count == 51)
        #expect(focus.values.first == 0.0 && focus.values.last == 1.0)
        #expect(ParameterScale.formatFocusPosition(0.0) == "∞")
        #expect(ParameterScale.formatFocusPosition(0.5) == "2.0m")
        #expect(ParameterScale.formatFocusPosition(1.0) == "1.0m")
        #expect(ParameterScale.focusDistanceMeters(forLensPosition: 0.0) == nil)

        // Flash mode cycles off → auto → on → off.
        #expect(CameraFlashMode.off.next == .auto)
        #expect(CameraFlashMode.auto.next == .on)
        #expect(CameraFlashMode.on.next == .off)
        #expect(!CameraFlashMode.off.isActive && CameraFlashMode.auto.isActive && CameraFlashMode.on.isActive)

        // Auto-zoom toast keeps the legacy copy and adds the compact Stage 8 title.
        let toast = AutoZoomToast(token: 4, focalLength35mm: 51, lensName: "HC 80")
        #expect(toast.message == "51mm · AUTO ZOOM")
        #expect(toast.hudTitle == "HC 80 · 51mm AUTO")
        #expect(AutoZoomToast(token: 5, focalLength35mm: 93).hudTitle == "93mm · AUTO")

        // Film stock pill labels.
        #expect(FilmStockOption.allCases.map(\.pillLabel) == ["500T · 2383", "250D · 2383", "500T · 3513", "Archival"])

        // Visual shutter rect stays centered in its touch frame.
        let touch = CGRect(x: 100, y: 200, width: 80, height: 80)
        let visual = ViewfinderLayoutMetrics.visualShutterRect(in: touch)
        #expect(visual.width == 72 && visual.height == 72)
        #expect(abs(visual.midX - touch.midX) < 1e-9 && abs(visual.midY - touch.midY) < 1e-9)
    }

    // MARK: - Hugging Face tree parser

    /// Shape of the real `apple/DepthPro2-coreml` recursive tree response (directories + files,
    /// Git LFS metadata on the large weight blob).
    private static let sampleTreeJSON = """
    [
      {"type":"directory","oid":"30cba0390a592b2cd282b77eb4991ccd4c8cab42","size":0,"path":"depthpro2-s_w4.mlpackage/Data"},
      {"type":"directory","oid":"3800bfbf0d4f3c896796eeeb5a9ab1cdbac935ff","size":0,"path":"depthpro2-s_w4.mlpackage/Data/com.apple.CoreML"},
      {"type":"directory","oid":"3e0f55722a1722d7091170be4ca5ce6364cc8017","size":0,"path":"depthpro2-s_w4.mlpackage/Data/com.apple.CoreML/weights"},
      {"type":"file","oid":"66cfe83c3d4b2a830364d7a771213fd1b8ab6173","size":1515717,"path":"depthpro2-s_w4.mlpackage/Data/com.apple.CoreML/model.mlmodel"},
      {"type":"file","oid":"4bd4749798a7fb064bb919a2960c5c216b599a62","size":51437056,"lfs":{"oid":"24b741e5608cbdd99bc2b26d4925c410b2d415637c36b1c0b51050af9c9be1db","size":51437056,"pointerSize":133},"path":"depthpro2-s_w4.mlpackage/Data/com.apple.CoreML/weights/weight.bin"},
      {"type":"file","oid":"27ba0911a129054e9804ae104869034d6817360f","size":617,"path":"depthpro2-s_w4.mlpackage/Manifest.json"}
    ]
    """

    @Test("HuggingFaceTreeParser resolves every package file, byte total and resolve URL without network")
    func huggingFaceTreeParsing() throws {
        #expect(ModelManifest.depthPro2HFRepositoryID == "apple/DepthPro2-coreml")
        #expect(ModelManifest.depthPro2HFTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-s_w4.mlpackage?recursive=true")
        #expect(ModelManifest.depthPro2DefaultDownloadURLString.isEmpty, "no pre-filled mirror URL that could 404")

        let data = Data(Self.sampleTreeJSON.utf8)
        let entries = try HuggingFaceTreeParser.parse(data)
        #expect(entries.count == 6)
        #expect(entries.filter { $0.type == "directory" }.count == 3)
        #expect(entries.filter { $0.type == "file" }.count == 3)

        let files = try HuggingFaceTreeParser.files(
            in: entries,
            under: "depthpro2-s_w4.mlpackage",
            repositoryID: ModelManifest.depthPro2HFRepositoryID,
            revision: "main"
        )
        #expect(files.count == 3)
        #expect(files.map(\.relativePath) == [
            "Data/com.apple.CoreML/model.mlmodel",
            "Data/com.apple.CoreML/weights/weight.bin",
            "Manifest.json"
        ])
        #expect(files.allSatisfy { $0.path.hasPrefix("depthpro2-s_w4.mlpackage/") })
        #expect(HuggingFaceTreeParser.totalBytes(files) == 52_953_390)
        #expect(HuggingFaceTreeParser.containsManifest(files))

        let manifest = try #require(files.first { $0.relativePath == "Manifest.json" })
        #expect(manifest.size == 617)
        #expect(manifest.sha256 == nil, "non-LFS git oid is a SHA-1 blob id, not a SHA-256 digest")
        #expect(manifest.downloadURL.absoluteString == "https://huggingface.co/apple/DepthPro2-coreml/resolve/main/depthpro2-s_w4.mlpackage/Manifest.json")

        let weight = try #require(files.first { $0.relativePath.hasSuffix("weight.bin") })
        #expect(weight.size == 51_437_056)
        #expect(weight.sha256 == "24b741e5608cbdd99bc2b26d4925c410b2d415637c36b1c0b51050af9c9be1db")
        #expect(weight.downloadURL.absoluteString == "https://huggingface.co/apple/DepthPro2-coreml/resolve/main/depthpro2-s_w4.mlpackage/Data/com.apple.CoreML/weights/weight.bin")

        // Percent-encoding and alternate mirror origin (local integration fixtures).
        let encoded = try #require(HuggingFaceTreeParser.resolveURL(
            repositoryID: "apple/DepthPro2-coreml",
            revision: "main",
            path: "depthpro2-s_w4.mlpackage/Data/my file+name.bin"
        ))
        #expect(encoded.absoluteString == "https://huggingface.co/apple/DepthPro2-coreml/resolve/main/depthpro2-s_w4.mlpackage/Data/my%20file+name.bin")

        let local = try #require(HuggingFaceTreeParser.resolveURL(
            repositoryID: "apple/DepthPro2-coreml",
            revision: "main",
            path: "depthpro2-s_w4.mlpackage/Manifest.json",
            baseURL: URL(string: "http://127.0.0.1:8765")
        ))
        #expect(local.absoluteString == "http://127.0.0.1:8765/apple/DepthPro2-coreml/resolve/main/depthpro2-s_w4.mlpackage/Manifest.json")
    }

    @Test("HuggingFaceTreeParser rejects invalid JSON, unsafe paths and empty package listings")
    func huggingFaceTreeValidation() throws {
        #expect(throws: HuggingFaceTreeError.self) {
            _ = try HuggingFaceTreeParser.parse(Data("not json".utf8))
        }
        #expect(throws: HuggingFaceTreeError.self) {
            _ = try HuggingFaceTreeParser.parse(Data())
        }
        #expect(throws: HuggingFaceTreeError.self) {
            _ = try HuggingFaceTreeParser.parse(Data("{\"error\":\"Repository not found\"}".utf8))
        }

        // Path traversal inside the package is rejected before anything touches the file system.
        let traversal = """
        [{"type":"file","size":10,"path":"depthpro2-s_w4.mlpackage/../../evil.bin"}]
        """
        let traversalEntries = try HuggingFaceTreeParser.parse(Data(traversal.utf8))
        #expect(throws: HuggingFaceTreeError.self) {
            _ = try HuggingFaceTreeParser.files(in: traversalEntries, under: "depthpro2-s_w4.mlpackage", repositoryID: "apple/DepthPro2-coreml")
        }

        // Backslash / absolute paths are unsafe.
        #expect(!HuggingFaceTreeParser.isSafeRelativePath("/etc/passwd"))
        #expect(!HuggingFaceTreeParser.isSafeRelativePath("C:/Windows/system32"))
        #expect(!HuggingFaceTreeParser.isSafeRelativePath("a\\b"))
        #expect(!HuggingFaceTreeParser.isSafeRelativePath("a//b"))
        #expect(!HuggingFaceTreeParser.isSafeRelativePath("a/./b"))
        #expect(HuggingFaceTreeParser.isSafeRelativePath("Data/com.apple.CoreML/model.mlmodel"))

        // Entries outside the requested directory are ignored; an empty result throws `.emptyTree`.
        let outside = """
        [{"type":"file","size":12,"path":"other/Manifest.json"}]
        """
        let outsideEntries = try HuggingFaceTreeParser.parse(Data(outside.utf8))
        #expect(throws: HuggingFaceTreeError.self) {
            _ = try HuggingFaceTreeParser.files(in: outsideEntries, under: "depthpro2-s_w4.mlpackage", repositoryID: "apple/DepthPro2-coreml")
        }
        #expect(!HuggingFaceTreeParser.isHexDigest64("abc"))
        #expect(HuggingFaceTreeParser.isHexDigest64(String(repeating: "a", count: 64)))
    }

    @Test("Retired Stage 7 GitHub mirror URL is migrated away while custom mirrors survive")
    func retiredMirrorMigration() {
        #expect(ModelInstallerSettings.default.downloadURLString.isEmpty)
        #expect(ModelInstallerSettings.migratedDownloadURL("https://github.com/sudarshandr2/cineglass-ios/releases/download/depthpro2-s_w4-1.0.0/depthpro2-s_w4.mlpackage.zip").isEmpty)
        #expect(ModelInstallerSettings.migratedDownloadURL("https://mirror.example.org/depthpro2.zip") == "https://mirror.example.org/depthpro2.zip")
        #expect(ModelInstallerSettings.migratedDownloadURL("  https://mirror.example.org/archive.zip  ") == "https://mirror.example.org/archive.zip")
        #expect(ModelInstallerSettings(downloadURLString: "", sha256Hex: "") == .default)
    }

    @MainActor
    @Test("Landscape framed viewfinder is centered, aspect-correct, safe-area clean and clear of the right rail")
    func landscapeViewfinderFrameBounds() {
        let fixtures: [ScreenFixture] = [
            ScreenFixture(
                name: "17 Pro Max landscape L",
                size: CGSize(width: 956, height: 440),
                safeArea: ViewfinderSafeInsets(top: 0, leading: 62, bottom: 21, trailing: 62)
            ),
            ScreenFixture(
                name: "17 Pro Max landscape R",
                size: CGSize(width: 932, height: 430),
                safeArea: ViewfinderSafeInsets(top: 0, leading: 62, bottom: 21, trailing: 62)
            ),
            ScreenFixture(
                name: "compact landscape",
                size: CGSize(width: 667, height: 375),
                safeArea: ViewfinderSafeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
            )
        ]
        let aspects: [Double] = [3.0 / 2.0, 4.0 / 3.0, 16.0 / 9.0, 1.85, 2.39, 1.0]
        for fixture in fixtures {
            for aspect in aspects {
                let layout = ViewfinderLayoutMetrics(
                    screenSize: fixture.size,
                    safeArea: fixture.safeArea,
                    isAccessibilitySize: false,
                    viewfinderAspectRatio: aspect
                )
                let frame = CameraRootView.landscapeViewfinderFrame(layout: layout, screenSize: fixture.size)
                #expect(frame.width > 1 && frame.height > 1, "\(fixture) \(aspect): empty frame")
                #expect(abs(Double(frame.width / frame.height) - aspect) < 0.02, "\(fixture) \(aspect): aspect \(frame.width / frame.height)")
                // Inside the safe-area content region, strictly between top bar and bottom safe inset.
                #expect(frame.minX >= layout.contentRect.minX - 0.5, "\(fixture) \(aspect): minX \(frame.minX)")
                #expect(frame.maxX <= layout.contentRect.maxX + 0.5, "\(fixture) \(aspect): maxX \(frame.maxX)")
                #expect(frame.minY >= layout.topBarRect.maxY, "\(fixture) \(aspect): under top bar")
                #expect(
                    frame.maxY <= fixture.size.height - fixture.safeArea.bottom - ViewfinderLayoutMetrics.bottomInset + 0.5,
                    "\(fixture) \(aspect): under bottom safe inset"
                )
                #expect(frame == layout.viewfinderRect, "\(fixture) \(aspect): static frame matches layout.viewfinderRect")
                // Never under the right vertical control rail (2.39:1 on the Pro Max width was the
                // regression: the frame border/brackets drifted under the rail).
                #expect(!frame.intersects(layout.landscapeRailRect), "\(fixture) \(aspect): frame \(frame) overlaps rail \(layout.landscapeRailRect)")
                // Balanced margins around the available region (content leading edge → rail clearance).
                let regionMaxX = min(layout.contentRect.maxX, layout.landscapeRailRect.minX - ViewfinderLayoutMetrics.viewfinderGap)
                let expectedMidX = (layout.contentRect.minX + regionMaxX) / 2
                #expect(abs(frame.midX - expectedMidX) < 0.5, "\(fixture) \(aspect): midX \(frame.midX) vs \(expectedMidX)")
            }
        }
    }
}
