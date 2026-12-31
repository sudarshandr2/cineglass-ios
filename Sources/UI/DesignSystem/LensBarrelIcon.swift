import Foundation
import SwiftUI

/// Deterministic vector styling for a precision rangefinder / cinema lens barrel (Stage 9B-Fix-1C).
///
/// Maps all 30 bundled `Resources/LensProfiles/` lenses to distinct barrel classes (ultra-wide
/// compact hood, silver/black rangefinder, fast f/0.95–f/1.8 large glass, cinema geared rings,
/// anamorphic oval blue glint, telephoto long barrel, vintage brass/silver ring) and a
/// disambiguated short title (`Q 28 · 28mm · f/1.7` vs `Summilux 28 · 27mm · f/1.7`) so duplicate
/// focal lengths never collide. Foundation-only (hex strings + enums) for unit testing.
struct LensBarrelStyle: Equatable, Sendable {
    enum BarrelClass: String, Equatable, Sendable, CaseIterable {
        case ultraWideCompactHood
        case rangefinder
        case fastLargeGlass
        case cinemaGeared
        case anamorphic
        case telephoto
        case vintageBrass
    }

    /// Static per-lens catalog entry (name + barrel styling flags).
    struct Entry: Equatable, Sendable {
        let shortName: String
        let barrelClass: BarrelClass
        let bodyHex: String
        let ringHex: String
        let accentHex: String
        let isSilverChrome: Bool
        let hasGearedRings: Bool
        let hasBrassRing: Bool
        let hasAnamorphicGlint: Bool
    }

    let lensID: String
    let shortName: String
    let displayTitle: String
    let focalLabel: String
    let maxApertureLabel: String
    let barrelClass: BarrelClass
    let bodyHex: String
    let ringHex: String
    let accentHex: String
    let isSilverChrome: Bool
    let hasGearedRings: Bool
    let hasBrassRing: Bool
    let hasAnamorphicGlint: Bool

    /// All visual fields combined; identical fingerprints render identical barrels.
    var fingerprint: String {
        [shortName, focalLabel, maxApertureLabel, barrelClass.rawValue, bodyHex, ringHex, accentHex,
         isSilverChrome ? "silver" : "black", hasGearedRings ? "geared" : "plain",
         hasBrassRing ? "brass" : "anon", hasAnamorphicGlint ? "anam" : "round"].joined(separator: "|")
    }

    // MARK: - Valid vocabularies

    static let validShortNames: Set<String> = Set(entriesByLensID.values.map(\.shortName))

    static let defaultStyle = LensBarrelStyle(
        lensID: "default",
        shortName: "Lens",
        displayTitle: "Lens · 50mm · f/2",
        focalLabel: "50mm",
        maxApertureLabel: "f/2",
        barrelClass: .rangefinder,
        bodyHex: "#1B1C1F",
        ringHex: "#3A3D43",
        accentHex: "#F5A623",
        isSilverChrome: false,
        hasGearedRings: false,
        hasBrassRing: false,
        hasAnamorphicGlint: false
    )

    // MARK: - Deterministic 30-lens table

    private static func entry(
        _ shortName: String,
        _ barrelClass: BarrelClass,
        _ bodyHex: String,
        _ ringHex: String,
        _ accentHex: String,
        silver: Bool = false,
        geared: Bool = false,
        brass: Bool = false,
        anamorphic: Bool = false
    ) -> Entry {
        Entry(
            shortName: shortName,
            barrelClass: barrelClass,
            bodyHex: bodyHex,
            ringHex: ringHex,
            accentHex: accentHex,
            isSilverChrome: silver,
            hasGearedRings: geared,
            hasBrassRing: brass,
            hasAnamorphicGlint: anamorphic
        )
    }

    /// Explicit mapping for every bundled lens id (legacy 6 + patent 20 + Stage 11B cinema 4).
    static let entriesByLensID: [String: Entry] = [
        // Legacy 6 calibrated profiles
        "leica_q_28_f17": entry("Q 28", .rangefinder, "#1C1D20", "#C8CCD2", "#EF3329"),
        "hc_50_f35": entry("HC 50", .rangefinder, "#1A1B1E", "#2E3035", "#F5A623"),
        "leica_q3_43_f2": entry("Q3 43", .rangefinder, "#202124", "#D1D5DB", "#EF3329"),
        "hc_80_f28": entry("HC 80", .rangefinder, "#18191C", "#34373D", "#F5A623"),
        "batis_85_f18": entry("Batis 85", .fastLargeGlass, "#16181B", "#4A4E55", "#5AA9FF"),
        "hc_150_f32": entry("HC 150", .telephoto, "#1A1B1E", "#33363C", "#F5A623"),
        // Surface & Stop patent lenses (12mm -> 200mm)
        // (20 entries follow; Stage 11B cinema pack entries are appended at the end)
        "laowa_12_f28_zerod": entry("Laowa 12", .ultraWideCompactHood, "#141518", "#2E3138", "#E8C547"),
        "zeiss_biogon_21_f45": entry("Biogon 21", .vintageBrass, "#1B1C1F", "#C9A55C", "#5AA9FF", brass: true),
        "leica_summilux_28_f17_patent": entry("Summilux 28", .rangefinder, "#1D1E21", "#C8CCD2", "#EF3329"),
        "nikon_afs_28_f14e": entry("Nikkor-N 28", .vintageBrass, "#131417", "#B08D4F", "#F2C230", brass: true),
        "nikon_w_nikkor_35_f18": entry("Nikkor 35", .fastLargeGlass, "#15171A", "#3C4047", "#F5A623"),
        "zeiss_biogon_35_f28": entry("Biogon 35", .vintageBrass, "#1A1B1D", "#C9A55C", "#5AA9FF", brass: true),
        "voigtlander_nokton_35_f12": entry("Nokton 35", .fastLargeGlass, "#121316", "#5E646D", "#D4A64A"),
        "fujinon_gw690_90_f35": entry("GW690 90", .vintageBrass, "#1F2023", "#B9BDC4", "#1F8A5B", silver: true, brass: true),
        "schneider_supersymmar_110_f56": entry("Symmar 110", .ultraWideCompactHood, "#16171A", "#2C2F36", "#7FB2E5"),
        "leica_elcan_50_f2": entry("Elcan 50", .rangefinder, "#D7DADF", "#9AA0A8", "#EF3329", silver: true),
        "zeiss_planar_50_f14": entry("Planar 50", .vintageBrass, "#1A1B1D", "#C9A55C", "#5AA9FF", brass: true),
        "nikon_nikkor_50_f14": entry("Nikkor-S 50", .vintageBrass, "#141518", "#B08D4F", "#F2C230", brass: true),
        "canon_rf_50_f12l": entry("RF 50L", .fastLargeGlass, "#111214", "#B01E24", "#E03A3E"),
        "nikon_z_58_f095_noct": entry("Noct 58", .fastLargeGlass, "#0F1012", "#D4A64A", "#F2C230"),
        "nikon_af_85_f14d": entry("Nikkor 85", .fastLargeGlass, "#141518", "#B08D4F", "#F2C230"),
        "fujinon_85_f4_sf": entry("Fujinon 85 SF", .vintageBrass, "#1B1C1E", "#C4C8CE", "#1F8A5B", silver: true, brass: true),
        "cooke_100_f15": entry("Cooke 75", .cinemaGeared, "#101113", "#3A3D43", "#E0B23C", geared: true),
        "canon_rf_100_f28l_macro": entry("RF 100L Macro", .telephoto, "#121315", "#B01E24", "#E03A3E"),
        "canon_rf_135_f18l": entry("RF 135L", .telephoto, "#111214", "#B01E24", "#E03A3E"),
        "vivitar_s1_200_f3": entry("Vivitar 200", .telephoto, "#151618", "#8C8F96", "#F5A623"),
        // Stage 11B Cinema Lens Pack V2 (2 anamorphic + 2 tangential swirl)
        "panavision_c_40_t2": entry("C-Series 40", .anamorphic, "#141518", "#2E3138", "#5AA9FF", geared: true, anamorphic: true),
        "cooke_ana_50_t23": entry("Anamorphic/i 50", .anamorphic, "#101113", "#3A3D43", "#E0B23C", geared: true, anamorphic: true),
        "helios_44_2_58_f2": entry("Helios 44-2", .vintageBrass, "#1B1C1F", "#C9A55C", "#F5A623", brass: true),
        "petzval_85_f17": entry("Petzval 85", .vintageBrass, "#16171A", "#B08D4F", "#5AA9FF", brass: true)
    ]

    /// Stage 11B concise Rams lens-card primary label for the cinema pack (`40mm`, `50mm`,
    /// `58mm`, `85mm`); `nil` for existing lenses (which keep `focal · aperture`).
    static func cinemaCardPrimaryLabel(for lens: LensProfile) -> String? {
        guard cinemaCardSubtitle(for: lens) != nil else { return nil }
        return ParameterScale.formatFocal(lens.equivalentFocalLength35mm)
    }

    /// Stage 11B concise Rams lens-card subtitle (`T2.0 · 2× ANA`, `T2.3 · 1.8× ANA`,
    /// `f/2 · SWIRL`, `f/1.7 · PETZVAL`); `nil` for existing lenses.
    static func cinemaCardSubtitle(for lens: LensProfile) -> String? {
        switch lens.id {
        case "panavision_c_40_t2": "T2.0 · 2× ANA"
        case "cooke_ana_50_t23": "T2.3 · 1.8× ANA"
        case "helios_44_2_58_f2": "f/2 · SWIRL"
        case "petzval_85_f17": "f/1.7 · PETZVAL"
        default: nil
        }
    }

    /// Explicit entry for a bundled lens id (nil for unknown ids).
    static func entry(forID id: String) -> Entry? {
        entriesByLensID[id]
    }

    /// Resolves the full barrel style for a loaded lens profile. Every lens gets a deterministic
    /// disambiguated title (`shortName · focal · f/stop`), with a metadata-derived fallback for
    /// unknown profiles.
    static func style(for lens: LensProfile?) -> LensBarrelStyle {
        guard let lens else { return .defaultStyle }
        let resolvedEntry: Entry
        if let explicit = entriesByLensID[lens.id] {
            resolvedEntry = explicit
        } else {
            resolvedEntry = derivedEntry(for: lens)
        }
        let focal = ParameterScale.formatFocal(lens.equivalentFocalLength35mm)
        let aperture = ParameterScale.formatAperture(lens.defaultAperture)
        return LensBarrelStyle(
            lensID: lens.id,
            shortName: resolvedEntry.shortName,
            displayTitle: "\(resolvedEntry.shortName) · \(focal) · \(aperture)",
            focalLabel: focal,
            maxApertureLabel: aperture,
            barrelClass: resolvedEntry.barrelClass,
            bodyHex: resolvedEntry.bodyHex,
            ringHex: resolvedEntry.ringHex,
            accentHex: resolvedEntry.accentHex,
            isSilverChrome: resolvedEntry.isSilverChrome,
            hasGearedRings: resolvedEntry.hasGearedRings,
            hasBrassRing: resolvedEntry.hasBrassRing,
            hasAnamorphicGlint: resolvedEntry.hasAnamorphicGlint
        )
    }

    /// Deterministic fallback for any lens profile added after this catalog.
    private static func derivedEntry(for lens: LensProfile) -> Entry {
        let dial = lens.dialName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = dial.isEmpty ? lens.id : dial
        let oval = lens.characterOverrides?.resolvedAnamorphicOval ?? 1.0
        if oval > 1.01 {
            return entry(name, .anamorphic, "#141518", "#2E3138", "#5AA9FF", geared: true, anamorphic: true)
        }
        if lens.equivalentFocalLength35mm <= 21 {
            return entry(name, .ultraWideCompactHood, "#141518", "#2E3138", "#E8C547")
        }
        if lens.equivalentFocalLength35mm >= 100 || lens.physicalFocalLengthMM >= 135 {
            return entry(name, .telephoto, "#151618", "#3A3D43", "#F5A623")
        }
        if lens.defaultAperture <= 1.8 {
            return entry(name, .fastLargeGlass, "#141518", "#3C4047", "#F5A623")
        }
        if lens.format == .mediumFormat {
            return entry(name, .rangefinder, "#1A1B1E", "#33363C", "#F5A623")
        }
        return entry(name, .vintageBrass, "#1B1C1F", "#C9A55C", "#5AA9FF", brass: true)
    }
}

/// Procedural vector lens barrel icon (Stage 9B-Fix-1C).
///
/// Draws a precision rangefinder / cinema lens barrel in a rectangular `Canvas`: tapered hood or
/// anodized front ring with a multicoated glass glint (oval blue-flare glint for `.anamorphic`),
/// silver-chrome or black barrel body, red index dot, aperture ring tick marks, knurled focus grip,
/// distance scale ticks, geared cinema rings, brass/silver accents, and a rear bayonet mount
/// silhouette. Purely decorative (`accessibilityHidden(true)` at call sites).
struct LensBarrelIcon: View {
    let style: LensBarrelStyle
    let size: CGSize

    init(style: LensBarrelStyle = .defaultStyle, size: CGSize = CGSize(width: 64, height: 34)) {
        self.style = style
        self.size = size
    }

    var body: some View {
        Canvas { context, canvasSize in
            guard canvasSize.width > 1, canvasSize.height > 1 else { return }
            drawBarrel(in: &context, size: canvasSize)
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }

    // MARK: - Drawing

    private func drawBarrel(in context: inout GraphicsContext, size: CGSize) {
        let width = size.width
        let height = size.height
        let rect = { (x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) -> CGRect in
            CGRect(x: x * width, y: y * height, width: w * width, height: h * height)
        }

        // Barrel proportions per optical class.
        let profile = barrelProfile(for: style.barrelClass)
        let bodyRect = rect(profile.startX, 0.5 - profile.halfHeight, profile.endX - profile.startX, profile.halfHeight * 2)
        let bodyColor = ThemeTokens.hex(style.isSilverChrome ? "#D7DADF" : style.bodyHex)
        let verticalGradient = Gradient(stops: [
            .init(color: ThemeTokens.hex(style.isSilverChrome ? "#F4F5F7" : style.bodyHex, brightness: 0.32), location: 0.0),
            .init(color: bodyColor, location: 0.34),
            .init(color: ThemeTokens.hex(style.isSilverChrome ? "#8F949B" : style.bodyHex, brightness: -0.34), location: 0.72),
            .init(color: ThemeTokens.hex(style.isSilverChrome ? "#C9CDD2" : style.bodyHex, brightness: 0.10), location: 1.0)
        ])

        drawRearBayonet(in: &context, rect: rect, profile: profile)

        // Main barrel body.
        let bodyPath = Path(roundedRect: bodyRect, cornerRadius: height * 0.10)
        context.fill(
            bodyPath,
            with: .linearGradient(
                verticalGradient,
                startPoint: CGPoint(x: bodyRect.midX, y: bodyRect.minY),
                endPoint: CGPoint(x: bodyRect.midX, y: bodyRect.maxY)
            )
        )
        context.stroke(bodyPath, with: .color(.white.opacity(0.16)), lineWidth: max(0.5, height * 0.018))

        drawHoodAndGlass(in: &context, rect: rect, profile: profile, height: height)
        drawRings(in: &context, rect: rect, profile: profile, height: height)
        drawFocusGrip(in: &context, rect: rect, profile: profile, height: height)
        drawScaleTicks(in: &context, rect: rect, profile: profile, height: height)

        if style.hasAnamorphicGlint {
            drawAnamorphicGlint(in: &context, rect: rect, height: height)
        }
    }

    private struct BarrelProfile {
        let startX: CGFloat
        let endX: CGFloat
        let halfHeight: CGFloat
        let hoodWidth: CGFloat
        let frontX: CGFloat
        let frontHalfHeight: CGFloat
    }

    private func barrelProfile(for barrelClass: LensBarrelStyle.BarrelClass) -> BarrelProfile {
        switch barrelClass {
        case .ultraWideCompactHood:
            BarrelProfile(startX: 0.24, endX: 0.95, halfHeight: 0.24, hoodWidth: 0.22, frontX: 0.20, frontHalfHeight: 0.36)
        case .rangefinder:
            BarrelProfile(startX: 0.14, endX: 0.95, halfHeight: 0.22, hoodWidth: 0.07, frontX: 0.17, frontHalfHeight: 0.27)
        case .fastLargeGlass:
            BarrelProfile(startX: 0.16, endX: 0.95, halfHeight: 0.28, hoodWidth: 0.08, frontX: 0.19, frontHalfHeight: 0.34)
        case .cinemaGeared:
            BarrelProfile(startX: 0.12, endX: 0.96, halfHeight: 0.26, hoodWidth: 0.06, frontX: 0.15, frontHalfHeight: 0.30)
        case .anamorphic:
            BarrelProfile(startX: 0.14, endX: 0.95, halfHeight: 0.27, hoodWidth: 0.09, frontX: 0.18, frontHalfHeight: 0.36)
        case .telephoto:
            BarrelProfile(startX: 0.04, endX: 0.96, halfHeight: 0.20, hoodWidth: 0.10, frontX: 0.08, frontHalfHeight: 0.26)
        case .vintageBrass:
            BarrelProfile(startX: 0.13, endX: 0.95, halfHeight: 0.24, hoodWidth: 0.06, frontX: 0.16, frontHalfHeight: 0.29)
        }
    }

    private func drawRearBayonet(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        profile: BarrelProfile
    ) {
        let mount = rect(profile.endX - 0.01, 0.5 - profile.halfHeight * 0.72, 0.06, profile.halfHeight * 1.44)
        context.fill(
            Path(roundedRect: mount, cornerRadius: mount.height * 0.12),
            with: .linearGradient(
                Gradient(colors: [Color(red: 0.72, green: 0.74, blue: 0.78), Color(red: 0.34, green: 0.36, blue: 0.40)]),
                startPoint: CGPoint(x: mount.minX, y: mount.minY),
                endPoint: CGPoint(x: mount.maxX, y: mount.maxY)
            )
        )
        let tab = rect(profile.endX + 0.045, 0.5 - profile.halfHeight * 0.42, 0.025, profile.halfHeight * 0.84)
        context.fill(
            Path(roundedRect: tab, cornerRadius: tab.height * 0.18),
            with: .color(Color(red: 0.12, green: 0.13, blue: 0.15))
        )
    }

    private func drawHoodAndGlass(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        profile: BarrelProfile,
        height: CGFloat
    ) {
        let ringColor = ThemeTokens.hex(style.ringHex)
        let accent = ThemeTokens.hex(style.accentHex)

        // Tapered hood / front ring silhouette.
        let hoodRect = rect(profile.startX - profile.hoodWidth, 0.5 - profile.frontHalfHeight, profile.hoodWidth + 0.045, profile.frontHalfHeight * 2)
        let hoodPath = Path(roundedRect: hoodRect, cornerRadius: hoodRect.height * 0.14)
        context.fill(
            hoodPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: ThemeTokens.hex(style.ringHex, brightness: 0.35), location: 0.0),
                    .init(color: ringColor, location: 0.46),
                    .init(color: ThemeTokens.hex(style.ringHex, brightness: -0.36), location: 1.0)
                ]),
                startPoint: CGPoint(x: hoodRect.midX, y: hoodRect.minY),
                endPoint: CGPoint(x: hoodRect.midX, y: hoodRect.maxY)
            )
        )
        if style.hasBrassRing {
            context.stroke(hoodPath, with: .color(accent.opacity(0.38)), lineWidth: max(0.5, height * 0.022))
        }

        // Multicoated front glass ellipse.
        let glassWidth = max(hoodRect.width * 0.52, height * 0.14)
        let glassRect = CGRect(
            x: hoodRect.minX + hoodWidthInset(hoodRect: hoodRect, glassWidth: glassWidth),
            y: hoodRect.midY - profile.frontHalfHeight * height * 0.76,
            width: glassWidth,
            height: profile.frontHalfHeight * height * 1.52
        )
        let glassPath = Path(ellipseIn: glassRect)
        context.fill(
            glassPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(red: 0.20, green: 0.36, blue: 0.50), location: 0.0),
                    .init(color: Color(red: 0.05, green: 0.12, blue: 0.20), location: 0.52),
                    .init(color: Color(red: 0.30, green: 0.22, blue: 0.46), location: 1.0)
                ]),
                startPoint: CGPoint(x: glassRect.minX, y: glassRect.minY),
                endPoint: CGPoint(x: glassRect.maxX, y: glassRect.maxY)
            )
        )
        context.stroke(glassPath, with: .color(.white.opacity(0.38)), lineWidth: max(0.4, height * 0.014))

        // Multicoated specular glint (violet + cyan arc).
        let glintRect = CGRect(
            x: glassRect.minX + glassRect.width * 0.20,
            y: glassRect.minY + glassRect.height * 0.16,
            width: glassRect.width * 0.30,
            height: glassRect.height * 0.24
        )
        context.fill(Path(ellipseIn: glintRect), with: .color(.white.opacity(0.62)))
        let cyanGlint = CGRect(
            x: glassRect.midX - glassRect.width * 0.02,
            y: glassRect.minY + glassRect.height * 0.56,
            width: glassRect.width * 0.22,
            height: glassRect.height * 0.14
        )
        context.fill(Path(ellipseIn: cyanGlint), with: .color(Color(red: 0.45, green: 0.78, blue: 1.0).opacity(0.55)))

        // Red index dot on top of the barrel (aperture alignment witness).
        let dotRadius = max(1.0, height * 0.055)
        let dotCenter = CGPoint(x: rect(profile.startX + 0.06, 0, 0, 0).minX, y: rect(0, 0.5 - profile.halfHeight + 0.03, 0, 0).minY)
        context.fill(
            Path(ellipseIn: CGRect(x: dotCenter.x - dotRadius, y: dotCenter.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)),
            with: .color(accent)
        )
    }

    private func hoodWidthInset(hoodRect: CGRect, glassWidth: CGFloat) -> CGFloat {
        max((hoodRect.width - glassWidth) * 0.38, 0)
    }

    private func drawRings(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        profile: BarrelProfile,
        height: CGFloat
    ) {
        let ringColor = ThemeTokens.hex(style.ringHex)
        let accent = ThemeTokens.hex(style.accentHex)
        let span = profile.endX - profile.startX

        // Aperture ring band (silver/brass accent ring near the front third).
        let apertureX = profile.startX + span * 0.12
        let apertureBand = rect(apertureX, 0.5 - profile.halfHeight, 0.035, profile.halfHeight * 2)
        context.fill(
            Path(roundedRect: apertureBand, cornerRadius: height * 0.03),
            with: .linearGradient(
                Gradient(colors: [
                    ThemeTokens.hex(style.ringHex, brightness: 0.34),
                    ringColor,
                    ThemeTokens.hex(style.ringHex, brightness: -0.32)
                ]),
                startPoint: CGPoint(x: apertureBand.minX, y: apertureBand.minY),
                endPoint: CGPoint(x: apertureBand.maxX, y: apertureBand.maxY)
            )
        )

        // Brass / silver focusing ring accent.
        if style.hasBrassRing {
            let brassX = profile.startX + span * 0.74
            let brassBand = rect(brassX, 0.5 - profile.halfHeight, 0.030, profile.halfHeight * 2)
            context.fill(
                Path(roundedRect: brassBand, cornerRadius: height * 0.03),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(red: 0.94, green: 0.80, blue: 0.48),
                        ThemeTokens.hex(style.ringHex),
                        ThemeTokens.hex(style.ringHex, brightness: -0.40)
                    ]),
                    startPoint: CGPoint(x: brassBand.minX, y: brassBand.minY),
                    endPoint: CGPoint(x: brassBand.minX, y: brassBand.maxY)
                )
            )
        }

        // Cinema geared rings (focus / iris / zoom) with witness marks.
        if style.hasGearedRings {
            for offset in [0.30, 0.52] {
                let gearX = profile.startX + span * offset
                let gearRect = rect(gearX, 0.5 - profile.halfHeight - 0.035, 0.075, profile.halfHeight * 2 + 0.070)
                context.fill(
                    Path(roundedRect: gearRect, cornerRadius: height * 0.035),
                    with: .color(Color(red: 0.06, green: 0.065, blue: 0.075))
                )
                let teeth = 7
                for index in 0..<teeth {
                    let t = CGFloat(index) / CGFloat(max(teeth - 1, 1))
                    let toothX = gearRect.minX + gearRect.width * (0.10 + 0.80 * t)
                    let topTooth = CGRect(x: toothX, y: gearRect.minY, width: max(0.6, gearRect.width * 0.075), height: gearRect.height)
                    context.fill(Path(topTooth), with: .color(accent.opacity(index % 2 == 0 ? 0.55 : 0.28)))
                }
            }
            let witnessX = profile.startX + span * 0.46
            let witness = rect(witnessX, 0.5 - profile.halfHeight - 0.018, 0.008, 0.045)
            context.fill(Path(witness), with: .color(ThemeTokens.tungstenAmber))
        }
    }

    private func drawFocusGrip(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        profile: BarrelProfile,
        height: CGFloat
    ) {
        let span = profile.endX - profile.startX
        let gripStart = profile.startX + span * (style.barrelClass == .cinemaGeared ? 0.66 : 0.60)
        let gripWidth = span * 0.17
        let gripRect = rect(gripStart, 0.5 - profile.halfHeight, gripWidth, profile.halfHeight * 2)
        context.fill(
            Path(roundedRect: gripRect, cornerRadius: height * 0.04),
            with: .color(Color.black.opacity(style.isSilverChrome ? 0.20 : 0.35))
        )
        // Knurling: alternating dark grooves and bright ridges.
        let ridgeCount = 9
        for index in 0..<ridgeCount {
            let t = CGFloat(index) / CGFloat(max(ridgeCount - 1, 1))
            let x = gripRect.minX + gripRect.width * (0.06 + 0.88 * t)
            let ridge = CGRect(x: x, y: gripRect.minY, width: max(0.5, gripRect.width * 0.045), height: gripRect.height)
            let isDark = index % 2 == 0
            context.fill(
                Path(ridge),
                with: .color(isDark ? Color.black.opacity(0.42) : Color.white.opacity(style.isSilverChrome ? 0.52 : 0.26))
            )
        }
    }

    private func drawScaleTicks(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        profile: BarrelProfile,
        height: CGFloat
    ) {
        let span = profile.endX - profile.startX
        let tickColor = Color.white.opacity(style.isSilverChrome ? 0.72 : 0.58)
        let tickStart = profile.startX + span * 0.22
        let tickEnd = profile.startX + span * 0.56
        let tickCount = 10
        for index in 0..<tickCount {
            let t = CGFloat(index) / CGFloat(max(tickCount - 1, 1))
            let x = tickStart + (tickEnd - tickStart) * t
            let isMajor = index % 3 == 0
            let tickHeight: CGFloat = (isMajor ? 0.13 : 0.075) * height
            let tick = CGRect(
                x: x * (rect(1, 0, 0, 0).maxX),
                y: rect(0, 0.5 - profile.halfHeight + 0.035, 0, 0).minY,
                width: max(0.5, height * 0.016),
                height: tickHeight
            )
            context.fill(Path(tick), with: .color(tickColor))
        }
        // Aperture ring tick marks along the top edge near the ring.
        let apX = profile.startX + span * 0.075
        for index in 0..<4 {
            let x = apX + CGFloat(index) * 0.028
            let tick = CGRect(
                x: x * rect(1, 0, 0, 0).maxX,
                y: rect(0, 0.5 - profile.halfHeight + 0.020, 0, 0).minY,
                width: max(0.5, height * 0.014),
                height: height * 0.10
            )
            context.fill(Path(tick), with: .color(Color.white.opacity(0.46)))
        }
    }

    private func drawAnamorphicGlint(
        in context: inout GraphicsContext,
        rect: (CGFloat, CGFloat, CGFloat, CGFloat) -> CGRect,
        height: CGFloat
    ) {
        let streak = rect(0.06, 0.44, 0.44, 0.12)
        let path = Path(ellipseIn: streak)
        context.fill(
            path,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0.30, green: 0.62, blue: 1.0).opacity(0.0),
                    Color(red: 0.40, green: 0.74, blue: 1.0).opacity(0.75),
                    Color(red: 0.30, green: 0.62, blue: 1.0).opacity(0.0)
                ]),
                startPoint: CGPoint(x: streak.minX, y: streak.midY),
                endPoint: CGPoint(x: streak.maxX, y: streak.midY)
            )
        )
        let core = rect(0.24, 0.465, 0.10, 0.07)
        context.fill(Path(ellipseIn: core), with: .color(.white.opacity(0.70)))
    }
}
