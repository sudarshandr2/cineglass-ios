import CoreGraphics
import Foundation

/// Pure, resolution-independent geometry for the Stage 8 floating refractive-glass viewfinder.
///
/// Every control frame is resolved up front in full-screen coordinates (origin top-leading,
/// including safe-area insets) so no child view can push another past the `16 pt` horizontal
/// padding — at Portrait `375 / 393 / 430` or Landscape `852 / 932`. The HUD views place each
/// control with `.frame(width:height:)` + `.position(...)` from these exact rects.
struct ViewfinderLayoutMetrics: Sendable, Equatable {
    // MARK: - Shared constants

    /// Strict horizontal safe padding from the safe-area edge on every screen.
    static let horizontalPadding: CGFloat = 16
    static let topBarTopInset: CGFloat = 4
    static let bottomInset: CGFloat = 4
    static let topBarHeight: CGFloat = 44
    static let topBarHeightAccessibility: CGFloat = 50
    static let topButtonSize: CGFloat = 44
    static let topButtonSizeAccessibility: CGFloat = 46
    static let portraitDeckButtonSize: CGFloat = 48
    static let portraitDeckButtonSizeAccessibility: CGFloat = 52
    static let shutterVisualDiameter: CGFloat = 72
    static let shutterTouchSize: CGFloat = 80
    static let shutterTouchSizeAccessibility: CGFloat = 84
    static let landscapeBottomBarHeight: CGFloat = 44
    static let landscapeBottomBarHeightAccessibility: CGFloat = 48
    static let landscapeButtonSize: CGFloat = 44
    static let landscapeRailWidth: CGFloat = 80
    static let rowSpacing: CGFloat = 8
    static let topPortraitSpacing: CGFloat = 6
    static let topLandscapeSpacing: CGFloat = 8
    static let railMaxSpacing: CGFloat = 8
    static let minimumTouchTarget: CGFloat = 44
    static let minimumFilmStockWidth: CGFloat = 96
    static let compactHistogramWidth: CGFloat = 34
    static let mediumHistogramWidth: CGFloat = 46
    static let fullHistogramWidth: CGFloat = 58
    static let landscapeHistogramWidth: CGFloat = 64
    static let landscapeFocalMinimumWidth: CGFloat = 276
    static let landscapeFocalMaximumWidth: CGFloat = 300
    static let landscapeAspectWidth: CGFloat = 164
    static let portraitAspectWidth: CGFloat = 88
    static let sidePillWidth: CGFloat = 54
    static let sidePillWidthAccessibility: CGFloat = 56
    static let panelGap: CGFloat = 8
    static let maximumLandscapePanelWidth: CGFloat = 420

    // MARK: - Inputs

    let screenSize: CGSize
    let safeArea: ViewfinderSafeInsets
    let isAccessibilitySize: Bool
    let orientation: ViewfinderOrientation

    // MARK: - Content region

    /// Safe-area rectangle after the strict `16 pt` horizontal padding. Every control lives here.
    let contentRect: CGRect

    // MARK: - Shared top bar (one clean row below the safe area)

    let topBarRect: CGRect
    let settingsButton: CGRect
    let flashButton: CGRect
    /// `.zero` when the histogram gently collapses (narrow AX sizes).
    let histogramPill: CGRect
    let filmStockPill: CGRect
    let aspectPill: CGRect

    // MARK: - Portrait bottom thumb-zone deck

    let portraitDeckRect: CGRect
    let focalCapsule: CGRect
    let rawBadge: CGRect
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
    let landscapeRawBadge: CGRect
    let landscapeTelemetryCapsule: CGRect
    let landscapeFocalCapsule: CGRect
    let landscapeFocusModeButton: CGRect

    // MARK: - Init

    init(
        screenSize: CGSize,
        safeArea: ViewfinderSafeInsets = .zero,
        isAccessibilitySize: Bool = false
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
        let topHeight: CGFloat = isAccessibilitySize ? Self.topBarHeightAccessibility : Self.topBarHeight
        let topButton: CGFloat = isAccessibilitySize ? Self.topButtonSizeAccessibility : Self.topButtonSize

        var settings = CGRect.zero
        var flash = CGRect.zero
        var histogram = CGRect.zero
        var filmStock = CGRect.zero
        var aspect = CGRect.zero

        if isLandscape {
            let spacing = Self.topLandscapeSpacing
            let histogramWidth: CGFloat = isAccessibilitySize ? 0 : Self.landscapeHistogramWidth
            let leftClusterWidth = topButton * 2 + spacing + (histogramWidth > 0 ? histogramWidth + spacing : 0)
            let preferredAspect: CGFloat = isAccessibilitySize ? 112 : Self.landscapeAspectWidth
            let maximumAspect = max(64, contentWidth - leftClusterWidth - spacing * 2 - 120)
            let aspectWidth = min(preferredAspect, maximumAspect)
            let aspectMinX = right - aspectWidth
            let available = max(aspectMinX - leftClusterWidth - left - spacing * 2, 0)
            let stockWidth = min(352, available)
            let stockX = left + leftClusterWidth + spacing + (available - stockWidth) / 2

            settings = CGRect(x: left, y: topY, width: topButton, height: topHeight)
            flash = CGRect(x: left + topButton + spacing, y: topY, width: topButton, height: topHeight)
            if histogramWidth > 0 {
                histogram = CGRect(
                    x: flash.maxX + spacing,
                    y: topY,
                    width: histogramWidth,
                    height: topHeight
                )
            }
            filmStock = CGRect(x: stockX, y: topY, width: stockWidth, height: topHeight)
            aspect = CGRect(x: aspectMinX, y: topY, width: aspectWidth, height: topHeight)
        } else {
            let spacing = Self.topPortraitSpacing
            var histogramWidth: CGFloat = 0
            if !isAccessibilitySize {
                if contentWidth < 350 {
                    histogramWidth = Self.compactHistogramWidth
                } else if contentWidth < 380 {
                    histogramWidth = Self.mediumHistogramWidth
                } else {
                    histogramWidth = Self.fullHistogramWidth
                }
            }
            var aspectWidth: CGFloat = isAccessibilitySize ? 72 : (contentWidth < 350 ? 78 : (contentWidth < 380 ? 84 : Self.portraitAspectWidth))
            var gaps = histogramWidth > 0 ? 4 : 3
            var stockWidth = contentWidth - topButton * 2 - histogramWidth - aspectWidth - CGFloat(gaps) * spacing
            if stockWidth < Self.minimumFilmStockWidth {
                histogramWidth = 0
                gaps = 3
                stockWidth = contentWidth - topButton * 2 - aspectWidth - CGFloat(gaps) * spacing
            }
            if stockWidth < Self.minimumFilmStockWidth {
                aspectWidth = max(56, aspectWidth - (Self.minimumFilmStockWidth - stockWidth))
                stockWidth = contentWidth - topButton * 2 - aspectWidth - CGFloat(gaps) * spacing
            }
            aspectWidth = min(max(aspectWidth, 0), max(contentWidth - topButton * 2, 0))

            settings = CGRect(x: left, y: topY, width: topButton, height: topHeight)
            flash = CGRect(x: settings.maxX + spacing, y: topY, width: topButton, height: topHeight)
            var cursor = flash.maxX + spacing
            if histogramWidth > 0 {
                histogram = CGRect(x: cursor, y: topY, width: histogramWidth, height: topHeight)
                cursor = histogram.maxX + spacing
            }
            let aspectMinX = max(right - aspectWidth, cursor)
            let resolvedAspectWidth = min(aspectWidth, max(right - aspectMinX, 0))
            aspect = CGRect(x: aspectMinX, y: topY, width: resolvedAspectWidth, height: topHeight)
            filmStock = CGRect(
                x: cursor,
                y: topY,
                width: max(aspect.minX - spacing - cursor, 0),
                height: topHeight
            )
        }
        let topBar = CGRect(x: left, y: topY, width: contentWidth, height: topHeight)

        // MARK: Portrait bottom deck
        var pDeck = CGRect.zero
        var focal = CGRect.zero
        var raw = CGRect.zero
        var telemetry = CGRect.zero
        var focusMode = CGRect.zero
        var thumb = CGRect.zero
        var optics = CGRect.zero
        var shutter = CGRect.zero
        var grid = CGRect.zero
        var reel = CGRect.zero

        if !isLandscape {
            let deckBottom = height - clampedSafe.bottom - Self.bottomInset
            let focalHeight: CGFloat = isAccessibilitySize ? 52 : 48
            let telemetryHeight: CGFloat = isAccessibilitySize ? 52 : 46
            let actionHeight: CGFloat = isAccessibilitySize ? 84 : 80
            let totalHeight = focalHeight + Self.rowSpacing + telemetryHeight + Self.rowSpacing + actionHeight
            let deckTop = max(deckBottom - totalHeight, 0)
            pDeck = CGRect(x: left, y: deckTop, width: contentWidth, height: totalHeight)
            focal = CGRect(x: left, y: deckTop, width: contentWidth, height: focalHeight)

            let row2Y = deckTop + focalHeight + Self.rowSpacing
            let sideWidth = min(isAccessibilitySize ? Self.sidePillWidthAccessibility : Self.sidePillWidth, contentWidth)
            raw = CGRect(x: left, y: row2Y, width: sideWidth, height: telemetryHeight)
            telemetry = CGRect(
                x: raw.maxX + Self.rowSpacing,
                y: row2Y,
                width: max(contentWidth - (sideWidth + Self.rowSpacing) * 2, 0),
                height: telemetryHeight
            )
            focusMode = CGRect(x: right - sideWidth, y: row2Y, width: sideWidth, height: telemetryHeight)

            let row3Y = row2Y + telemetryHeight + Self.rowSpacing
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
        var lRaw = CGRect.zero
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
            let rawWidth: CGFloat = 54
            let focusWidth: CGFloat = 54
            let focalWidth = Self.landscapeFocalWidth(
                for: contentWidth,
                buttonSize: button,
                rawWidth: rawWidth,
                focusWidth: focusWidth,
                spacing: spacing
            )
            let telemetryWidth = max(contentWidth - button - rawWidth - focusWidth - focalWidth - spacing * 4, 0)
            bottomBar = CGRect(x: left, y: bottomY, width: contentWidth, height: bottomHeight)
            lThumb = CGRect(x: left, y: bottomY, width: button, height: bottomHeight)
            lRaw = CGRect(x: lThumb.maxX + spacing, y: bottomY, width: rawWidth, height: bottomHeight)
            lTelemetry = CGRect(x: lRaw.maxX + spacing, y: bottomY, width: telemetryWidth, height: bottomHeight)
            lFocal = CGRect(x: lTelemetry.maxX + spacing, y: bottomY, width: focalWidth, height: bottomHeight)
            lFocus = CGRect(x: right - focusWidth, y: bottomY, width: focusWidth, height: bottomHeight)

            let railWidth = min(Self.landscapeRailWidth, contentWidth)
            let railX = max(right - railWidth, left)
            let railTop = topY + topHeight + 4
            let railBottom = bottomY - 4
            let railHeight = max(railBottom - railTop, 0)
            rail = CGRect(x: railX, y: railTop, width: railWidth, height: railHeight)
            let centerX = railX + railWidth / 2
            let shutterTouch: CGFloat = Self.shutterTouchSize
            let itemHeights = button * 4 + shutterTouch
            let railSpacing: CGFloat
            if railHeight >= itemHeights {
                railSpacing = min(Self.railMaxSpacing, (railHeight - itemHeights) / 4)
            } else {
                railSpacing = (railHeight - itemHeights) / 4
            }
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
        self.contentRect = CGRect(x: left, y: clampedSafe.top, width: contentWidth, height: contentHeight)
        self.topBarRect = topBar
        self.settingsButton = settings
        self.flashButton = flash
        self.histogramPill = histogram
        self.filmStockPill = filmStock
        self.aspectPill = aspect
        self.portraitDeckRect = pDeck
        self.focalCapsule = focal
        self.rawBadge = raw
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
        self.landscapeRawBadge = lRaw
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
        if orientation == .portrait {
            frames[.portraitDeck] = portraitDeckRect
            frames[.focalCapsule] = focalCapsule
            frames[.rawBadge] = rawBadge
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
            frames[.landscapeRawBadge] = landscapeRawBadge
            frames[.landscapeTelemetryCapsule] = landscapeTelemetryCapsule
            frames[.landscapeFocalCapsule] = landscapeFocalCapsule
            frames[.landscapeFocusModeButton] = landscapeFocusModeButton
        }
        return frames
    }

    /// Bounded region above the deck (Portrait) or on the leading side (Landscape) where floating
    /// glass panels (scrubber, film stock picker, lens sheet, optics drawer, Film Lab) may appear.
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

    /// Vertical anchor for the auto-zoom / status toast stack, just below the top bar.
    var toastTopY: CGFloat {
        topBarRect.maxY + Self.panelGap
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
