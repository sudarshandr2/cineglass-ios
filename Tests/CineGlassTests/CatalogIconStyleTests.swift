import Foundation
import Testing
@testable import CineGlass

/// Stage 9B-Fix-1C tests — deterministic vector icon styling for every bundled film stock
/// (23 procedural 35 mm cassettes) and every bundled lens (26 procedural lens barrels).
@Suite("Stage 9B-Fix-1C catalog vector icon styles")
struct CatalogIconStyleTests {
    // MARK: - 1. Film canisters (23 stocks)

    @Test("All 23 bundled film stocks map to unique non-default canister styles with valid badges and ISO labels")
    func filmCanisterStylesCoverAll23Stocks() throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        #expect(FilmCanisterStyle.stylesByID.count == 23)
        #expect(FilmCanisterStyle.allStyles.count == 23)

        let catalogIDs = Set(catalog.map(\.id))
        #expect(Set(FilmCanisterStyle.stylesByID.keys) == catalogIDs)

        var seenFingerprints = Set<String>()
        var seenStockIDs = Set<String>()
        for stock in catalog {
            let style = FilmCanisterStyle.style(for: stock)
            #expect(style.stockID == stock.id)
            #expect(style != FilmCanisterStyle.defaultStyle)
            #expect(style.fingerprint != FilmCanisterStyle.defaultStyle.fingerprint)
            #expect(seenStockIDs.insert(style.stockID).inserted, "duplicate stock id \(style.stockID)")
            #expect(
                seenFingerprints.insert(style.fingerprint).inserted,
                "identical canister icon config for \(stock.id): \(style.fingerprint)"
            )
            #expect(FilmCanisterStyle.stylesByID[stock.id] == style)
            #expect(FilmCanisterStyle.style(forID: stock.id) != nil)

            #expect(FilmCanisterStyle.validProcessBadges.contains(style.processBadge), "invalid process badge \(style.processBadge)")
            #expect(!style.brandTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!style.stockTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            // ISO label format: "ISO <positive integer>".
            #expect(style.isoLabel.hasPrefix("ISO "))
            let isoValue = Int(style.isoLabel.dropFirst(4))
            #expect((isoValue ?? 0) > 0, "invalid ISO label \(style.isoLabel)")

            // Process badge + leader tone must match the stock's physical process family.
            switch stock.resolvedProcessType {
            case .e6Slide:
                #expect(style.processBadge == "E-6")
                #expect(style.leaderTone == .coolDark)
            case .blackAndWhite:
                #expect(style.processBadge == "B&W")
                #expect(style.leaderTone == .slateGray)
            case .colorNegative:
                #expect(style.processBadge == "C-41" || style.processBadge == "ECN-2")
                #expect(style.leaderTone == .amberBrown)
            }

            // Hex palettes must be valid 6-digit RGB strings.
            for hex in [style.bodyHex, style.labelHex, style.accentHex, style.capHex, style.leaderHex] {
                #expect(Self.isValidHex(hex), "invalid hex \(hex) on \(stock.id)")
            }
        }

        // Brand families retain distinct label patterns (zero generic clones).
        #expect(FilmCanisterStyle.style(forID: "kodak_portra_400")?.pattern == .kodakBands)
        #expect(FilmCanisterStyle.style(forID: "kodak_vision3_50d_2383")?.pattern == .kodakCinema)
        #expect(FilmCanisterStyle.style(forID: "cinestill_800t")?.pattern == .cinestillStripe)
        #expect(FilmCanisterStyle.style(forID: "fuji_velvia_50")?.pattern == .fujiSlide)
        #expect(FilmCanisterStyle.style(forID: "kodak_trix_400")?.pattern == .monochrome)
        #expect(FilmCanisterStyle.style(for: nil) == FilmCanisterStyle.defaultStyle)

        // Legacy 4 stocks (no Stage 9B metadata) still resolve explicit non-generic styles.
        for legacy in FilmStockLoader.loadAll(from: .main) {
            let style = FilmCanisterStyle.style(for: legacy)
            #expect(style.stockID == legacy.id)
            #expect(style.fingerprint != FilmCanisterStyle.defaultStyle.fingerprint)
        }
    }

    // MARK: - 2. Lens barrels (30 lenses: 26 spherical + Stage 11B Cinema Lens Pack V2)

    @Test("All 30 bundled lenses map to valid barrel styles with disambiguated short titles")
    func lensBarrelStylesCoverAll30Lenses() throws {
        let lenses = LensProfileLoader.loadAllCatalog(from: .main)
        #expect(lenses.count == 30)
        #expect(LensBarrelStyle.entriesByLensID.count == 30)
        #expect(Set(LensBarrelStyle.entriesByLensID.keys) == Set(lenses.map(\.id)))

        var allTitles = Set<String>()
        var titlesByRoundedFocal: [Int: [String]] = [:]
        for lens in lenses {
            let style = LensBarrelStyle.style(for: lens)
            #expect(style != LensBarrelStyle.defaultStyle)
            #expect(style.lensID == lens.id)
            #expect(LensBarrelStyle.entry(forID: lens.id) != nil)

            let trimmedName = style.shortName.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!trimmedName.isEmpty, "empty short name for \(lens.id)")
            #expect(style.displayTitle.contains(trimmedName))
            #expect(style.focalLabel == ParameterScale.formatFocal(lens.equivalentFocalLength35mm))
            #expect(style.maxApertureLabel == ParameterScale.formatAperture(lens.defaultAperture))
            #expect(style.displayTitle == "\(style.shortName) · \(style.focalLabel) · \(style.maxApertureLabel)")

            // Global uniqueness is stronger than per-focal uniqueness: every title is distinct.
            #expect(allTitles.insert(style.displayTitle).inserted, "duplicate lens title \(style.displayTitle)")

            let focalKey = Int(lens.equivalentFocalLength35mm.rounded())
            titlesByRoundedFocal[focalKey, default: []].append(style.displayTitle)

            for hex in [style.bodyHex, style.ringHex, style.accentHex] {
                #expect(Self.isValidHex(hex), "invalid hex \(hex) on \(lens.id)")
            }

            // Every bundled lens must belong to one of the explicit barrel classes.
            #expect(LensBarrelStyle.BarrelClass.allCases.contains(style.barrelClass))
        }

        // Duplicate focal lengths (28mm, 35mm, 50mm/51mm, 85mm) never share a display label.
        for (focal, titles) in titlesByRoundedFocal where titles.count > 1 {
            #expect(
                Set(titles).count == titles.count,
                "duplicate display label among \(focal)mm lenses: \(titles)"
            )
        }
        #expect((titlesByRoundedFocal[28]?.count ?? 0) >= 2)
        #expect((titlesByRoundedFocal[35]?.count ?? 0) >= 2)
        #expect((titlesByRoundedFocal[50]?.count ?? 0) >= 2)
        #expect((titlesByRoundedFocal[85]?.count ?? 0) >= 2)

        #expect(LensBarrelStyle.validShortNames.count == 30)
        #expect(LensBarrelStyle.style(for: nil) == LensBarrelStyle.defaultStyle)

        // Distinct barrel-class styling exists across the catalog.
        let classes = Set(lenses.map { LensBarrelStyle.style(for: $0).barrelClass })
        #expect(classes.count >= 5, "expected multiple distinct barrel classes, got \(classes.count)")

        // Example disambiguation: duplicate 28mm / ~50mm lenses keep distinct names.
        let q28 = try #require(lenses.first { $0.id == "leica_q_28_f17" })
        let summilux = try #require(lenses.first { $0.id == "leica_summilux_28_f17_patent" })
        #expect(LensBarrelStyle.style(for: q28).shortName != LensBarrelStyle.style(for: summilux).shortName)
        let elcan = try #require(lenses.first { $0.id == "leica_elcan_50_f2" })
        let planar = try #require(lenses.first { $0.id == "zeiss_planar_50_f14" })
        #expect(LensBarrelStyle.style(for: elcan).displayTitle != LensBarrelStyle.style(for: planar).displayTitle)
    }

    // MARK: - 3. Signature presets reference bundled catalog entries

    @Test("Built-in signature presets reference valid bundled lens and film stock ids")
    func signaturePresetsReferenceBundledCatalog() {
        let lensIDs = Set(LensProfileLoader.loadAllCatalog(from: .main).map(\.id))
        let stockIDs = Set(FilmStockLoader.loadCatalog(from: .main).map(\.id))
        #expect(PresetsPanel.signatureLooks.count >= 6)
        #expect(Set(PresetsPanel.signatureLooks.map(\.id)).count == PresetsPanel.signatureLooks.count)
        for look in PresetsPanel.signatureLooks {
            #expect(lensIDs.contains(look.lensId), "preset \(look.id) references missing lens \(look.lensId)")
            #expect(stockIDs.contains(look.stockId), "preset \(look.id) references missing stock \(look.stockId)")
            #expect(!look.name.isEmpty)
        }
    }

    // MARK: - Helpers

    private static func isValidHex(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        return trimmed.count == 6 && UInt64(trimmed, radix: 16) != nil
    }
}
