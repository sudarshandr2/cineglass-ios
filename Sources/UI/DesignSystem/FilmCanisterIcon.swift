import SwiftUI

/// Deterministic vector styling for a 35 mm film cassette (Stage 9B-Fix-1C).
///
/// Mirrors a real film cassette: matte dark top/bottom caps, hub, cylindrical specular shading,
/// label bands and a curved leader tongue. Every one of the 23 bundled `Resources/FilmStocks/`
/// stocks maps to a unique config (brand band palette, process badge, stock title, ISO, leader
/// tone) so no two canisters ever render identically. Kept Foundation-only (hex strings + enums)
/// so the mapping is unit-testable without a Metal/SwiftUI renderer.
struct FilmCanisterStyle: Equatable, Sendable {
    /// Film leader tint: amber-brown for C-41/ECN-2, cooler dark base for E-6, slate for B&W.
    enum LeaderTone: String, Equatable, Sendable {
        case amberBrown
        case coolDark
        case slateGray
        case warmRed
    }

    /// Brand-inspired label band geometry.
    enum LabelPattern: String, Equatable, Sendable {
        case kodakBands
        case kodakGold
        case kodakCinema
        case fujinEmerald
        case fujiSlide
        case cinestillStripe
        case monochrome
        case archival
    }

    let stockID: String
    let brandTitle: String
    let stockTitle: String
    let processBadge: String
    let isoLabel: String
    let bodyHex: String
    let labelHex: String
    let accentHex: String
    let capHex: String
    let leaderHex: String
    let leaderTone: LeaderTone
    let pattern: LabelPattern

    /// All visual fields combined; two styles with the same fingerprint render identically.
    var fingerprint: String {
        [brandTitle, stockTitle, processBadge, isoLabel, bodyHex, labelHex, accentHex, capHex,
         leaderHex, leaderTone.rawValue, pattern.rawValue].joined(separator: "|")
    }

    var labelIsLight: Bool { ThemeTokens.hexIsLight(labelHex) }
    var accentIsLight: Bool { ThemeTokens.hexIsLight(accentHex) }

    // MARK: - Valid vocabularies

    static let validProcessBadges: Set<String> = ["C-41", "ECN-2", "E-6", "B&W"]

    static func processBadge(for process: FilmProcessType) -> String {
        switch process {
        case .colorNegative: "C-41"
        case .e6Slide: "E-6"
        case .blackAndWhite: "B&W"
        }
    }

    static func leaderHex(for tone: LeaderTone) -> String {
        switch tone {
        case .amberBrown: "#6B4220"
        case .coolDark: "#28353F"
        case .slateGray: "#4A4E55"
        case .warmRed: "#8E2F22"
        }
    }

    /// Generic fallback for call sites without a stock context.
    static let defaultStyle = FilmCanisterStyle(
        stockID: "default",
        brandTitle: "CINEGLASS",
        stockTitle: "FILM",
        processBadge: "C-41",
        isoLabel: "ISO 100",
        bodyHex: "#6E6E73",
        labelHex: "#1C1C1E",
        accentHex: "#F5A623",
        capHex: "#0B0B0D",
        leaderHex: leaderHex(for: .amberBrown),
        leaderTone: .amberBrown,
        pattern: .monochrome
    )

    // MARK: - Deterministic 23-stock table

    private static func make(
        _ id: String,
        _ brand: String,
        _ title: String,
        _ badge: String,
        _ iso: Int,
        _ body: String,
        _ label: String,
        _ accent: String,
        _ cap: String,
        _ tone: LeaderTone,
        _ pattern: LabelPattern
    ) -> FilmCanisterStyle {
        FilmCanisterStyle(
            stockID: id,
            brandTitle: brand,
            stockTitle: title,
            processBadge: badge,
            isoLabel: "ISO \(iso)",
            bodyHex: body,
            labelHex: label,
            accentHex: accent,
            capHex: cap,
            leaderHex: leaderHex(for: tone),
            leaderTone: tone,
            pattern: pattern
        )
    }

    /// Explicit mapping for every bundled film stock id (legacy 4 + catalog 19).
    static let stylesByID: [String: FilmCanisterStyle] = [
        // Legacy 4 (Kodak Vision3 + archival print)
        "vision3_500t_2383": make("vision3_500t_2383", "KODAK", "VISION3 500T", "ECN-2", 500, "#1D1E21", "#E6B422", "#D23E27", "#0A0A0B", .amberBrown, .kodakCinema),
        "vision3_250d_2383": make("vision3_250d_2383", "KODAK", "VISION3 250D", "ECN-2", 250, "#22252B", "#F2C230", "#3B7BC4", "#0B0B0C", .amberBrown, .kodakCinema),
        "vision3_500t_3513": make("vision3_500t_3513", "KODAK", "VISION3 500T 3513", "ECN-2", 500, "#18191C", "#D9A21B", "#4C8C4A", "#09090A", .amberBrown, .kodakCinema),
        "archival_faded_print": make("archival_faded_print", "ARCHIVAL", "FADED PRINT 2383", "C-41", 100, "#7A6A55", "#C9B18A", "#9C5A3C", "#2A241D", .amberBrown, .archival),
        // Kodak colour negatives
        "kodak_portra_160": make("kodak_portra_160", "KODAK", "PORTRA 160", "C-41", 160, "#EBD7A6", "#D9A441", "#F5EBD0", "#1A1A1C", .amberBrown, .kodakBands),
        "kodak_portra_400": make("kodak_portra_400", "KODAK", "PORTRA 400", "C-41", 400, "#E0A24A", "#232326", "#F5D08A", "#141415", .amberBrown, .kodakBands),
        "kodak_portra_800": make("kodak_portra_800", "KODAK", "PORTRA 800", "C-41", 800, "#D08A3E", "#202024", "#F0C27D", "#101012", .amberBrown, .kodakBands),
        "kodak_gold_200": make("kodak_gold_200", "KODAK", "GOLD 200", "C-41", 200, "#E0B23C", "#2B2620", "#FFE08A", "#17130F", .amberBrown, .kodakGold),
        "kodak_ultramax_400": make("kodak_ultramax_400", "KODAK", "ULTRAMAX 400", "C-41", 400, "#E36F2E", "#22252B", "#FFD24A", "#111214", .amberBrown, .kodakBands),
        "kodak_ektar_100": make("kodak_ektar_100", "KODAK", "EKTAR 100", "C-41", 100, "#D6382E", "#1C2230", "#F2F2F4", "#0E1117", .amberBrown, .kodakBands),
        "kodak_vision3_50d_2383": make("kodak_vision3_50d_2383", "KODAK", "VISION3 50D", "ECN-2", 50, "#3C7A4A", "#141414", "#E8D9A8", "#0A0A0B", .amberBrown, .kodakCinema),
        "kodak_trix_400": make("kodak_trix_400", "KODAK", "TRI-X 400", "B&W", 400, "#1C1C1E", "#F5F5F7", "#8E8E93", "#09090A", .slateGray, .monochrome),
        // CineStill
        "cinestill_400d": make("cinestill_400d", "CINESTILL", "400D", "C-41", 400, "#D9922E", "#1B1B1D", "#F4B183", "#0E0E10", .amberBrown, .cinestillStripe),
        "cinestill_800t": make("cinestill_800t", "CINESTILL", "800T", "C-41", 800, "#1F5F66", "#14181B", "#FF6B4A", "#0A1012", .amberBrown, .cinestillStripe),
        // Fujifilm colour negatives
        "fuji_classic_chrome": make("fuji_classic_chrome", "FUJIFILM", "CLASSIC CHROME", "C-41", 200, "#3E6E8E", "#1E2329", "#C8D3D8", "#0D1114", .amberBrown, .fujinEmerald),
        "fuji_classic_neg": make("fuji_classic_neg", "FUJIFILM", "CLASSIC NEG", "C-41", 200, "#4D6B4F", "#1D2321", "#D9B36C", "#0D120F", .amberBrown, .fujinEmerald),
        "fuji_pro_400h": make("fuji_pro_400h", "FUJIFILM", "PRO 400H", "C-41", 400, "#8FC1B5", "#22262A", "#F6E3D7", "#101316", .amberBrown, .fujinEmerald),
        "fuji_reala_ace": make("fuji_reala_ace", "FUJIFILM", "REALA ACE", "C-41", 100, "#2F80A8", "#F2F2F4", "#F0C36A", "#0D1518", .amberBrown, .fujinEmerald),
        // Fujifilm E-6 reversal slides
        "fuji_provia_100f": make("fuji_provia_100f", "FUJIFILM", "PROVIA 100F", "E-6", 100, "#2E5E8C", "#F5F5F7", "#7FB2E5", "#0C1118", .coolDark, .fujiSlide),
        "fuji_velvia_50": make("fuji_velvia_50", "FUJIFILM", "VELVIA 50", "E-6", 50, "#1F6B45", "#101114", "#C2185B", "#080B09", .coolDark, .fujiSlide),
        "fuji_astia_soft": make("fuji_astia_soft", "FUJIFILM", "ASTIA 100F SOFT", "E-6", 100, "#E8B4B8", "#F5F5F7", "#B8D4E8", "#1A1416", .coolDark, .fujiSlide),
        // Monochrome
        "fuji_acros_100": make("fuji_acros_100", "FUJIFILM", "ACROS 100 II", "B&W", 100, "#222426", "#F5F5F7", "#A7ABB0", "#0B0B0C", .slateGray, .monochrome),
        "ilford_hp5_400": make("ilford_hp5_400", "ILFORD", "HP5 PLUS 400", "B&W", 400, "#2A2A2C", "#F5F5F7", "#B0B0B4", "#0C0C0D", .slateGray, .monochrome)
    ]

    /// All explicit styles in deterministic id order.
    static var allStyles: [FilmCanisterStyle] {
        stylesByID.values.sorted { $0.stockID < $1.stockID }
    }

    /// Resolves the explicit style for any bundled stock id.
    static func style(forID id: String) -> FilmCanisterStyle? {
        stylesByID[id]
    }

    /// Resolves the canister style for a loaded stock profile (explicit table first, then a
    /// deterministic metadata-derived style for any future stock; `defaultStyle` when `nil`).
    static func style(for stock: FilmStockProfile?) -> FilmCanisterStyle {
        guard let stock else { return .defaultStyle }
        if let explicit = stylesByID[stock.id] { return explicit }
        return derived(from: stock)
    }

    /// Deterministic fallback derived from resolved stock metadata (brand / palette / process / ISO).
    static func derived(from stock: FilmStockProfile) -> FilmCanisterStyle {
        let palette = stock.canisterPalette ?? []
        let body = palette.indices.contains(0) ? palette[0] : "#6E6E73"
        let label = palette.indices.contains(1) ? palette[1] : "#1C1C1E"
        let accent = palette.indices.contains(2) ? palette[2] : "#F5A623"
        let process = stock.resolvedProcessType
        let tone: LeaderTone = {
            switch process {
            case .e6Slide: .coolDark
            case .blackAndWhite: .slateGray
            case .colorNegative: .amberBrown
            }
        }()
        let pattern: LabelPattern = {
            if process == .blackAndWhite { return .monochrome }
            if process == .e6Slide { return .fujiSlide }
            let brand = stock.resolvedBrand.lowercased()
            if brand.contains("cinestill") { return .cinestillStripe }
            if brand.contains("fuji") { return .fujinEmerald }
            if brand.contains("ilford") { return .monochrome }
            return .kodakBands
        }()
        let iso = Int(stock.resolvedISO.rounded())
        return make(
            stock.id,
            stock.resolvedBrand.uppercased(),
            stock.resolvedShortCode.uppercased(),
            processBadge(for: process),
            iso > 0 ? iso : 100,
            body,
            label,
            accent,
            "#0B0B0D",
            tone,
            pattern
        )
    }
}

/// Procedural vector 35 mm film cassette (Stage 9B-Fix-1C).
///
/// Draws a high-contrast metallic cassette in a square `Canvas`: matte dark top/bottom caps, top
/// spool hub, cylindrical specular body gradient, brand-coded label bands, process badge / stock
/// title / ISO engravings (`.detail`), and a curved film leader tongue with crisp rectangular
/// sprocket holes. Purely decorative (`accessibilityHidden(true)` at call sites).
struct FilmCanisterIcon: View {
    enum Mode: Equatable, Sendable {
        /// Tiny canister for pills and horizontal swipe strips (badge only, no title block).
        case compact
        /// Full canister with brand, bold stock title, process badge and ISO label.
        case detail
    }

    let style: FilmCanisterStyle
    let size: CGFloat
    let mode: Mode

    init(style: FilmCanisterStyle = .defaultStyle, size: CGFloat = 20, mode: Mode = .compact) {
        self.style = style
        self.size = size
        self.mode = mode
    }

    var body: some View {
        Canvas { context, canvasSize in
            let side = min(canvasSize.width, canvasSize.height)
            guard side > 0 else { return }
            let origin = CGPoint(
                x: (canvasSize.width - side) / 2,
                y: (canvasSize.height - side) / 2
            )
            drawCassette(in: &context, side: side, origin: origin)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    // MARK: - Drawing

    private func drawCassette(in context: inout GraphicsContext, side: CGFloat, origin: CGPoint) {
        let unit = { (x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect in
            CGRect(
                x: origin.x + x * side,
                y: origin.y + y * side,
                width: width * side,
                height: height * side
            )
        }
        let point = { (x: CGFloat, y: CGFloat) -> CGPoint in
            CGPoint(x: origin.x + x * side, y: origin.y + y * side)
        }

        drawLeader(in: &context, unit: unit, point: point, side: side)

        let bodyRect = unit(0.16, 0.15, 0.54, 0.66)
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: side * 0.08)
        context.fill(
            bodyPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: ThemeTokens.hex(style.bodyHex, brightness: 0.34), location: 0.0),
                    .init(color: ThemeTokens.hex(style.bodyHex, brightness: 0.06), location: 0.36),
                    .init(color: ThemeTokens.hex(style.bodyHex, brightness: -0.30), location: 1.0)
                ]),
                startPoint: CGPoint(x: bodyRect.minX, y: bodyRect.midY),
                endPoint: CGPoint(x: bodyRect.maxX, y: bodyRect.midY)
            )
        )
        context.stroke(bodyPath, with: .color(.white.opacity(0.20)), lineWidth: max(0.5, side * 0.011))

        drawLabelBands(in: &context, unit: unit)
        drawTextBlock(in: &context, point: point, side: side)

        // Cylindrical specular highlight stripe.
        let highlight = Path(
            roundedRect: unit(0.205, 0.185, 0.052, 0.60),
            cornerRadius: side * 0.026
        )
        context.fill(highlight, with: .color(.white.opacity(0.30)))

        drawCaps(in: &context, unit: unit, point: point, side: side)
    }

    private func drawLeader(
        in context: inout GraphicsContext,
        unit: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        point: (CGFloat, CGFloat) -> CGPoint,
        side: CGFloat
    ) {
        let leaderRect = unit(0.64, 0.40, 0.335, 0.41)
        let leaderPath = Path(roundedRect: leaderRect, cornerRadius: side * 0.04)
        context.fill(
            leaderPath,
            with: .linearGradient(
                Gradient(colors: [
                    ThemeTokens.hex(style.leaderHex, brightness: 0.20),
                    ThemeTokens.hex(style.leaderHex, brightness: 0.04),
                    ThemeTokens.hex(style.leaderHex, brightness: -0.32)
                ]),
                startPoint: CGPoint(x: leaderRect.minX, y: leaderRect.minY),
                endPoint: CGPoint(x: leaderRect.maxX, y: leaderRect.maxY)
            )
        )
        // Film-base edge line along the top of the leader.
        context.fill(
            Path(roundedRect: unit(0.66, 0.405, 0.30, 0.016), cornerRadius: side * 0.008),
            with: .color(.white.opacity(0.18))
        )
        // Crisp rectangular sprocket holes along both edges.
        let holeColor = Color.black.opacity(0.72)
        for x in [0.695, 0.780, 0.865] {
            for y in [0.432, 0.726] {
                let hole = Path(
                    roundedRect: unit(CGFloat(x), CGFloat(y), 0.052, 0.040),
                    cornerRadius: side * 0.010
                )
                context.fill(hole, with: .color(holeColor))
                context.stroke(hole, with: .color(.white.opacity(0.16)), lineWidth: max(0.4, side * 0.006))
            }
        }
        // Subtle frame edge between the sprocket rows.
        let edge = Path { path in
            path.move(to: point(0.70, 0.512))
            path.addLine(to: point(0.95, 0.512))
            path.move(to: point(0.70, 0.684))
            path.addLine(to: point(0.95, 0.684))
        }
        context.stroke(edge, with: .color(.black.opacity(0.22)), lineWidth: max(0.4, side * 0.008))
    }

    private func drawLabelBands(
        in context: inout GraphicsContext,
        unit: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect
    ) {
        let label = ThemeTokens.hex(style.labelHex)
        let accent = ThemeTokens.hex(style.accentHex)
        let accentLight = ThemeTokens.hex(style.accentHex, brightness: 0.30)
        let dark = Color.black.opacity(0.55)

        switch style.pattern {
        case .kodakBands:
            context.fill(Path(roundedRect: unit(0.17, 0.265, 0.52, 0.44), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.265, 0.52, 0.055), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.650, 0.52, 0.060), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.392, 0.52, 0.024), cornerRadius: 0), with: .color(accentLight.opacity(0.6)))
        case .kodakGold:
            context.fill(
                Path(roundedRect: unit(0.17, 0.285, 0.52, 0.41), cornerRadius: 0),
                with: .linearGradient(
                    Gradient(colors: [accentLight, accent, label]),
                    startPoint: CGPoint(x: unit(0.17, 0, 0, 0).minX, y: unit(0, 0.285, 0, 0).minY),
                    endPoint: CGPoint(x: unit(0.69, 0, 0, 0).minX, y: unit(0, 0.695, 0, 0).minY)
                )
            )
            context.fill(Path(roundedRect: unit(0.17, 0.250, 0.52, 0.040), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.690, 0.52, 0.036), cornerRadius: 0), with: .color(dark))
        case .kodakCinema:
            context.fill(Path(roundedRect: unit(0.17, 0.255, 0.52, 0.47), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.225, 0.52, 0.056), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.690, 0.52, 0.056), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.300, 0.52, 0.018), cornerRadius: 0), with: .color(accent.opacity(0.85)))
        case .fujinEmerald:
            context.fill(Path(roundedRect: unit(0.17, 0.275, 0.52, 0.42), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.255, 0.52, 0.050), cornerRadius: 0), with: .color(ThemeTokens.hex("#1F8A5B")))
            context.fill(Path(roundedRect: unit(0.17, 0.650, 0.52, 0.062), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.335, 0.52, 0.020), cornerRadius: 0), with: .color(accent.opacity(0.65)))
        case .fujiSlide:
            context.fill(Path(roundedRect: unit(0.17, 0.295, 0.52, 0.40), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.245, 0.52, 0.058), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.675, 0.52, 0.042), cornerRadius: 0), with: .color(ThemeTokens.hex("#1F8A5B")))
            context.fill(Path(roundedRect: unit(0.17, 0.360, 0.52, 0.020), cornerRadius: 0), with: .color(accent.opacity(0.65)))
        case .cinestillStripe:
            context.fill(Path(roundedRect: unit(0.17, 0.335, 0.52, 0.365), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.270, 0.52, 0.068), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.690, 0.52, 0.036), cornerRadius: 0), with: .color(accent.opacity(0.9)))
            context.fill(Path(roundedRect: unit(0.17, 0.335, 0.026, 0.365), cornerRadius: 0), with: .color(accent))
        case .monochrome:
            context.fill(Path(roundedRect: unit(0.17, 0.285, 0.52, 0.41), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.255, 0.52, 0.044), cornerRadius: 0), with: .color(ThemeTokens.hex("#111113")))
            context.fill(Path(roundedRect: unit(0.17, 0.665, 0.52, 0.048), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.380, 0.52, 0.020), cornerRadius: 0), with: .color(accent.opacity(0.55)))
        case .archival:
            context.fill(Path(roundedRect: unit(0.17, 0.300, 0.52, 0.39), cornerRadius: 0), with: .color(label))
            context.fill(Path(roundedRect: unit(0.17, 0.250, 0.52, 0.055), cornerRadius: 0), with: .color(accent))
            context.fill(Path(roundedRect: unit(0.17, 0.655, 0.52, 0.070), cornerRadius: 0), with: .color(accent.opacity(0.9)))
        }
    }

    private func drawTextBlock(
        in context: inout GraphicsContext,
        point: (CGFloat, CGFloat) -> CGPoint,
        side: CGFloat
    ) {
        let labelInk = style.labelIsLight ? ThemeTokens.obsidian : ThemeTokens.opticalWhite
        let badgeInk = style.accentIsLight ? ThemeTokens.obsidian : ThemeTokens.opticalWhite
        let badgeFill = ThemeTokens.hex(style.accentHex)

        // Process badge pill.
        let badgeRect = mode == .detail
            ? CGRect(x: point(0.215, 0.0).x, y: point(0.0, 0.232).y, width: side * 0.37, height: side * 0.078)
            : CGRect(x: point(0.245, 0.0).x, y: point(0.0, 0.452).y, width: side * 0.37, height: side * 0.09)
        let badgePath = Path(roundedRect: badgeRect, cornerRadius: badgeRect.height * 0.42)
        context.fill(badgePath, with: .color(badgeFill))
        context.stroke(badgePath, with: .color(.black.opacity(0.25)), lineWidth: max(0.4, side * 0.008))

        if mode == .detail || side >= 26 {
            drawText(
                style.processBadge,
                at: CGPoint(x: badgeRect.midX, y: badgeRect.midY),
                fontSize: badgeRect.height * 0.66,
                weight: .heavy,
                color: badgeInk,
                in: &context
            )
        }

        guard mode == .detail else { return }
        drawText(
            style.brandTitle,
            at: point(0.43, 0.348),
            fontSize: side * 0.078,
            weight: .bold,
            color: labelInk.opacity(0.82),
            in: &context
        )
        drawText(
            style.stockTitle,
            at: point(0.43, 0.450),
            fontSize: side * 0.098,
            weight: .heavy,
            color: labelInk,
            in: &context
        )
        drawText(
            style.isoLabel,
            at: point(0.43, 0.560),
            fontSize: side * 0.082,
            weight: .bold,
            color: labelInk.opacity(0.92),
            in: &context
        )
    }

    private func drawText(
        _ value: String,
        at location: CGPoint,
        fontSize: CGFloat,
        weight: Font.Weight,
        color: Color,
        in context: inout GraphicsContext
    ) {
        let text = Text(value)
            .font(.system(size: max(2, fontSize), weight: weight, design: .monospaced))
            .foregroundStyle(color)
        let resolved = context.resolve(text)
        context.draw(resolved, at: location, anchor: .center)
    }

    private func drawCaps(
        in context: inout GraphicsContext,
        unit: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        point: (CGFloat, CGFloat) -> CGPoint,
        side: CGFloat
    ) {
        let cap = ThemeTokens.hex(style.capHex)
        let capLight = ThemeTokens.hex(style.capHex, brightness: 0.26)
        let capGradient = Gradient(colors: [capLight, cap, ThemeTokens.hex(style.capHex, brightness: -0.35)])

        // Top spool hub.
        let hubRect = unit(0.33, 0.02, 0.20, 0.095)
        context.fill(
            Path(roundedRect: hubRect, cornerRadius: side * 0.026),
            with: .linearGradient(
                capGradient,
                startPoint: CGPoint(x: hubRect.minX, y: hubRect.minY),
                endPoint: CGPoint(x: hubRect.maxX, y: hubRect.maxY)
            )
        )
        context.fill(
            Path(roundedRect: unit(0.352, 0.032, 0.085, 0.020), cornerRadius: side * 0.010),
            with: .color(.white.opacity(0.24))
        )

        // Matte dark top cap.
        let topCap = unit(0.11, 0.085, 0.64, 0.122)
        context.fill(
            Path(roundedRect: topCap, cornerRadius: side * 0.045),
            with: .linearGradient(
                capGradient,
                startPoint: CGPoint(x: topCap.minX, y: topCap.minY),
                endPoint: CGPoint(x: topCap.maxX, y: topCap.maxY)
            )
        )
        context.fill(
            Path(roundedRect: unit(0.175, 0.100, 0.38, 0.022), cornerRadius: side * 0.011),
            with: .color(.white.opacity(0.20))
        )

        // Matte dark bottom cap + rolled rim.
        let bottomCap = unit(0.135, 0.752, 0.59, 0.118)
        context.fill(
            Path(roundedRect: bottomCap, cornerRadius: side * 0.045),
            with: .linearGradient(
                capGradient,
                startPoint: CGPoint(x: bottomCap.minX, y: bottomCap.minY),
                endPoint: CGPoint(x: bottomCap.maxX, y: bottomCap.maxY)
            )
        )
        context.fill(
            Path(roundedRect: unit(0.17, 0.778, 0.30, 0.020), cornerRadius: side * 0.010),
            with: .color(.white.opacity(0.16))
        )
    }
}
