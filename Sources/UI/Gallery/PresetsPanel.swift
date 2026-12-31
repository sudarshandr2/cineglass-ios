import SwiftUI

/// Gallery Photo Mode `Looks` tab: clean matte preset cards (built-in signature lens + film
/// pairings plus the user's saved recipes) with a compact lens · stock readout, above a compact
/// "save current look" row. Zero glass chrome, zero barrel/canister cartoons.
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
    @State private var showsDescribeLook = false
    @State private var describePrompt = ""
    @State private var describeError: String?
    @State private var isDirecting = false
    @State private var describeTask: Task<Void, Never>?

    private let cardWidth: CGFloat = 148
    private let cardHeight: CGFloat = 82

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            saveRow
            describeLookRow
            presetCards
        }
        .sheet(isPresented: $showsDescribeLook, onDismiss: {
            describeTask?.cancel()
            describeTask = nil
            isDirecting = false
        }) {
            describeLookSheet
                .presentationDetents([.medium, .large])
                .presentationBackground(ThemeTokens.chassis)
        }
        .onDisappear {
            describeTask?.cancel()
            describeTask = nil
        }
    }

    // MARK: - Describe a Look (Stage 12B)

    private var describeLookRow: some View {
        Button {
            describeError = nil
            showsDescribeLook = true
        } label: {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Image(systemName: "text.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                    .accessibilityHidden(true)
                Text("DESCRIBE LOOK")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("rainy neon night…")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Describe a look")
        .accessibilityHint("Describe a scene in words to set film, lens, and tone.")
    }

    private var describeLookSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
                HStack {
                    Text("DESCRIBE A LOOK")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(ThemeTokens.signalAmber)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button("Cancel") {
                        describeTask?.cancel()
                        describeTask = nil
                        isDirecting = false
                        showsDescribeLook = false
                    }
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .frame(minWidth: 64, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .buttonStyle(CineGlassPressStyle())
                }
                TextField("rainy neon night, green shadows, heavy halation", text: $describePrompt)
                    .font(.system(.footnote, weight: .regular))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { applyDescribeLook() }
                    .padding(.horizontal, ThemeTokens.Spacing.md)
                    .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                    .background(
                        ThemeTokens.tactileKey,
                        in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
                    )
                    .accessibilityLabel("Look description")
                Text("Try “bright editorial pastel portrait” or “high contrast gritty B&W street”.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.graphite)
                    .fixedSize(horizontal: false, vertical: true)
                if let describeError {
                    Text(describeError)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.instrumentRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: applyDescribeLook) {
                    Text(isDirecting ? "DIRECTING…" : "APPLY LOOK")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(describePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ThemeTokens.graphite : ThemeTokens.chassis)
                        .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                        .background(
                            describePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ThemeTokens.tactileKey : ThemeTokens.signalAmber,
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .disabled(isDirecting || describePrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Apply described look")
            }
            .padding(ThemeTokens.Spacing.lg)
            .frame(maxWidth: 420, alignment: .topLeading)
        }
        .background(ThemeTokens.recessedWell, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
        .preferredColorScheme(.dark)
    }

    private func applyDescribeLook() {
        let prompt = describePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isDirecting else { return }
        isDirecting = true
        describeError = nil
        describeTask?.cancel()
        describeTask = Task { @MainActor in
            let look = await LookDirectorEngine.direct(prompt: prompt)
            guard !Task.isCancelled else { return }
            isDirecting = false
            guard let look else {
                describeError = "Couldn't interpret that look. Try different words."
                return
            }
            darkroom.applyDirectedLook(look)
            showsDescribeLook = false
        }
    }

    // MARK: - Save current look (compact row)

    private var canSave: Bool {
        !recipeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var saveRow: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            TextField("Name this look", text: $recipeName)
                .font(.system(.footnote, weight: .regular))
                .foregroundStyle(ThemeTokens.boneWhite)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { save() }
                .padding(.horizontal, ThemeTokens.Spacing.md)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    ThemeTokens.tactileKey,
                    in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
                )
                .accessibilityLabel("New recipe name")

            Button {
                darkroom.copyLookToClipboard()
            } label: {
                Text("COPY LOOK")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, ThemeTokens.Spacing.sm)
                    .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                    .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey)
                    .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Copy current look")
            .accessibilityHint("Copies film, lens, aspect, and tone for Batch Edit.")

            Button(action: save) {
                Text(isSaving ? "SAVING" : "SAVE LOOK")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(canSave && !isSaving ? ThemeTokens.chassis : ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, ThemeTokens.Spacing.md)
                    .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                    .background(
                        canSave && !isSaving ? ThemeTokens.signalAmber : ThemeTokens.tactileKey,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!canSave || isSaving)
            .accessibilityLabel("Save current look as a recipe")
        }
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

    // MARK: - Horizontal matte preset cards

    private var presetCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                ForEach(Self.signatureLooks) { look in
                    signatureCard(look)
                }
                ForEach(darkroom.recipes) { recipe in
                    recipeCard(recipe)
                }
            }
            .padding(.vertical, 1)
            .padding(.horizontal, 1)
        }
        .frame(height: cardHeight + 2)
        .scrollBounceBehavior(.basedOnSize)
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
        let keyHex = stock.flatMap { FilmStockCardSpec.spec(for: $0).keyHex }
        return Button {
            apply(look)
        } label: {
            presetCardBody(
                title: look.name,
                caption: caption,
                keyHex: keyHex,
                isActive: isActive,
                showsDelete: false
            )
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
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
        let keyHex = stock.flatMap { FilmStockCardSpec.spec(for: $0).keyHex }
        return ZStack(alignment: .bottomTrailing) {
            Button {
                darkroom.applyRecipe(recipe)
                darkroom.haptics.play(.lensDetent)
            } label: {
                presetCardBody(
                    title: recipe.name,
                    caption: caption,
                    keyHex: keyHex,
                    isActive: isActive,
                    showsDelete: true
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Apply recipe \(recipe.name)")
            .accessibilityValue("\(caption). \(isActive ? "Active" : "Tap to apply")")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])

            Button(role: .destructive) {
                Task { await darkroom.deleteRecipe(recipe) }
            } label: {
                Image(systemName: "trash")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ThemeTokens.graphite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Delete recipe \(recipe.name)")
        }
    }

    private func presetCardBody(
        title: String,
        caption: String,
        keyHex: String?,
        isActive: Bool,
        showsDelete: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(keyHex.map { ThemeTokens.hex($0) } ?? ThemeTokens.dimGraphite)
                .frame(height: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
                Text(title)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.trailing, showsDelete ? 22 : 0)
                Text(caption)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .padding(.top, ThemeTokens.Spacing.sm)
            .padding(.bottom, ThemeTokens.Spacing.md)
            Spacer(minLength: 0)
        }
        .frame(width: cardWidth, height: cardHeight, alignment: .topLeading)
        .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey, isActive: isActive)
        .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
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
