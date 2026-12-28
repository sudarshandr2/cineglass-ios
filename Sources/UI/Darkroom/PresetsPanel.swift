import SwiftUI

/// Darkroom `PRESETS` tab (Stage 9B-Fix-1C): horizontal swipeable combo cards that pair a
/// `LensBarrelIcon` with a corner-badged mini `FilmCanisterIcon`. Includes built-in signature
/// cinema pairings plus the user's saved recipes (with inline delete), above a compact
/// "save current look" row.
struct PresetsPanel: View {
    /// Built-in signature lens + film pairing (applied in one tap).
    struct SignatureLook: Identifiable, Equatable, Sendable {
        let id: String
        let name: String
        let lensId: String
        let stockId: String
        let aperture: Double?
        let pipelineMode: PipelineMode
    }

    /// Deterministic built-in signature pairings across the 26-lens / 23-stock catalog.
    nonisolated static let signatureLooks: [SignatureLook] = [
        SignatureLook(id: "tungsten-noir", name: "Tungsten Noir", lensId: "leica_q_28_f17", stockId: "cinestill_800t", aperture: 1.7, pipelineMode: .cinemaFull),
        SignatureLook(id: "daylight-portrait", name: "Daylight Portrait", lensId: "hc_80_f28", stockId: "kodak_portra_400", aperture: 2.8, pipelineMode: .cinemaFull),
        SignatureLook(id: "velvet-slide", name: "Velvet Slide", lensId: "leica_q3_43_f2", stockId: "fuji_velvia_50", aperture: 2.0, pipelineMode: .cinemaFull),
        SignatureLook(id: "silver-street", name: "Silver Street", lensId: "leica_q_28_f17", stockId: "kodak_trix_400", aperture: 2.8, pipelineMode: .cinemaFull),
        SignatureLook(id: "cinema-50d", name: "Cinema 50D", lensId: "canon_rf_50_f12l", stockId: "kodak_vision3_50d_2383", aperture: 1.2, pipelineMode: .cinemaFull),
        SignatureLook(id: "soft-noon", name: "Soft Noon", lensId: "fujinon_85_f4_sf", stockId: "fuji_pro_400h", aperture: 4.0, pipelineMode: .cinemaFull),
        SignatureLook(id: "noct-800t", name: "Noct 800T", lensId: "nikon_z_58_f095_noct", stockId: "cinestill_800t", aperture: 0.95, pipelineMode: .cinemaFull),
        SignatureLook(id: "optical-study", name: "Optical Study", lensId: "batis_85_f18", stockId: "fuji_velvia_50", aperture: 1.8, pipelineMode: .opticalOnly)
    ]

    @Bindable var darkroom: DarkroomState

    @State private var recipeName = ""
    @State private var isSaving = false

    private let cardWidth: CGFloat = 150
    private let cardHeight: CGFloat = 104

    var body: some View {
        VStack(spacing: 8) {
            saveRow
            presetCards
        }
    }

    // MARK: - Save current look (compact row)

    private var saveRow: some View {
        HStack(spacing: 8) {
            TextField("Name this look", text: $recipeName)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { save() }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(
                    Color.black.opacity(0.42),
                    in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                }
                .accessibilityLabel("New recipe name")

            Button(action: save) {
                Text(isSaving ? "Saving…" : "SAVE LOOK")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.obsidian)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(ThemeTokens.tungstenAmber, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(canSave == false || isSaving)
            .opacity(canSave && !isSaving ? 1 : 0.45)
            .accessibilityLabel("Save current look as a recipe")
        }
    }

    private var canSave: Bool {
        !recipeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let trimmed = recipeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            let saved = await darkroom.saveCurrentRecipe(named: trimmed)
            isSaving = false
            if saved != nil {
                recipeName = ""
            }
        }
    }

    // MARK: - Horizontal combo cards

    private var presetCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.signatureLooks) { look in
                    signatureCard(look)
                }
                ForEach(darkroom.recipes) { recipe in
                    recipeCard(recipe)
                }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 2)
        }
        .frame(height: cardHeight + 4)
    }

    private func signatureCard(_ look: SignatureLook) -> some View {
        let lens = lensProfile(id: look.lensId)
        let stock = stockProfile(id: look.stockId)
        let lensStyle = LensBarrelStyle.style(for: lens)
        let stockStyle = FilmCanisterStyle.style(for: stock)
        let apertureMatches = look.aperture.map { abs(darkroom.aperture - $0) <= 0.051 } ?? true
        let isActive = darkroom.selectedLensId == look.lensId
            && darkroom.selectedFilmStockId == look.stockId
            && darkroom.pipelineMode == look.pipelineMode
            && apertureMatches
        let caption = "\(lensStyle.shortName) · \(stock?.resolvedShortCode ?? stockStyle.stockTitle)"
        return Button {
            apply(look)
        } label: {
            comboCardBody(
                title: look.name,
                caption: caption,
                lensStyle: lensStyle,
                stockStyle: stockStyle,
                isActive: isActive,
                showsDelete: false
            )
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Signature preset \(look.name)")
        .accessibilityValue("\(caption). \(isActive ? "Active" : "Tap to apply")")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private func recipeCard(_ recipe: CineGlassRecipe) -> some View {
        let lens = lensProfile(id: recipe.lensId)
        let stock = stockProfile(id: recipe.filmStockId)
        let lensStyle = LensBarrelStyle.style(for: lens)
        let stockStyle = FilmCanisterStyle.style(for: stock)
        let apertureMatches = abs(darkroom.aperture - recipe.aperture) <= 0.051
        let isActive = darkroom.selectedLensId == recipe.lensId
            && darkroom.selectedFilmStockId == recipe.filmStockId
            && darkroom.pipelineMode == recipe.pipelineMode
            && apertureMatches
        let caption = "\(lensStyle.shortName) · \(stock?.resolvedShortCode ?? stockStyle.stockTitle)"
        return ZStack(alignment: .bottomTrailing) {
            Button {
                darkroom.applyRecipe(recipe)
                darkroom.haptics.play(.lensDetent)
            } label: {
                comboCardBody(
                    title: recipe.name,
                    caption: caption,
                    lensStyle: lensStyle,
                    stockStyle: stockStyle,
                    isActive: isActive,
                    showsDelete: true
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Apply recipe \(recipe.name)")
            .accessibilityValue("\(caption). \(isActive ? "Active" : "Tap to apply")")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])

            Button(role: .destructive) {
                Task { await darkroom.deleteRecipe(recipe) }
            } label: {
                Image(systemName: "trash")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ThemeTokens.danger)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Delete recipe \(recipe.name)")
        }
    }

    private func comboCardBody(
        title: String,
        caption: String,
        lensStyle: LensBarrelStyle,
        stockStyle: FilmCanisterStyle,
        isActive: Bool,
        showsDelete: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 4) {
                LensBarrelIcon(style: lensStyle, size: CGSize(width: 76, height: 34))
                Spacer(minLength: 0)
                FilmCanisterIcon(style: stockStyle, size: 30, mode: .compact)
                    .padding(3)
                    .background(ThemeTokens.obsidian, in: Circle())
                    .overlay {
                        Circle().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.75), lineWidth: 1)
                    }
            }
            Spacer(minLength: 0)
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .padding(.trailing, showsDelete ? 26 : 0)
            Text(caption)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .opacity(0.84)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .padding(.trailing, showsDelete ? 26 : 0)
        }
        .foregroundStyle(isActive ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
        .padding(8)
        .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)
        .background(
            isActive ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.06)),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(
                    isActive ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
    }

    // MARK: - Catalog lookups & apply

    private func lensProfile(id: String) -> LensProfile? {
        darkroom.lensCatalog.first { $0.id == id } ?? darkroom.lenses.first { $0.id == id }
    }

    private func stockProfile(id: String) -> FilmStockProfile? {
        darkroom.filmCatalog.first { $0.id == id } ?? darkroom.filmStocks.first { $0.id == id }
    }

    private func apply(_ look: SignatureLook) {
        guard let lens = lensProfile(id: look.lensId) else { return }
        darkroom.selectLens(lens)
        if let aperture = look.aperture {
            darkroom.setAperture(aperture)
        }
        darkroom.selectFilmStock(id: look.stockId)
        darkroom.setPipelineMode(look.pipelineMode)
        darkroom.haptics.play(.lensDetent)
    }
}
