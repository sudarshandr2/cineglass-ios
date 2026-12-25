import SwiftUI

/// Recipes tab: save the current lens / aperture / film stock / Film Lab / pipeline look as a
/// named `CineGlassRecipe` (persisted by `PresetStore`), and apply or delete saved recipes.
struct RecipesPanel: View {
    @Bindable var darkroom: DarkroomState
    @State private var recipeName = ""
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
            saveRow

            if darkroom.recipes.isEmpty {
                Text("No saved recipes yet. Dial in a lens, aperture, film stock and Film Lab look, then save it here for one-tap recall on any capture or imported photo.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
                    Text("SAVED RECIPES · \(darkroom.recipes.count)")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(darkroom.recipes) { recipe in
                        recipeRow(recipe)
                    }
                }
            }
        }
    }

    // MARK: - Save current look

    private var saveRow: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            Text("SAVE CURRENT LOOK")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: ThemeTokens.Spacing.sm) {
                TextField("Recipe name", text: $recipeName)
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { save() }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 46)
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
                    Text(isSaving ? "Saving…" : "Save")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .foregroundStyle(ThemeTokens.obsidian)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 46)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(CineGlassPressStyle())
                .disabled(canSave == false || isSaving)
                .opacity(canSave && !isSaving ? 1 : 0.45)
                .accessibilityLabel("Save current look as a recipe")
            }
            Text("Saving with an existing name updates that recipe in place. Recipes store lens, virtual aperture, film stock, Film Lab overrides, and pipeline mode.")
                .font(.caption)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - Recipe rows

    private func recipeRow(_ recipe: CineGlassRecipe) -> some View {
        let lensName = darkroom.lenses.first(where: { $0.id == recipe.lensId })?.dialName ?? recipe.lensId
        let stockName = darkroom.filmStocks.first(where: { $0.id == recipe.filmStockId })?.shortBadge ?? recipe.filmStockId
        let summary = "\(lensName) · \(ParameterScale.formatAperture(recipe.aperture)) · \(stockName) · \(recipe.pipelineMode.displayName)"
        return HStack(spacing: ThemeTokens.Spacing.xs) {
            Button {
                darkroom.applyRecipe(recipe)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(recipe.name)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(summary)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Apply recipe \(recipe.name)")
            .accessibilityValue(summary)
            .accessibilityHint("Applies this lens, aperture, film stock, Film Lab timing and pipeline mode")

            Button(role: .destructive) {
                Task { await darkroom.deleteRecipe(recipe) }
            } label: {
                Image(systemName: "trash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.danger)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Delete recipe \(recipe.name)")
        }
        .padding(.leading, ThemeTokens.Spacing.md)
        .padding(.trailing, ThemeTokens.Spacing.xxs)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }
}
