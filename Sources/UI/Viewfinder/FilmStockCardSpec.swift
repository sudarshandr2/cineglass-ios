import SwiftUI

/// Compact Rams film index presentation derived deterministically from a `FilmStockProfile`:
/// bold tabular stock code (`500T`, `250D`, `400`, `800T`, `TRI-X`), quiet subtitle (`2383`,
/// `3513`, `PORTRA`, `C-41`, `B&W`), the 4 pt signature color-key bar hex, and the 3-segment
/// accent-bar hexes used on the FILM instrument tile. Pure value type so it is unit-testable.
struct FilmStockCardSpec: Equatable, Sendable {
    /// Bold tabular stock code shown on the card / tile (`500T`, `400`, `TRI-X`, `None`).
    let code: String
    /// Quiet subtitle (`2383`, `3513`, `PORTRA`, `C-41`, `B&W`); empty for `None`.
    let subtitle: String
    /// Signature color-key bar hex for the card top bar (`nil` for `None`).
    let keyHex: String?
    /// Three signature hexes for the FILM tile accent bar (accent, label, body); empty for `None`.
    let tileKeyHexes: [String]

    /// Explicit `Film: None` bypass card.
    static let none = FilmStockCardSpec(code: "None", subtitle: "", keyHex: nil, tileKeyHexes: [])

    /// Compact value used by the FILM tile (`500T · 2383` or `None`).
    var tileValue: String {
        subtitle.isEmpty ? code : "\(code) · \(subtitle)"
    }

    /// Explicit, unique `(code, subtitle)` labels for all 23 catalog stocks. The subtitle carries
    /// the format/process qualifier where needed (`100F E-6`, `50 E-6`, `400 B&W`, `200 C-41`)
    /// so no two cards ever collide (e.g. Provia vs Astia `100F`, Tri-X vs HP5 `400`).
    private static let explicitLabels: [String: (code: String, subtitle: String)] = [
        "archival_faded_print": ("FADED", "2383"),
        "cinestill_400d": ("400D", "C-41"),
        "cinestill_800t": ("800T", "C-41"),
        "fuji_acros_100": ("ACROS", "100 B&W"),
        "fuji_astia_soft": ("ASTIA", "100F E-6"),
        "fuji_classic_chrome": ("C.CHRM", "C-41"),
        "fuji_classic_neg": ("C.NEG", "C-41"),
        "fuji_pro_400h": ("400H", "C-41"),
        "fuji_provia_100f": ("PROVIA", "100F E-6"),
        "fuji_reala_ace": ("REALA", "C-41"),
        "fuji_velvia_50": ("VELVIA", "50 E-6"),
        "ilford_hp5_400": ("HP5", "400 B&W"),
        "kodak_ektar_100": ("EKTAR", "100 C-41"),
        "kodak_gold_200": ("GOLD", "200 C-41"),
        "kodak_portra_160": ("160", "PORTRA"),
        "kodak_portra_400": ("400", "PORTRA"),
        "kodak_portra_800": ("800", "PORTRA"),
        "kodak_trix_400": ("TRI-X", "400 B&W"),
        "kodak_ultramax_400": ("MAX", "400 C-41"),
        "kodak_vision3_50d_2383": ("50D", "2383"),
        "vision3_250d_2383": ("250D", "2383"),
        "vision3_500t_2383": ("500T", "2383"),
        "vision3_500t_3513": ("500T", "3513")
    ]

    /// Deterministic derivation from the stock's canister style + print stock metadata.
    static func spec(for stock: FilmStockProfile) -> FilmStockCardSpec {
        let style = FilmCanisterStyle.style(for: stock)
        let tileKeys = [style.accentHex, style.labelHex, style.bodyHex]
        if let explicit = explicitLabels[stock.id] {
            return FilmStockCardSpec(
                code: explicit.code,
                subtitle: explicit.subtitle,
                keyHex: style.accentHex,
                tileKeyHexes: tileKeys
            )
        }
        let title = style.stockTitle.uppercased()
        let tokens = title.split(separator: " ").map(String.init)
        let badge = style.processBadge
        let printNumber = digits(in: stock.printStock.name)

        let code: String
        let subtitle: String

        if badge == "ECN-2" {
            // Cinema negative (Vision3): code from the stock-speed token (`500T`, `250D`, `50D`),
            // subtitle from the print stock (`2383`, `3513`).
            code = tokens.first(where: isCinemaSpeedToken) ?? tokens.last ?? stock.resolvedShortCode
            subtitle = printNumber.isEmpty ? "CINEMA" : printNumber
        } else if title.contains("FADED") {
            code = "FADED"
            subtitle = printNumber.isEmpty ? badge : printNumber
        } else if badge == "B&W" {
            code = tokens.first ?? stock.resolvedShortCode
            subtitle = "B&W"
        } else if badge == "E-6" {
            code = tokens.first(where: containsDigit) ?? tokens.last ?? stock.resolvedShortCode
            subtitle = "E-6"
        } else if title.contains("PORTRA") {
            code = tokens.first(where: containsDigit) ?? tokens.last ?? stock.resolvedShortCode
            subtitle = "PORTRA"
        } else {
            code = tokens.first(where: containsDigit) ?? tokens.last ?? stock.resolvedShortCode
            subtitle = badge
        }

        let resolvedCode = code.isEmpty ? stock.resolvedShortCode.uppercased() : code.uppercased()
        let resolvedSubtitle = subtitle.isEmpty ? badge : subtitle.uppercased()
        return FilmStockCardSpec(
            code: resolvedCode,
            subtitle: resolvedSubtitle,
            keyHex: style.accentHex,
            tileKeyHexes: tileKeys
        )
    }

    private static func containsDigit(_ token: String) -> Bool {
        token.contains(where: \.isNumber)
    }

    private static func isCinemaSpeedToken(_ token: String) -> Bool {
        token.contains(where: \.isNumber) && (token.hasSuffix("T") || token.hasSuffix("D"))
    }

    private static func digits(in text: String) -> String {
        String(text.filter(\.isNumber))
    }
}
