import CoreGraphics
import Foundation

/// Pure, resolution-independent geometry for the Rams viewfinder.
///
/// **Portrait — three calm zones on a matte anodized chassis (`#0A0A0B`):**
/// 1. **Single 44 pt top instrument bar** (8 pt below the safe area / Dynamic Island, 16 pt side
///    margins): `[ Film | Normal ]` segmented switch · centered optical format button
///    (`12MP · 3:2`) · Flash (44 pt) · Settings (44 pt).
/// 2. **Untouchable optical viewfinder frame** (`opticalCanvas`, 12 pt continuous radius, zero
///    border stroke) centered between the bar and the lower deck.
/// 3. **Lower camera deck** (two rows, 12 pt above the home indicator):
///    - Instrument strip: LENS and FILM matte `tactileKey` tiles side by side.
///    - Shutter dock: 48 pt last-photo thumbnail · 72 pt machined shutter · 44 pt `A/M` toggle ·
///      44 pt Live Depth toggle.
///
/// **Landscape:** the same single 44 pt top instrument bar, a 160 pt right thumb rail holding the
/// LENS / FILM tiles + shutter dock, and the optical frame fitted between the safe-area leading
/// edge and the rail clearance. Floating drawers and the manual tray live in `panelRegion`, which
/// strictly respects leading/trailing safe-area insets (Dynamic Island clear).
struct ViewfinderLayoutMetrics: Sendable, Equatable {
    // MARK: - Shared constants

    /// Strict 16 pt horizontal margin from the safe-area edge.
    static let horizontalPadding: CGFloat = 16
    /// 8 pt top breathing room below the status bar / Dynamic Island safe area.
    static let topBarTopInset: CGFloat = 8
    /// 12 pt breathing room above the home indicator.
    static let bottomInset: CGFloat = 12
    /// Single 44 pt instrument bar.
    static let topBarHeight: CGFloat = 44
    static let topButtonSize: CGFloat = 44
    static let modeSwitchWidth: CGFloat = 124
    static let modeSwitchWidthAccessibility: CGFloat = 132
    static let topBarSpacing: CGFloat = 8
    static let preferredFormatWidth: CGFloat = 180
    static let preferredFormatWidthAccessibility: CGFloat = 196
    /// Crisp 12 pt matte viewfinder recess — zero border stroke.
    static let viewfinderCornerRadius: CGFloat = 12
    static let viewfinderGap: CGFloat = 8
    /// Inset of the floating status-toast slot inside the top-centre of the viewfinder window.
    static let toastInset: CGFloat = 16
    /// Instrument strip tiles (LENS / FILM).
    static let instrumentTileHeight: CGFloat = 56
    static let instrumentTileHeightAccessibility: CGFloat = 60
    static let instrumentTileSpacing: CGFloat = 8
    /// Shutter dock row.
    static let portraitActionRowHeight: CGFloat = 80
    static let portraitActionRowHeightAccessibility: CGFloat = 84
    static let shutterVisualDiameter: CGFloat = 72
    static let shutterTouchSize: CGFloat = 72
    static let shutterTouchSizeAccessibility: CGFloat = 76
    static let portraitDeckButtonSize: CGFloat = 48
    static let portraitDeckButtonSizeAccessibility: CGFloat = 52
    static let deckControlSize: CGFloat = 44
    static let deckControlSizeAccessibility: CGFloat = 48
    static let rowSpacing: CGFloat = 8
    /// Landscape right thumb rail.
    static let landscapeRailWidth: CGFloat = 160
    static let landscapeRailTileHeight: CGFloat = 52
    static let landscapeRailGap: CGFloat = 8
    static let landscapeRailBottomRowHeight: CGFloat = 48
    /// Floating drawers / manual tray / format popover.
    static let panelGap: CGFloat = 8
    static let maximumLandscapePanelWidth: CGFloat = 420
    static let manualOverlayHeight: CGFloat = 190
    static let manualOverlayHeightAccessibility: CGFloat = 204
    static let lensDrawerHeight: CGFloat = 420
    static let filmDrawerHeight: CGFloat = 184
    static let filmDrawerHeightAccessibility: CGFloat = 196
    static let formatPopoverHeight: CGFloat = 224
    static let formatPopoverHeightAccessibility: CGFloat = 248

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

    // MARK: - Single top instrument bar (shared Portrait / Landscape)

    let topBarRect: CGRect
    /// Compact matte `[ Film | Normal ]` segmented switch (left).
    let modeSwitch: CGRect
    /// Center optical format button (`12MP · 3:2`) opening the resolution / aspect popover.
    let formatPickerPill: CGRect
    /// Stage 13A quiet 44 pt `HDR` gain map toggle pill (right of the format key, left of Flash).
    let hdrToggle: CGRect
    let flashButton: CGRect
    let settingsButton: CGRect

    // MARK: - Optical viewfinder window

    /// Dedicated centered optical frame; clipped to `viewfinderAspectRatio` with a 12 pt radius
    /// and zero border stroke. Fitted inside the available region for both orientations.
    let viewfinderRect: CGRect

    // MARK: - Portrait lower camera deck

    let portraitDeckRect: CGRect
    let lensTile: CGRect
    let filmTile: CGRect
    let manualModeButton: CGRect
    let depthButton: CGRect
    let thumbnailButton: CGRect
    let shutterButton: CGRect

    // MARK: - Landscape right thumb rail

    let landscapeRailRect: CGRect
    let landscapeLensTile: CGRect
    let landscapeFilmTile: CGRect
    let landscapeShutterButton: CGRect
    let landscapeThumbnailButton: CGRect
    let landscapeManualModeButton: CGRect
    let landscapeDepthButton: CGRect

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
        let topButton = Self.topButtonSize
        let resolvedRatio: Double = {
            if viewfinderAspectRatio.isFinite, viewfinderAspectRatio > 0.1, viewfinderAspectRatio < 10.0 {
                return viewfinderAspectRatio
            }
            return 3.0 / 2.0
        }()

        // MARK: Top instrument bar — [ Film | Normal ] · format · Flash · Settings

        let settings = CGRect(x: right - topButton, y: topY, width: topButton, height: Self.topBarHeight)
        let flash = CGRect(
            x: max(settings.minX - Self.topBarSpacing - topButton, left),
            y: topY,
            width: topButton,
            height: Self.topBarHeight
        )
        let hdr = CGRect(
            x: max(flash.minX - Self.topBarSpacing - topButton, left),
            y: topY,
            width: topButton,
            height: Self.topBarHeight
        )
        let modeWidth = min(
            isAccessibilitySize ? Self.modeSwitchWidthAccessibility : Self.modeSwitchWidth,
            contentWidth
        )
        let modeSwitch = CGRect(x: left, y: topY, width: modeWidth, height: Self.topBarHeight)
        let gapStart = modeSwitch.maxX + Self.topBarSpacing
        let gapEnd = max(hdr.minX - Self.topBarSpacing, gapStart)
        let gapWidth = max(gapEnd - gapStart, 0)
        let preferredFormat = isAccessibilitySize ? Self.preferredFormatWidthAccessibility : Self.preferredFormatWidth
        let formatWidth = min(preferredFormat, gapWidth)
        let formatPicker = CGRect(
            x: gapStart + (gapWidth - formatWidth) / 2,
            y: topY,
            width: formatWidth,
            height: Self.topBarHeight
        )
        let topBar = CGRect(x: left, y: topY, width: contentWidth, height: Self.topBarHeight)

        // MARK: Portrait lower camera deck (computed first so the viewfinder centers)

        var pDeck = CGRect.zero
        var pLensTile = CGRect.zero
        var pFilmTile = CGRect.zero
        var pManual = CGRect.zero
        var pDepth = CGRect.zero
        var pThumb = CGRect.zero
        var pShutter = CGRect.zero
        var portraitViewfinder = CGRect.zero

        if !isLandscape {
            let deckBottom = height - clampedSafe.bottom - Self.bottomInset
            let tileHeight: CGFloat = isAccessibilitySize
                ? Self.instrumentTileHeightAccessibility
                : Self.instrumentTileHeight
            let actionHeight: CGFloat = isAccessibilitySize
                ? Self.portraitActionRowHeightAccessibility
                : Self.portraitActionRowHeight
            let totalHeight = tileHeight + Self.rowSpacing + actionHeight
            let deckTop = max(deckBottom - totalHeight, 0)
            pDeck = CGRect(x: left, y: deckTop, width: contentWidth, height: totalHeight)

            // Row 1: LENS | FILM matte tactileKey tiles.
            let tileWidth = max((contentWidth - Self.instrumentTileSpacing) / 2, 0)
            pLensTile = CGRect(x: left, y: deckTop, width: tileWidth, height: tileHeight)
            pFilmTile = CGRect(
                x: pLensTile.maxX + Self.instrumentTileSpacing,
                y: deckTop,
                width: max(contentWidth - tileWidth - Self.instrumentTileSpacing, 0),
                height: tileHeight
            )

            // Row 2: thumbnail · machined shutter · A/M toggle · Live Depth toggle.
            let actionY = deckTop + tileHeight + Self.rowSpacing
            let thumbSize: CGFloat = isAccessibilitySize
                ? Self.portraitDeckButtonSizeAccessibility
                : Self.portraitDeckButtonSize
            let controlSize: CGFloat = isAccessibilitySize
                ? Self.deckControlSizeAccessibility
                : Self.deckControlSize
            let shutterSize: CGFloat = isAccessibilitySize
                ? Self.shutterTouchSizeAccessibility
                : Self.shutterTouchSize
            let thumbY = actionY + (actionHeight - thumbSize) / 2
            let controlY = actionY + (actionHeight - controlSize) / 2
            let shutterY = actionY + (actionHeight - shutterSize) / 2
            pThumb = CGRect(x: left, y: thumbY, width: thumbSize, height: thumbSize)
            pShutter = CGRect(
                x: left + (contentWidth - shutterSize) / 2,
                y: shutterY,
                width: shutterSize,
                height: shutterSize
            )
            pDepth = CGRect(x: right - controlSize, y: controlY, width: controlSize, height: controlSize)
            pManual = CGRect(
                x: max(pDepth.minX - Self.rowSpacing - controlSize, left),
                y: controlY,
                width: controlSize,
                height: controlSize
            )

            // Viewfinder region between the top bar and the lower deck.
            let regionTop = topBar.maxY + Self.viewfinderGap
            let regionBottom = max(pDeck.minY - Self.viewfinderGap, regionTop)
            let region = CGRect(
                x: left,
                y: regionTop,
                width: contentWidth,
                height: max(regionBottom - regionTop, 0)
            )
            let fit = FrameGuideGeometry.frameRect(in: region.size, aspectRatio: resolvedRatio)
            portraitViewfinder = CGRect(
                x: region.minX + fit.minX,
                y: region.minY + fit.minY,
                width: fit.width,
                height: fit.height
            )
        }

        // MARK: Landscape right thumb rail

        var rail = CGRect.zero
        var rLensTile = CGRect.zero
        var rFilmTile = CGRect.zero
        var rShutter = CGRect.zero
        var rThumb = CGRect.zero
        var rManual = CGRect.zero
        var rDepth = CGRect.zero
        var landscapeViewfinder = CGRect.zero

        if isLandscape {
            let railWidth = min(Self.landscapeRailWidth, contentWidth)
            let railX = max(right - railWidth, left)
            let railTop = topY + Self.topBarHeight + Self.viewfinderGap
            let railBottom = height - clampedSafe.bottom - Self.bottomInset
            let railHeight = max(railBottom - railTop, 0)
            rail = CGRect(x: railX, y: railTop, width: railWidth, height: railHeight)

            let tileHeight = min(Self.landscapeRailTileHeight, railHeight / 2)
            rLensTile = CGRect(x: railX, y: railTop, width: railWidth, height: tileHeight)
            rFilmTile = CGRect(
                x: railX,
                y: rLensTile.maxY + Self.landscapeRailGap,
                width: railWidth,
                height: tileHeight
            )

            let bottomRowHeight = min(Self.landscapeRailBottomRowHeight, railHeight)
            let bottomRowY = railBottom - bottomRowHeight
            let thumbSize = min(Self.portraitDeckButtonSize, min(bottomRowHeight, railWidth))
            let controlSize = min(Self.deckControlSize, min(bottomRowHeight, railWidth))
            let rowWidth = thumbSize + Self.rowSpacing + controlSize + Self.rowSpacing + controlSize
            let rowStartX = railX + max((railWidth - rowWidth) / 2, 0)
            let controlY = bottomRowY + (bottomRowHeight - controlSize) / 2
            rThumb = CGRect(
                x: rowStartX,
                y: bottomRowY + (bottomRowHeight - thumbSize) / 2,
                width: thumbSize,
                height: thumbSize
            )
            rManual = CGRect(
                x: rThumb.maxX + Self.rowSpacing,
                y: controlY,
                width: controlSize,
                height: controlSize
            )
            rDepth = CGRect(
                x: rManual.maxX + Self.rowSpacing,
                y: controlY,
                width: controlSize,
                height: controlSize
            )

            let availableForShutter = railHeight - (tileHeight * 2 + Self.landscapeRailGap) - bottomRowHeight - Self.landscapeRailGap * 2
            let preferredShutter: CGFloat = isAccessibilitySize
                ? Self.shutterTouchSizeAccessibility
                : Self.shutterTouchSize
            let shutterSize = min(preferredShutter, max(availableForShutter, 0))
            rShutter = CGRect(
                x: railX + (railWidth - shutterSize) / 2,
                y: bottomRowY - Self.landscapeRailGap - shutterSize,
                width: shutterSize,
                height: shutterSize
            )

            // Landscape viewfinder region: between the safe-area leading edge and rail clearance.
            let regionTop = topBar.maxY + Self.viewfinderGap
            let regionBottom = max(railBottom, regionTop)
            let railClearance = railWidth > 0 ? rail.minX - Self.viewfinderGap : right
            let regionMaxX = max(min(right, railClearance), left)
            let region = CGRect(
                x: left,
                y: regionTop,
                width: max(regionMaxX - left, 0),
                height: max(regionBottom - regionTop, 0)
            )
            landscapeViewfinder = Self.fittedLandscapeFrame(in: region, aspectRatio: resolvedRatio)
        }

        self.screenSize = CGSize(width: width, height: height)
        self.safeArea = clampedSafe
        self.isAccessibilitySize = isAccessibilitySize
        self.orientation = isLandscape ? .landscape : .portrait
        self.viewfinderAspectRatio = resolvedRatio
        self.contentRect = CGRect(x: left, y: clampedSafe.top, width: contentWidth, height: contentHeight)
        self.topBarRect = topBar
        self.modeSwitch = modeSwitch
        self.formatPickerPill = formatPicker
        self.hdrToggle = hdr
        self.flashButton = flash
        self.settingsButton = settings
        self.viewfinderRect = isLandscape ? landscapeViewfinder : portraitViewfinder
        self.portraitDeckRect = pDeck
        self.lensTile = pLensTile
        self.filmTile = pFilmTile
        self.manualModeButton = pManual
        self.depthButton = pDepth
        self.thumbnailButton = pThumb
        self.shutterButton = pShutter
        self.landscapeRailRect = rail
        self.landscapeLensTile = rLensTile
        self.landscapeFilmTile = rFilmTile
        self.landscapeShutterButton = rShutter
        self.landscapeThumbnailButton = rThumb
        self.landscapeManualModeButton = rManual
        self.landscapeDepthButton = rDepth
    }

    // MARK: - Derived helpers

    var isPortrait: Bool { orientation == .portrait }

    /// Every non-empty element frame keyed by identifier (used by the layout bounds tests and the HUD).
    var elementFrames: [ViewfinderElementID: CGRect] {
        var frames: [ViewfinderElementID: CGRect] = [
            .topBar: topBarRect,
            .modeSwitch: modeSwitch,
            .formatPickerPill: formatPickerPill,
            .hdrToggle: hdrToggle,
            .flashButton: flashButton,
            .settingsButton: settingsButton
        ]
        if viewfinderRect.width > 0, viewfinderRect.height > 0 {
            frames[.viewfinderWindow] = viewfinderRect
        }
        if orientation == .portrait {
            frames[.portraitDeck] = portraitDeckRect
            frames[.lensTile] = lensTile
            frames[.filmTile] = filmTile
            frames[.manualModeButton] = manualModeButton
            frames[.depthButton] = depthButton
            frames[.thumbnailButton] = thumbnailButton
            frames[.shutterButton] = shutterButton
        } else {
            frames[.landscapeRail] = landscapeRailRect
            frames[.landscapeLensTile] = landscapeLensTile
            frames[.landscapeFilmTile] = landscapeFilmTile
            frames[.landscapeShutterButton] = landscapeShutterButton
            frames[.landscapeThumbnailButton] = landscapeThumbnailButton
            frames[.landscapeManualModeButton] = landscapeManualModeButton
            frames[.landscapeDepthButton] = landscapeDepthButton
        }
        return frames
    }

    /// Bounded region between the top bar and the lower deck (Portrait) or bottom safe area
    /// (Landscape), clear of the right thumb rail. Drawers, the format popover, and the manual tray
    /// all live inside this region so the optical frame never moves.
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
        let bottom = screenSize.height - safeArea.bottom - Self.bottomInset
        let railClearance = landscapeRailRect.width > 0
            ? landscapeRailRect.minX - Self.panelGap
            : contentRect.maxX
        let availableWidth = max(min(contentRect.maxX, railClearance) - contentRect.minX, 0)
        return CGRect(
            x: contentRect.minX,
            y: top,
            width: min(availableWidth, Self.maximumLandscapePanelWidth),
            height: max(bottom - top, 0)
        )
    }

    /// Manual exposure tray anchored at the bottom of `panelRegion` (never shifts the viewfinder).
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

    /// Lens & Aperture drawer anchored at the bottom of `panelRegion`.
    var lensDrawerRect: CGRect {
        let region = panelRegion
        let height = min(Self.lensDrawerHeight, max(region.height, 0))
        return CGRect(
            x: region.minX,
            y: region.maxY - height,
            width: region.width,
            height: height
        )
    }

    /// Film stock drawer anchored at the bottom of `panelRegion`.
    var filmDrawerRect: CGRect {
        let region = panelRegion
        let preferred = isAccessibilitySize ? Self.filmDrawerHeightAccessibility : Self.filmDrawerHeight
        let height = min(preferred, max(region.height, 0))
        return CGRect(
            x: region.minX,
            y: region.maxY - height,
            width: region.width,
            height: height
        )
    }

    /// Compact format popover anchored directly below the top instrument bar.
    var formatPopoverRect: CGRect {
        let region = panelRegion
        let preferred = isAccessibilitySize ? Self.formatPopoverHeightAccessibility : Self.formatPopoverHeight
        let height = min(preferred, max(region.height, 0))
        return CGRect(
            x: region.minX,
            y: region.minY,
            width: region.width,
            height: height
        )
    }

    /// Screen-space origin + width of the transient status-toast stack. Portrait floats it
    /// 16 pt INSIDE the top-centre of the optical viewfinder window; Landscape keeps it just
    /// below the single top bar inside `panelRegion` (rail-cleared).
    var toastRect: CGRect {
        if orientation == .portrait, viewfinderRect.width > 64, viewfinderRect.height > 64 {
            return CGRect(
                x: viewfinderRect.minX + Self.toastInset,
                y: viewfinderRect.minY + Self.toastInset,
                width: max(viewfinderRect.width - Self.toastInset * 2, 0),
                height: 0
            )
        }
        let region = panelRegion
        return CGRect(
            x: region.minX,
            y: region.minY,
            width: region.width,
            height: 0
        )
    }

    /// Region available to the landscape optical frame (content leading edge → rail clearance,
    /// top bar bottom → bottom safe inset).
    var landscapeViewfinderRegion: CGRect {
        guard orientation == .landscape else { return .zero }
        let top = topBarRect.maxY + Self.viewfinderGap
        let bottom = max(screenSize.height - safeArea.bottom - Self.bottomInset, top)
        let railClearance = landscapeRailRect.width > 0
            ? landscapeRailRect.minX - Self.viewfinderGap
            : contentRect.maxX
        let regionMaxX = max(min(contentRect.maxX, railClearance), contentRect.minX)
        return CGRect(
            x: contentRect.minX,
            y: top,
            width: max(regionMaxX - contentRect.minX, 0),
            height: max(bottom - top, 0)
        )
    }

    /// Largest centered rect inside a landscape region whose `width:height` equals `aspectRatio`.
    static func fittedLandscapeFrame(in region: CGRect, aspectRatio: Double) -> CGRect {
        guard region.width > 0, region.height > 0 else { return .zero }
        let ratio = aspectRatio.isFinite && aspectRatio > 0.1 ? aspectRatio : 3.0 / 2.0
        let fitWidth: CGFloat
        let fitHeight: CGFloat
        if region.width / region.height > ratio {
            fitHeight = region.height
            fitWidth = fitHeight * ratio
        } else {
            fitWidth = region.width
            fitHeight = fitWidth / ratio
        }
        return CGRect(
            x: region.midX - fitWidth / 2,
            y: region.midY - fitHeight / 2,
            width: fitWidth,
            height: fitHeight
        )
    }

    /// The frame of the 72 pt visual shutter circle centered inside its touch target.
    static func visualShutterRect(in touchRect: CGRect, diameter: CGFloat = shutterVisualDiameter) -> CGRect {
        let size = min(diameter, min(touchRect.width, touchRect.height))
        return CGRect(
            x: touchRect.midX - size / 2,
            y: touchRect.midY - size / 2,
            width: size,
            height: size
        )
    }
}
