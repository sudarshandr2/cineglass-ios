import CoreGraphics
import Foundation

/// Pure, resolution-independent geometry for the Stage 9A.1 viewfinder.
///
/// **Portrait — three-zone instrument chassis on Matte Obsidian:**
/// 1. **Top deck** (two compact rows strictly below the safe area / Dynamic Island):
///    Row A — Settings gear, Flash, Film Stock canister pill, Aspect Ratio pill.
///    Row B — Mode menu, dynamic Resolution menu, tiny live Histogram sparkline.
/// 2. **Bordered optical viewfinder window** (`viewfinderRect`) centered between the top deck
///    and bottom deck, clipped to the active aspect ratio with a 20 pt continuous radius and a
///    1 pt `white.opacity(0.16)` precision border.
/// 3. **Bottom instrument deck** (cleanly above the home indicator with 12 pt breathing room):
///    Row 1 — Hardware focal-stop strip + compact Cinema Glass pill.
///    Row 2 — `RAW` badge · unified `ISO | S | EV | WB` capsule · `AF`/`MF` bracket button.
///    Row 3 — Darkroom thumbnail · Optics · 72 pt Crimson Cinema Shutter · Grid/Reset · Film Reel.
///
/// **Landscape** keeps the edge-to-edge preview with the right vertical rail + bottom bar; its
/// floating panel region strictly respects the leading/trailing safe areas so panels never sit
/// underneath the Dynamic Island.
///
/// Stage 9A.2 real-device tuning:
/// * Portrait top chrome = one 46 pt primary row + one 30 pt micro-pill strip with 8 pt gaps
///   (84 pt total, starting exactly 8 pt below `safeArea.top` - the root GeometryReader owns the
///   full screen so the safe area is applied once, never doubled).
/// * 12 pt horizontal side margins; trimmed bottom deck (44 + 38 + 80 + 6/6 spacing = 174 pt) so
///   the optical viewfinder fills the full content width for 4:3 and >= 88% of it for 3:2 on
///   430×932 and larger iPhones.
/// * `toastRect` floats transient notices 16 pt INSIDE the top-centre of the viewfinder window.
struct ViewfinderLayoutMetrics: Sendable, Equatable {
    // MARK: - Shared constants

    /// Horizontal safe padding from the safe-area edge (12 pt margins).
    static let horizontalPadding: CGFloat = 12
    /// 8 pt top breathing room below the status bar / Dynamic Island safe area.
    static let topBarTopInset: CGFloat = 8
    static let bottomInset: CGFloat = 4
    /// At least 12 pt between the portrait bottom deck and the bottom safe area.
    static let portraitBottomBreathing: CGFloat = 12
    /// Portrait Row A height (46 pt circular targets + primary pills).
    static let topBarHeight: CGFloat = 46
    static let topBarHeightAccessibility: CGFloat = 50
    static let topButtonSize: CGFloat = 46
    static let topButtonSizeAccessibility: CGFloat = 46
    static let portraitTopRowSpacing: CGFloat = 8
    /// Portrait Row B ultra-compact micro-pill strip (Mode / Resolution / histogram sparkline).
    static let portraitResolutionRowHeight: CGFloat = 30
    static let portraitResolutionRowHeightAccessibility: CGFloat = 34
    static let portraitDeckButtonSize: CGFloat = 48
    static let portraitDeckButtonSizeAccessibility: CGFloat = 52
    static let portraitCinemaGlassWidth: CGFloat = 76
    static let portraitCinemaGlassWidthAccessibility: CGFloat = 84
    static let viewfinderCornerRadius: CGFloat = 20
    static let viewfinderBorderWidth: CGFloat = 1
    static let viewfinderGap: CGFloat = 8
    /// Inset of the floating status-toast slot inside the top-centre of the viewfinder window.
    static let toastInset: CGFloat = 16
    /// Portrait bottom deck row heights: compact focal row, slim telemetry row, 80 pt shutter row.
    static let portraitFocalRowHeight: CGFloat = 44
    static let portraitExposureRowHeight: CGFloat = 38
    static let portraitActionRowHeight: CGFloat = 80
    static let shutterVisualDiameter: CGFloat = 72
    static let shutterTouchSize: CGFloat = 80
    static let shutterTouchSizeAccessibility: CGFloat = 84
    static let landscapeBottomBarHeight: CGFloat = 44
    static let landscapeBottomBarHeightAccessibility: CGFloat = 48
    static let landscapeButtonSize: CGFloat = 44
    static let landscapeRailWidth: CGFloat = 80
    static let rowSpacing: CGFloat = 6
    static let topPortraitSpacing: CGFloat = 6
    static let topLandscapeSpacing: CGFloat = 8
    static let railMaxSpacing: CGFloat = 8
    static let minimumFilmStockWidth: CGFloat = 88
    static let compactHistogramWidth: CGFloat = 34
    static let mediumHistogramWidth: CGFloat = 46
    static let fullHistogramWidth: CGFloat = 58
    static let landscapeHistogramWidth: CGFloat = 64
    static let landscapeFocalMinimumWidth: CGFloat = 276
    static let landscapeFocalMaximumWidth: CGFloat = 300
    static let landscapeAspectWidth: CGFloat = 164
    static let portraitAspectWidth: CGFloat = 84
    static let landscapeFormatPickerWidth: CGFloat = 96
    static let landscapeFormatPickerWidthAccessibility: CGFloat = 116
    static let sidePillWidth: CGFloat = 54
    static let sidePillWidthAccessibility: CGFloat = 56
    static let panelGap: CGFloat = 8
    static let maximumLandscapePanelWidth: CGFloat = 420
    /// Floating A/M manual overlay height (anchored above the bottom deck; never moves the frame).
    /// Fits the 44 pt header + five 44 pt precision rows + padding; shorter landscape regions
    /// clamp the rect and the overlay scrolls vertically.
    static let manualOverlayHeight: CGFloat = 292
    static let manualOverlayHeightAccessibility: CGFloat = 312
    /// Compact film-canister swipe strip heights (Portrait under top deck / Landscape above bar).
    static let filmStripHeight: CGFloat = 96
    static let filmStripHeightLandscape: CGFloat = 92

    // MARK: - Inputs

    let screenSize: CGSize
    let safeArea: ViewfinderSafeInsets
    let isAccessibilitySize: Bool
    let orientation: ViewfinderOrientation
    /// Active optical viewfinder aspect ratio (landscape `width:height`, e.g. `3:2`).
    let viewfinderAspectRatio: Double

    // MARK: - Content region

    /// Safe-area rectangle after the strict `16 pt` horizontal padding. Every control lives here.
    let contentRect: CGRect

    // MARK: - Shared top deck (Portrait: two rows · Landscape: one row)

    /// Union of the portrait Row A + Row B top deck, or the single landscape top bar.
    let topBarRect: CGRect
    let settingsButton: CGRect
    let flashButton: CGRect
    /// Tiny live histogram sparkline (Row B in Portrait, inline in Landscape).
    let histogramPill: CGRect
    let filmStockPill: CGRect
    let aspectPill: CGRect
    /// Slice 9D consolidated Format + Resolution picker pill (Portrait Row B / Landscape top bar).
    let formatPickerPill: CGRect

    // MARK: - Zone 2: bordered optical viewfinder window (Portrait)

    /// Dedicated centered optical frame; clipped to `viewfinderAspectRatio`, strictly between the
    /// top deck and bottom deck. In Landscape this is the full-bleed preview rect.
    let viewfinderRect: CGRect

    // MARK: - Zone 3: Portrait bottom thumb-zone deck

    let portraitDeckRect: CGRect
    /// Hardware physical focal-stop strip (`13 · 24 · 28 · 35 · 48 · 100 · 200`), scrollable.
    let focalCapsule: CGRect
    /// Compact glass Cinema Glass virtual-lens pill (`Q 28` / `HC 80`) opening Lens & Aperture.
    let cinemaGlassPill: CGRect
    /// Slice 9D floating `A/M` manual overlay toggle (replaced the RAW toggle badge).
    let manualModeButton: CGRect
    let telemetryCapsule: CGRect
    let focusModeButton: CGRect
    let thumbnailButton: CGRect
    let opticsButton: CGRect
    let shutterButton: CGRect
    let gridButton: CGRect
    let reelButton: CGRect

    // MARK: - Landscape right vertical rail

    let landscapeRailRect: CGRect
    let railReelButton: CGRect
    let railISOPill: CGRect
    let railWBPill: CGRect
    let railShutterButton: CGRect
    let railLensButton: CGRect

    // MARK: - Landscape bottom bar

    let landscapeBottomBarRect: CGRect
    let landscapeThumbnailButton: CGRect
    let landscapeManualModeButton: CGRect
    let landscapeTelemetryCapsule: CGRect
    let landscapeFocalCapsule: CGRect
    let landscapeFocusModeButton: CGRect

    // MARK: - Init

    init(
        screenSize: CGSize,
        safeArea: ViewfinderSafeInsets = .zero,
        isAccessibilitySize: Bool = false,
        viewfinderAspectRatio: Double = 3.0 / 2.0
    ) {
        let width = screenSize.width.isFinite ? max(screenSize.width, 0) : 0
        let height = screenSize.height.isFinite ? max(screenSize.height, 0) : 0
        let clampedSafe = safeArea.clamped(for: CGSize(width: width, height: height))
        let isLandscape = width > height
        let left = clampedSafe.leading + Self.horizontalPadding
        let right = max(width - clampedSafe.trailing - Self.horizontalPadding, left)
        let contentWidth = max(right - left, 0)
        let contentHeight = max(height - clampedSafe.top - clampedSafe.bottom, 0)
        let topY = clampedSafe.top + Self.topBarTopInset
        let topButton: CGFloat = isAccessibilitySize ? Self.topButtonSizeAccessibility : Self.topButtonSize
        let resolvedRatio: Double = {
            if viewfinderAspectRatio.isFinite, viewfinderAspectRatio > 0.1, viewfinderAspectRatio < 10.0 {
                return viewfinderAspectRatio
            }
            return 3.0 / 2.0
        }()

        var settings = CGRect.zero
        var flash = CGRect.zero
        var histogram = CGRect.zero
        var filmStock = CGRect.zero
        var aspect = CGRect.zero
        var formatPicker = CGRect.zero
        var topBar = CGRect.zero
        var viewfinder = CGRect(x: 0, y: 0, width: width, height: height)

        if isLandscape {
            // MARK: Landscape top bar (single row)
            let topHeight: CGFloat = isAccessibilitySize ? Self.topBarHeightAccessibility : Self.topBarHeight
            let spacing = Self.topLandscapeSpacing
            let histogramWidth: CGFloat = isAccessibilitySize ? 0 : Self.landscapeHistogramWidth
            let formatWidth = min(
                isAccessibilitySize ? Self.landscapeFormatPickerWidthAccessibility : Self.landscapeFormatPickerWidth,
                max(contentWidth * 0.22, 64)
            )
            let leftClusterWidth = topButton * 2 + spacing * 2 + formatWidth
                + (histogramWidth > 0 ? histogramWidth + spacing : 0)
            let preferredAspect: CGFloat = isAccessibilitySize ? 112 : Self.landscapeAspectWidth
            let maximumAspect = max(64, contentWidth - leftClusterWidth - spacing * 2 - 110)
            let aspectWidth = min(preferredAspect, maximumAspect)
            let aspectMinX = right - aspectWidth
            let available = max(aspectMinX - leftClusterWidth - left - spacing * 2, 0)
            let stockWidth = min(352, available)
            let stockX = left + leftClusterWidth + spacing + (available - stockWidth) / 2

            settings = CGRect(x: left, y: topY, width: topButton, height: topHeight)
            flash = CGRect(x: left + topButton + spacing, y: topY, width: topButton, height: topHeight)
            formatPicker = CGRect(x: flash.maxX + spacing, y: topY, width: formatWidth, height: topHeight)
            if histogramWidth > 0 {
                histogram = CGRect(
                    x: formatPicker.maxX + spacing,
                    y: topY,
                    width: histogramWidth,
                    height: topHeight
                )
            }
            filmStock = CGRect(x: stockX, y: topY, width: stockWidth, height: topHeight)
            aspect = CGRect(x: aspectMinX, y: topY, width: aspectWidth, height: topHeight)
            topBar = CGRect(x: left, y: topY, width: contentWidth, height: topHeight)
        } else {
            // MARK: Portrait Row A — Settings gear · Flash · Film Stock · Aspect Ratio
            let rowAHeight: CGFloat = isAccessibilitySize ? Self.topBarHeightAccessibility : Self.topBarHeight
            let spacing = Self.topPortraitSpacing
            settings = CGRect(x: left, y: topY, width: topButton, height: rowAHeight)
            flash = CGRect(x: settings.maxX + spacing, y: topY, width: topButton, height: rowAHeight)
            let portraitAspectWidth: CGFloat = isAccessibilitySize ? 72 : Self.portraitAspectWidth
            let resolvedAspectWidth = min(portraitAspectWidth, max(contentWidth - topButton * 2 - spacing * 2, 0))
            aspect = CGRect(x: max(right - resolvedAspectWidth, flash.maxX + spacing), y: topY, width: resolvedAspectWidth, height: rowAHeight)
            let filmX = flash.maxX + spacing
            filmStock = CGRect(
                x: filmX,
                y: topY,
                width: max(aspect.minX - spacing - filmX, 0),
                height: rowAHeight
            )

            // MARK: Portrait Row B — consolidated Format + Resolution picker · live histogram
            let rowBY = topY + rowAHeight + Self.portraitTopRowSpacing
            let rowBHeight: CGFloat = isAccessibilitySize
                ? Self.portraitResolutionRowHeightAccessibility
                : Self.portraitResolutionRowHeight
            var histogramWidth: CGFloat = 0
            if !isAccessibilitySize {
                if contentWidth < 350 {
                    histogramWidth = 36
                } else if contentWidth < 400 {
                    histogramWidth = 44
                } else {
                    histogramWidth = 52
                }
            }
            let rowBSpacing: CGFloat = 6
            let pickerWidth = max(contentWidth - (histogramWidth > 0 ? histogramWidth + rowBSpacing : 0), 0)
            formatPicker = CGRect(x: left, y: rowBY, width: pickerWidth, height: rowBHeight)
            if histogramWidth > 0 {
                let remaining = max(right - formatPicker.maxX - rowBSpacing, 0)
                let resolvedHistogram = min(histogramWidth, remaining)
                if resolvedHistogram > 0 {
                    histogram = CGRect(
                        x: formatPicker.maxX + rowBSpacing,
                        y: rowBY,
                        width: resolvedHistogram,
                        height: rowBHeight
                    )
                }
            }
            topBar = CGRect(
                x: left,
                y: topY,
                width: contentWidth,
                height: rowAHeight + Self.portraitTopRowSpacing + rowBHeight
            )
        }

        // MARK: - Zone 3: Portrait bottom deck (computed first so the viewfinder can center)

        var pDeck = CGRect.zero
        var focal = CGRect.zero
        var cinemaGlass = CGRect.zero
        var manualMode = CGRect.zero
        var telemetry = CGRect.zero
        var focusMode = CGRect.zero
        var thumb = CGRect.zero
        var optics = CGRect.zero
        var shutter = CGRect.zero
        var grid = CGRect.zero
        var reel = CGRect.zero

        if !isLandscape {
            let deckBottom = height - clampedSafe.bottom - Self.portraitBottomBreathing
            let focalHeight: CGFloat = isAccessibilitySize ? 48 : Self.portraitFocalRowHeight
            let exposureHeight: CGFloat = isAccessibilitySize ? 42 : Self.portraitExposureRowHeight
            let actionHeight: CGFloat = isAccessibilitySize ? 84 : Self.portraitActionRowHeight
            let totalHeight = focalHeight + Self.rowSpacing + exposureHeight + Self.rowSpacing + actionHeight
            let deckTop = max(deckBottom - totalHeight, 0)
            pDeck = CGRect(x: left, y: deckTop, width: contentWidth, height: totalHeight)

            // Row 1: hardware focal stops + compact Cinema Glass pill
            let cinemaWidth = min(
                isAccessibilitySize ? Self.portraitCinemaGlassWidthAccessibility : Self.portraitCinemaGlassWidth,
                contentWidth
            )
            cinemaGlass = CGRect(x: right - cinemaWidth, y: deckTop, width: cinemaWidth, height: focalHeight)
            focal = CGRect(
                x: left,
                y: deckTop,
                width: max(cinemaGlass.minX - Self.rowSpacing - left, 0),
                height: focalHeight
            )

            // Row 2: floating A/M manual toggle | unified telemetry | AF/MF bracket
            let row2Y = deckTop + focalHeight + Self.rowSpacing
            let sideWidth = min(isAccessibilitySize ? Self.sidePillWidthAccessibility : Self.sidePillWidth, contentWidth)
            manualMode = CGRect(x: left, y: row2Y, width: sideWidth, height: exposureHeight)
            telemetry = CGRect(
                x: manualMode.maxX + Self.rowSpacing,
                y: row2Y,
                width: max(contentWidth - (sideWidth + Self.rowSpacing) * 2, 0),
                height: exposureHeight
            )
            focusMode = CGRect(x: right - sideWidth, y: row2Y, width: sideWidth, height: exposureHeight)

            // Row 3: thumbnail · optics · 72 pt crimson shutter · grid/reset · film reel
            let row3Y = row2Y + exposureHeight + Self.rowSpacing
            let deckButton: CGFloat = isAccessibilitySize ? Self.portraitDeckButtonSizeAccessibility : Self.portraitDeckButtonSize
            let shutterTouch: CGFloat = isAccessibilitySize ? Self.shutterTouchSizeAccessibility : Self.shutterTouchSize
            let buttonY = row3Y + (actionHeight - deckButton) / 2
            shutter = CGRect(
                x: left + contentWidth / 2 - shutterTouch / 2,
                y: row3Y + (actionHeight - shutterTouch) / 2,
                width: shutterTouch,
                height: shutterTouch
            )
            thumb = CGRect(x: left, y: buttonY, width: deckButton, height: deckButton)
            reel = CGRect(x: right - deckButton, y: buttonY, width: deckButton, height: deckButton)
            let leftGap = max(shutter.minX - thumb.maxX - deckButton, 0)
            optics = CGRect(x: thumb.maxX + leftGap / 2, y: buttonY, width: deckButton, height: deckButton)
            let rightGap = max(reel.minX - shutter.maxX - deckButton, 0)
            grid = CGRect(x: shutter.maxX + rightGap / 2, y: buttonY, width: deckButton, height: deckButton)

            // Zone 2: bordered optical viewfinder window centered between the decks
            let regionTop = topBar.maxY + Self.viewfinderGap
            let regionBottom = max(pDeck.minY - Self.viewfinderGap, regionTop)
            let region = CGRect(
                x: left,
                y: regionTop,
                width: contentWidth,
                height: max(regionBottom - regionTop, 0)
            )
            let fit = FrameGuideGeometry.frameRect(in: region.size, aspectRatio: resolvedRatio)
            viewfinder = CGRect(
                x: region.minX + fit.minX,
                y: region.minY + fit.minY,
                width: fit.width,
                height: fit.height
            )
        }

        // MARK: Landscape right rail + bottom bar

        var rail = CGRect.zero
        var rReel = CGRect.zero
        var rISO = CGRect.zero
        var rWB = CGRect.zero
        var rShutter = CGRect.zero
        var rLens = CGRect.zero
        var bottomBar = CGRect.zero
        var lThumb = CGRect.zero
        var lManualMode = CGRect.zero
        var lTelemetry = CGRect.zero
        var lFocal = CGRect.zero
        var lFocus = CGRect.zero

        if isLandscape {
            let bottomHeight: CGFloat = isAccessibilitySize
                ? Self.landscapeBottomBarHeightAccessibility
                : Self.landscapeBottomBarHeight
            let bottomY = height - clampedSafe.bottom - Self.bottomInset - bottomHeight
            let button: CGFloat = Self.landscapeButtonSize
            let spacing = Self.rowSpacing
            let modeWidth: CGFloat = 54
            let focusWidth: CGFloat = 54
            let focalWidth = Self.landscapeFocalWidth(
                for: contentWidth,
                buttonSize: button,
                rawWidth: modeWidth,
                focusWidth: focusWidth,
                spacing: spacing
            )
            let telemetryWidth = max(contentWidth - button - modeWidth - focusWidth - focalWidth - spacing * 4, 0)
            bottomBar = CGRect(x: left, y: bottomY, width: contentWidth, height: bottomHeight)
            lThumb = CGRect(x: left, y: bottomY, width: button, height: bottomHeight)
            lManualMode = CGRect(x: lThumb.maxX + spacing, y: bottomY, width: modeWidth, height: bottomHeight)
            lTelemetry = CGRect(x: lManualMode.maxX + spacing, y: bottomY, width: telemetryWidth, height: bottomHeight)
            lFocal = CGRect(x: lTelemetry.maxX + spacing, y: bottomY, width: focalWidth, height: bottomHeight)
            lFocus = CGRect(x: right - focusWidth, y: bottomY, width: focusWidth, height: bottomHeight)

            let railWidth = min(Self.landscapeRailWidth, contentWidth)
            let railX = max(right - railWidth, left)
            let topHeight: CGFloat = isAccessibilitySize ? Self.topBarHeightAccessibility : Self.topBarHeight
            let railTop = topY + topHeight + 4
            let railBottom = bottomY - 4
            let railHeight = max(railBottom - railTop, 0)
            rail = CGRect(x: railX, y: railTop, width: railWidth, height: railHeight)
            let centerX = railX + railWidth / 2
            // Shrink the rail shutter only as far as needed (never below 72 pt) so all five
            // rail controls always fit inside the rail column without overlapping.
            let availableForShutter = railHeight - button * 4
            let shutterTouch: CGFloat = min(Self.shutterTouchSize, max(72, availableForShutter))
            let itemHeights = button * 4 + shutterTouch
            let railSpacing: CGFloat = railHeight >= itemHeights
                ? min(Self.railMaxSpacing, (railHeight - itemHeights) / 4)
                : 0
            let stackHeight = itemHeights + railSpacing * 4
            var y = railTop + max((railHeight - stackHeight) / 2, 0)
            rReel = CGRect(x: centerX - button / 2, y: y, width: button, height: button)
            y += button + railSpacing
            rISO = CGRect(x: centerX - button / 2, y: y, width: button, height: button)
            y += button + railSpacing
            rWB = CGRect(x: centerX - button / 2, y: y, width: button, height: button)
            y += button + railSpacing
            rShutter = CGRect(x: centerX - shutterTouch / 2, y: y, width: shutterTouch, height: shutterTouch)
            y += shutterTouch + railSpacing
            rLens = CGRect(x: centerX - button / 2, y: y, width: button, height: button)
        }

        self.screenSize = CGSize(width: width, height: height)
        self.safeArea = clampedSafe
        self.isAccessibilitySize = isAccessibilitySize
        self.orientation = isLandscape ? .landscape : .portrait
        self.viewfinderAspectRatio = resolvedRatio
        self.contentRect = CGRect(x: left, y: clampedSafe.top, width: contentWidth, height: contentHeight)
        self.topBarRect = topBar
        self.settingsButton = settings
        self.flashButton = flash
        self.histogramPill = histogram
        self.filmStockPill = filmStock
        self.aspectPill = aspect
        self.formatPickerPill = formatPicker
        self.viewfinderRect = viewfinder
        self.portraitDeckRect = pDeck
        self.focalCapsule = focal
        self.cinemaGlassPill = cinemaGlass
        self.manualModeButton = manualMode
        self.telemetryCapsule = telemetry
        self.focusModeButton = focusMode
        self.thumbnailButton = thumb
        self.opticsButton = optics
        self.shutterButton = shutter
        self.gridButton = grid
        self.reelButton = reel
        self.landscapeRailRect = rail
        self.railReelButton = rReel
        self.railISOPill = rISO
        self.railWBPill = rWB
        self.railShutterButton = rShutter
        self.railLensButton = rLens
        self.landscapeBottomBarRect = bottomBar
        self.landscapeThumbnailButton = lThumb
        self.landscapeManualModeButton = lManualMode
        self.landscapeTelemetryCapsule = lTelemetry
        self.landscapeFocalCapsule = lFocal
        self.landscapeFocusModeButton = lFocus
    }

    // MARK: - Derived helpers

    var isPortrait: Bool { orientation == .portrait }

    /// Every non-empty element frame keyed by identifier (used by the layout bounds tests and the HUD).
    var elementFrames: [ViewfinderElementID: CGRect] {
        var frames: [ViewfinderElementID: CGRect] = [
            .topBar: topBarRect,
            .settingsButton: settingsButton,
            .flashButton: flashButton,
            .filmStockPill: filmStockPill,
            .aspectPill: aspectPill
        ]
        if histogramPill.width > 0 {
            frames[.histogramPill] = histogramPill
        }
        if formatPickerPill.width > 0 {
            frames[.formatPickerPill] = formatPickerPill
        }
        if orientation == .portrait {
            if viewfinderRect.width > 0, viewfinderRect.height > 0 {
                frames[.viewfinderWindow] = viewfinderRect
            }
            frames[.portraitDeck] = portraitDeckRect
            frames[.focalCapsule] = focalCapsule
            frames[.cinemaGlassPill] = cinemaGlassPill
            frames[.manualModeButton] = manualModeButton
            frames[.telemetryCapsule] = telemetryCapsule
            frames[.focusModeButton] = focusModeButton
            frames[.thumbnailButton] = thumbnailButton
            frames[.opticsButton] = opticsButton
            frames[.shutterButton] = shutterButton
            frames[.gridButton] = gridButton
            frames[.reelButton] = reelButton
        } else {
            frames[.landscapeRail] = landscapeRailRect
            frames[.railReelButton] = railReelButton
            frames[.railISOPill] = railISOPill
            frames[.railWBPill] = railWBPill
            frames[.railShutterButton] = railShutterButton
            frames[.railLensButton] = railLensButton
            frames[.landscapeBottomBar] = landscapeBottomBarRect
            frames[.landscapeThumbnailButton] = landscapeThumbnailButton
            frames[.landscapeManualModeButton] = landscapeManualModeButton
            frames[.landscapeTelemetryCapsule] = landscapeTelemetryCapsule
            frames[.landscapeFocalCapsule] = landscapeFocalCapsule
            frames[.landscapeFocusModeButton] = landscapeFocusModeButton
        }
        return frames
    }

    /// Bounded region between the top deck and bottom deck where floating glass panels open.
    /// Strictly inside the safe-area horizontal content bounds on both orientations.
    var panelRegion: CGRect {
        let top = topBarRect.maxY + Self.panelGap
        if orientation == .portrait {
            let bottom = portraitDeckRect.minY - Self.panelGap
            return CGRect(
                x: contentRect.minX,
                y: top,
                width: contentRect.width,
                height: max(bottom - top, 0)
            )
        }
        let bottom = landscapeBottomBarRect.minY - Self.panelGap
        let availableWidth = max(landscapeRailRect.minX - Self.panelGap - contentRect.minX, 0)
        return CGRect(
            x: contentRect.minX,
            y: top,
            width: min(availableWidth, Self.maximumLandscapePanelWidth),
            height: max(bottom - top, 0)
        )
    }

    /// Compact horizontal film-canister swipe strip (Stage 9B-Fix-1C), docked cleanly so the
    /// live viewfinder stays visible and unobstructed while swiping/previewing stocks.
    /// Portrait docks directly under the top deck; Landscape docks rail-cleared just above the
    /// bottom bar so it never sits under the right rail or Dynamic Island.
    var filmStripRect: CGRect {
        let gap = Self.panelGap
        if orientation == .portrait {
            let top = topBarRect.maxY + gap
            let available = max(portraitDeckRect.minY - gap - top, 0)
            let height = min(Self.filmStripHeight, available)
            return CGRect(x: contentRect.minX, y: top, width: contentRect.width, height: max(height, 0))
        }
        let railClearance = landscapeRailRect.width > 0 ? landscapeRailRect.minX - gap : contentRect.maxX
        let stripWidth = min(max(min(contentRect.maxX, railClearance) - contentRect.minX, 0), Self.maximumLandscapePanelWidth)
        let preferredTop = max(topBarRect.maxY + gap, landscapeBottomBarRect.minY - gap - Self.filmStripHeightLandscape)
        let maxHeight = max(landscapeBottomBarRect.minY - gap - preferredTop, 0)
        return CGRect(
            x: contentRect.minX,
            y: preferredTop,
            width: stripWidth,
            height: min(Self.filmStripHeightLandscape, maxHeight)
        )
    }

    /// Slice 9D floating A/M manual overlay: a compact glass card anchored at the bottom of
    /// `panelRegion` directly above the shutter deck / landscape bottom bar. It never changes the
    /// top deck, bottom deck or `viewfinderRect` (so the `FramingGeometry` preview frame stays
    /// pixel-stable when the overlay expands or collapses).
    var manualOverlayRect: CGRect {
        let region = panelRegion
        let preferred = isAccessibilitySize ? Self.manualOverlayHeightAccessibility : Self.manualOverlayHeight
        let height = min(preferred, max(region.height, 0))
        return CGRect(
            x: region.minX,
            y: region.maxY - height,
            width: region.width,
            height: height
        )
    }

    /// Screen-space origin + width of the transient status-toast stack. Portrait floats it
    /// 16 pt INSIDE the top-centre of the optical viewfinder window so warnings never straddle
    /// the viewfinder border or slice through the top corner brackets. Landscape keeps it just
    /// below the single top bar inside the content region.
    var toastRect: CGRect {
        if orientation == .portrait, viewfinderRect.width > 64, viewfinderRect.height > 64 {
            return CGRect(
                x: viewfinderRect.minX + Self.toastInset,
                y: viewfinderRect.minY + Self.toastInset,
                width: max(viewfinderRect.width - Self.toastInset * 2, 0),
                height: 0
            )
        }
        return CGRect(
            x: contentRect.minX,
            y: topBarRect.maxY + Self.panelGap,
            width: contentRect.width,
            height: 0
        )
    }

    /// The frame of the 72 pt visual shutter circle centered inside its 80 pt touch target.
    static func visualShutterRect(in touchRect: CGRect, diameter: CGFloat = shutterVisualDiameter) -> CGRect {
        let size = min(diameter, min(touchRect.width, touchRect.height))
        return CGRect(
            x: touchRect.midX - size / 2,
            y: touchRect.midY - size / 2,
            width: size,
            height: size
        )
    }

    /// Width reserved for the six-stop focal capsule in the Landscape bottom bar.
    static func landscapeFocalWidth(
        for contentWidth: CGFloat,
        buttonSize: CGFloat = landscapeButtonSize,
        rawWidth: CGFloat = 54,
        focusWidth: CGFloat = 54,
        spacing: CGFloat = rowSpacing
    ) -> CGFloat {
        let fixed = buttonSize + rawWidth + focusWidth + spacing * 4
        let telemetryReserve: CGFloat = 110
        let upper = max(landscapeFocalMinimumWidth, contentWidth - fixed - telemetryReserve)
        let preferred = min(landscapeFocalMaximumWidth, max(landscapeFocalMinimumWidth, (contentWidth * 0.36).rounded()))
        return min(preferred, upper, max(contentWidth, 0))
    }
}
