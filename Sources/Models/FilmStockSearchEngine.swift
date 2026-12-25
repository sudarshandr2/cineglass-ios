import Foundation

/// Facet chips for the Stage 9B smart film stock picker.
enum FilmStockFacet: String, CaseIterable, Sendable, Hashable, Identifiable {
    case all
    case kodak
    case fujifilm
    case cinema
    case slideE6
    case blackAndWhite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .kodak: "Kodak"
        case .fujifilm: "Fujifilm"
        case .cinema: "Cinema"
        case .slideE6: "Slide E-6"
        case .blackAndWhite: "B&W"
        }
    }
}

/// One ranked film stock search result.
struct FilmStockSearchHit: Sendable, Equatable {
    let profile: FilmStockProfile
    let score: Int
    let matchedFields: [String]
}

/// Live scene context used by the light-aware stock recommender (`EV100` + illuminant Kelvin).
struct FilmStockSceneContext: Sendable, Equatable {
    let ev100: Double
    let kelvin: Double

    init(ev100: Double, kelvin: Double) {
        self.ev100 = ev100.isFinite ? ev100 : 9.0
        self.kelvin = kelvin.isFinite && kelvin > 0 ? kelvin : 5500.0
    }
}

/// Scene-aware film recommendation with a human-readable reason.
struct FilmStockRecommendation: Sendable, Equatable {
    let profile: FilmStockProfile
    let score: Double
    let reason: String
}

/// Stage 9B smart film search & discovery.
///
/// Weighted multi-field ranking (higher is better):
/// * `+100` exact short-code / prefix match (`"portra"`, `"800t"`, `"hp5"`, `"trix"`, …)
/// * `+60` Damerau-Levenshtein typo-tolerant fuzzy match (`editDistance <= 2`)
/// * `+40` semantic tag / brand / process / ISO / colour-balance match
///
/// Facets: All, Kodak, Fujifilm, Cinema, Slide E-6, B&W. The light-aware recommender ranks stocks
/// for a live `(ev100, kelvin)` scene.
enum FilmStockSearchEngine {
    static let exactPrefixBonus = 100
    static let fuzzyBonus = 60
    static let semanticBonus = 40
    static let fuzzyMaxDistance = 2

    // MARK: - Damerau-Levenshtein (optimal string alignment)

    /// Damerau-Levenshtein edit distance with adjacent transpositions counted as one edit.
    static func damerauLevenshtein(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        let n = a.count
        let m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        var d = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { d[i][0] = i }
        for j in 0...m { d[0][j] = j }
        for i in 1...n {
            for j in 1...m {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var best = min(d[i - 1][j] + 1, min(d[i][j - 1] + 1, d[i - 1][j - 1] + cost))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    best = min(best, d[i - 2][j - 2] + 1)
                }
                d[i][j] = best
            }
        }
        return d[n][m]
    }

    // MARK: - Facets

    /// `true` when a stock belongs to the given discovery facet.
    static func matches(_ stock: FilmStockProfile, facet: FilmStockFacet) -> Bool {
        switch facet {
        case .all:
            return true
        case .kodak:
            return stock.resolvedBrand.lowercased().contains("kodak")
        case .fujifilm:
            let brand = stock.resolvedBrand.lowercased()
            return brand.contains("fuji")
        case .cinema:
            if stock.resolvedCategory == .cinemaNegative { return true }
            let tags = stock.resolvedTags.map { $0.lowercased() }
            return tags.contains("cinema") || tags.contains("motion-picture")
        case .slideE6:
            return stock.resolvedProcessType == .e6Slide
        case .blackAndWhite:
            return stock.resolvedProcessType == .blackAndWhite
        }
    }

    // MARK: - Ranking

    /// Normalized lowercase alphanumeric tokens of a query.
    static func normalizedTokens(_ query: String) -> [String] {
        var lower = query.lowercased()
        // Common film shorthand: "b&w" / "b/w" -> "bw".
        lower = lower.replacingOccurrences(of: "b&w", with: "bw")
        lower = lower.replacingOccurrences(of: "b/w", with: "bw")
        return lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private struct StockVocabulary {
        let id: String
        let shortCode: String
        let displayName: String
        let brand: String
        let badge: String
        let tagline: String
        let tags: [String]
        /// Individual alphanumeric words of every tag (`"black-and-white"` -> `black`, `and`, `white`).
        let tagWords: [String]
        let processWords: [String]
        let isoWord: String

        init(stock: FilmStockProfile) {
            id = stock.id.lowercased()
            shortCode = stock.resolvedShortCode.lowercased()
            displayName = stock.displayName.lowercased()
            brand = stock.resolvedBrand.lowercased()
            badge = stock.shortBadge.lowercased()
            tagline = stock.tagline?.lowercased() ?? ""
            tags = stock.resolvedTags.map { $0.lowercased() }
            let splitTags = tags.flatMap { tag in
                tag.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            }
            tagWords = Array(Set(splitTags))
            let process = stock.resolvedProcessType
            var words = [process.rawValue.lowercased(), process.displayName.lowercased()]
            switch process {
            case .colorNegative: words += ["negative", "c41", "ecn2", "colour", "color"]
            case .e6Slide: words += ["slide", "reversal", "e6", "transparency", "chrome"]
            case .blackAndWhite: words += ["bw", "blackandwhite", "monochrome", "silver"]
            }
            words += stock.resolvedCategory.displayName.lowercased().split(separator: " ").map(String.init)
            words += splitTags
            if stock.resolvedTags.contains(where: { $0.lowercased().contains("cinema") }) {
                words += ["cinema", "motionpicture", "motion", "picture"]
            }
            processWords = Array(Set(words))
            isoWord = String(Int(stock.resolvedISO.rounded()))
        }

        var fuzzyTargets: [String] {
            var words: [String] = [brand, shortCode]
            words += shortCode.split(separator: " ").map(String.init)
            words += displayName.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            words += tagWords
            words += badge.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            return Array(Set(words.filter { $0.count >= 2 }))
        }
    }

    /// Scores one stock against a raw query string. Returns `nil` when nothing matched.
    static func hit(for stock: FilmStockProfile, query: String) -> FilmStockSearchHit? {
        let tokens = normalizedTokens(query)
        guard !tokens.isEmpty else {
            return FilmStockSearchHit(profile: stock, score: 0, matchedFields: [])
        }
        let vocab = StockVocabulary(stock: stock)
        let compactQuery = tokens.joined()
        var total = 0
        var matched: [String] = []

        // Whole-query exact matches (strongest, deterministic).
        if compactQuery == vocab.id.replacingOccurrences(of: "_", with: "") || compactQuery == vocab.shortCode.replacingOccurrences(of: " ", with: "") {
            total += exactPrefixBonus
            matched.append("shortCode")
        }
        if compactQuery.count >= 3 {
            if vocab.displayName.hasPrefix(compactQuery) || vocab.shortCode.replacingOccurrences(of: " ", with: "").hasPrefix(compactQuery) {
                total += exactPrefixBonus
                matched.append("prefix")
            }
        }

        let fuzzyTargets = vocab.fuzzyTargets
        let semanticWords = Set(vocab.tagWords + vocab.processWords + [vocab.brand, vocab.isoWord, vocab.shortCode])

        for token in tokens {
            var tokenScore = 0
            var fields: [String] = []
            let compactToken = token.lowercased()

            // (a) Exact / prefix short-code, brand, id, display-name word matches: +100.
            let prefixTargets: [String] = [vocab.shortCode, vocab.shortCode.replacingOccurrences(of: " ", with: "")]
                + vocab.shortCode.split(separator: " ").map(String.init)
                + [vocab.id, vocab.id.replacingOccurrences(of: "_", with: "")]
                + vocab.displayName.components(separatedBy: CharacterSet.alphanumerics.inverted)
                + [vocab.brand]
            if prefixTargets.contains(where: { target in
                !target.isEmpty && (target == compactToken || target.hasPrefix(compactToken) || compactToken.hasPrefix(target) && target.count >= 3)
            }) {
                tokenScore = exactPrefixBonus
                fields.append("prefix")
            }

            // (b) Damerau-Levenshtein typo tolerance: distance <= 2 → +60 (best when no exact hit).
            if tokenScore < exactPrefixBonus, token.count >= 3,
               token.contains(where: { !$0.isNumber }) {
                var bestDistance = Int.max
                for target in fuzzyTargets where abs(target.count - token.count) <= fuzzyMaxDistance {
                    let distance = damerauLevenshtein(token, target)
                    if distance < bestDistance { bestDistance = distance }
                }
                // Also test the compact query against the short code (handles "portr400" style typos).
                let compactShort = vocab.shortCode.replacingOccurrences(of: " ", with: "")
                if abs(compactShort.count - compactToken.count) <= fuzzyMaxDistance {
                    bestDistance = min(bestDistance, damerauLevenshtein(compactToken, compactShort))
                }
                // Exact (distance 0) hits are semantic matches, handled below with +40; the fuzzy
                // bonus is reserved for genuine typos (1...2 edits).
                if bestDistance >= 1 && bestDistance <= fuzzyMaxDistance {
                    tokenScore = max(tokenScore, fuzzyBonus)
                    fields.append("fuzzy(\(bestDistance))")
                }
            }

            // (c) Semantic tag / brand / process / ISO / colour-balance: +40.
            var semanticMatched = false
            if semanticWords.contains(token) {
                semanticMatched = true
            } else if vocab.tagWords.contains(where: { $0.hasPrefix(token) || (token.hasPrefix($0) && $0.count >= 3) }) {
                semanticMatched = true
            } else if vocab.processWords.contains(where: { $0.hasPrefix(token) }) {
                semanticMatched = true
            } else if token == vocab.isoWord || (vocab.shortCode.contains(token) && token.count >= 2 && token.allSatisfy({ $0.isNumber })) {
                semanticMatched = true
            } else if token == "tungsten", stock.resolvedColorBalanceKelvin <= 3800 {
                semanticMatched = true
            } else if token == "daylight", stock.resolvedColorBalanceKelvin >= 5000 {
                semanticMatched = true
            } else if token == "iso", Int(stock.resolvedISO.rounded()) > 0 {
                semanticMatched = true
            }
            if semanticMatched {
                tokenScore = max(tokenScore, semanticBonus)
                fields.append("semantic")
            }

            if tokenScore > 0 {
                total += tokenScore
                matched.append(contentsOf: fields)
            }
        }

        guard total > 0 else { return nil }
        return FilmStockSearchHit(profile: stock, score: total, matchedFields: Array(Set(matched)).sorted())
    }

    /// Ranked search across the catalog with optional facet filter. Deterministic order:
    /// score descending, then identifier ascending.
    static func search(
        _ query: String,
        in stocks: [FilmStockProfile],
        facet: FilmStockFacet = .all
    ) -> [FilmStockSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = stocks.filter { matches($0, facet: facet) }
        if trimmed.isEmpty {
            return pool
                .map { FilmStockSearchHit(profile: $0, score: 0, matchedFields: []) }
                .sorted { $0.profile.id < $1.profile.id }
        }
        return pool
            .compactMap { hit(for: $0, query: trimmed) }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.profile.id < rhs.profile.id
            }
    }

    // MARK: - Scene-aware recommendation

    /// Ideal ISO for a scene `EV100`: dark scenes want fast stocks, bright sun wants slow
    /// fine-grain stocks — `ISO ≈ 100 · 2^((10 - EV100) · 0.5)`, clamped `50...800`
    /// (EV100 4 -> 800, EV100 9 -> ~141, EV100 13+ -> 50).
    static func idealISO(forEV100 ev100: Double) -> Double {
        let ev = ev100.isFinite ? min(max(ev100, -6.0), 16.0) : 9.0
        let raw = 100.0 * pow(2.0, (10.0 - ev) * 0.5)
        return min(max(raw, 50.0), 800.0)
    }

    /// Ranks stocks for the live scene `(ev100, kelvin)`; returns up to `limit` recommendations.
    static func recommend(
        for context: FilmStockSceneContext,
        in stocks: [FilmStockProfile],
        limit: Int = 3
    ) -> [FilmStockRecommendation] {
        guard limit > 0 else { return [] }
        let targetISO = idealISO(forEV100: context.ev100)
        let sceneKelvin = context.kelvin
        let scored: [FilmStockRecommendation] = stocks.map { stock in
            let iso = stock.resolvedISO
            let isoPenalty = abs(log2(iso / targetISO)) * 16.0
            let stockKelvin = stock.resolvedColorBalanceKelvin
            let kelvinMismatch = abs(log2(stockKelvin / sceneKelvin))
            let kelvinPenalty = kelvinMismatch * 24.0
            // Fine grain bonus for bright scenes, grain bonus for murky scenes; deterministic tiebreak.
            let grainSigma = stock.grain.sigmaRGB.reduce(0, +) / 3.0
            let brightBonus = context.ev100 >= 11 ? max(0.0, 0.008 - grainSigma) * 900.0 : 0.0
            let lowLightGrainLeeway = context.ev100 <= 6 ? max(0.0, grainSigma - 0.006) * 220.0 : 0.0
            let score = 100.0 - isoPenalty - kelvinPenalty + brightBonus + lowLightGrainLeeway
            let lightWord: String
            if context.ev100 <= 6 { lightWord = "low light" }
            else if context.ev100 >= 11 { lightWord = "bright sun" }
            else { lightWord = "available light" }
            let isoPart = "ISO \(Int(iso.rounded())) for EV \(Int(context.ev100.rounded())) \(lightWord)"
            let kelvinPart: String
            if kelvinMismatch <= 0.12 {
                if stockKelvin <= 3800 {
                    kelvinPart = "tungsten \(Int(stockKelvin.rounded()))K balanced for \(Int(sceneKelvin.rounded()))K scene"
                } else {
                    kelvinPart = "\(Int(stockKelvin.rounded()))K balanced for \(Int(sceneKelvin.rounded()))K scene"
                }
            } else if stockKelvin <= 3800 {
                kelvinPart = "tungsten \(Int(stockKelvin.rounded()))K stock for warm \(Int(sceneKelvin.rounded()))K light"
            } else {
                kelvinPart = "daylight \(Int(stockKelvin.rounded()))K stock for \(Int(sceneKelvin.rounded()))K scene"
            }
            return FilmStockRecommendation(profile: stock, score: score, reason: "\(isoPart) · \(kelvinPart)")
        }
        return scored.sorted { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
            return lhs.profile.id < rhs.profile.id
        }.prefix(limit).map { $0 }
    }
}
