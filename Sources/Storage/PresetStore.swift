import Foundation

/// Errors thrown by `PresetStore`.
enum PresetStoreError: Error, LocalizedError, Sendable, Equatable {
    case emptyName
    case nameTooLong
    case recipeLimitReached(Int)
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .emptyName: "Give the recipe a name first."
        case .nameTooLong: "Recipe names are limited to \(PresetStore.maxRecipeNameLength) characters."
        case .recipeLimitReached(let limit): "Recipe limit reached (\(limit)). Delete a recipe first."
        case .storageFailed(let detail): "Recipe storage failed: \(detail)"
        }
    }
}

/// Actor persisting custom CineGlass Darkroom recipes as JSON at
/// `Application Support/Presets/recipes.json`.
///
/// Saving a recipe whose name already exists (case-insensitive) updates that recipe in place,
/// keeping its `id` and `createdAt`. All writes are atomic.
actor PresetStore {
    static let shared = PresetStore()
    static let recipesFileName = "recipes.json"
    static let maxRecipeNameLength = 48
    static let maxRecipes = 100

    private let fileManager: FileManager
    let directory: URL
    private var cache: [CineGlassRecipe]?

    init(rootDirectory: URL? = nil) {
        self.fileManager = FileManager.default
        self.directory = rootDirectory ?? Self.defaultDirectory()
        self.cache = nil
    }

    /// `Application Support/Presets/`.
    nonisolated static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("Presets", isDirectory: true)
    }

    /// `Application Support/Presets/recipes.json`.
    nonisolated var fileURL: URL {
        directory.appendingPathComponent(Self.recipesFileName)
    }

    /// All saved recipes, oldest first.
    func listRecipes() -> [CineGlassRecipe] {
        loadRecipes().sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    func recipe(id: UUID) -> CineGlassRecipe? {
        loadRecipes().first { $0.id == id }
    }

    /// Creates a recipe, or updates the existing recipe with the same name (case-insensitive).
    @discardableResult
    func saveRecipe(
        name: String,
        lensId: String,
        aperture: Double,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        hairMatteEnabled: Bool? = nil,
        mistDensity: Float? = nil,
        mistStartMeters: Float? = nil,
        mistWarmth: Float? = nil,
        tiltStrength: Float? = nil,
        tiltAxisDegrees: Float? = nil,
        hdrGainMapEnabled: Bool? = nil
    ) throws -> CineGlassRecipe {
        let trimmed = try Self.validatedName(name)
        var recipes = loadRecipes()
        let now = Date()
        let clampedAperture = Self.clampedAperture(aperture)
        if let index = recipes.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            recipes[index].name = trimmed
            recipes[index].lensId = lensId
            recipes[index].aperture = clampedAperture
            recipes[index].filmStockId = filmStockId
            recipes[index].labTimingOverrides = labTimingOverrides
            recipes[index].pipelineMode = pipelineMode
            recipes[index].hairMatteEnabled = hairMatteEnabled
            recipes[index].mistDensity = mistDensity
            recipes[index].mistStartMeters = mistStartMeters
            recipes[index].mistWarmth = mistWarmth
            recipes[index].tiltStrength = tiltStrength
            recipes[index].tiltAxisDegrees = tiltAxisDegrees
            recipes[index].hdrGainMapEnabled = hdrGainMapEnabled
            recipes[index].updatedAt = now
            try persist(recipes)
            return recipes[index]
        }
        guard recipes.count < Self.maxRecipes else {
            throw PresetStoreError.recipeLimitReached(Self.maxRecipes)
        }
        let recipe = CineGlassRecipe(
            name: trimmed,
            lensId: lensId,
            aperture: clampedAperture,
            filmStockId: filmStockId,
            labTimingOverrides: labTimingOverrides,
            pipelineMode: pipelineMode,
            createdAt: now,
            hairMatteEnabled: hairMatteEnabled,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            tiltStrength: tiltStrength,
            tiltAxisDegrees: tiltAxisDegrees,
            hdrGainMapEnabled: hdrGainMapEnabled
        )
        recipes.append(recipe)
        try persist(recipes)
        return recipe
    }

    /// Saves a pre-built `CineGlassRecipe` (name-keyed upsert).
    @discardableResult
    func save(_ recipe: CineGlassRecipe) throws -> CineGlassRecipe {
        try saveRecipe(
            name: recipe.name,
            lensId: recipe.lensId,
            aperture: recipe.aperture,
            filmStockId: recipe.filmStockId,
            labTimingOverrides: recipe.labTimingOverrides,
            pipelineMode: recipe.pipelineMode,
            hairMatteEnabled: recipe.hairMatteEnabled,
            mistDensity: recipe.mistDensity,
            mistStartMeters: recipe.mistStartMeters,
            mistWarmth: recipe.mistWarmth,
            tiltStrength: recipe.tiltStrength,
            tiltAxisDegrees: recipe.tiltAxisDegrees,
            hdrGainMapEnabled: recipe.hdrGainMapEnabled
        )
    }

    /// Deletes a recipe by id. Returns `true` when a recipe was removed.
    @discardableResult
    func deleteRecipe(id: UUID) throws -> Bool {
        var recipes = loadRecipes()
        let before = recipes.count
        recipes.removeAll { $0.id == id }
        guard recipes.count != before else { return false }
        try persist(recipes)
        return true
    }

    /// Removes every saved recipe.
    func deleteAllRecipes() throws {
        try persist([])
    }

    // MARK: - Validation

    static func validatedName(_ name: String) throws -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PresetStoreError.emptyName }
        guard trimmed.count <= maxRecipeNameLength else {
            throw PresetStoreError.nameTooLong
        }
        return trimmed
    }

    static func clampedAperture(_ aperture: Double) -> Double {
        guard aperture.isFinite else { return 2.8 }
        return min(max(aperture, 0.95), 16.0)
    }

    // MARK: - Disk

    private func loadRecipes() -> [CineGlassRecipe] {
        if let cache {
            return cache
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            cache = []
            return []
        }
        let decoded = (try? JSONDecoder().decode([CineGlassRecipe].self, from: data)) ?? []
        cache = decoded
        return decoded
    }

    private func persist(_ recipes: [CineGlassRecipe]) throws {
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(recipes)
            try data.write(to: fileURL, options: .atomic)
            cache = recipes
        } catch {
            throw PresetStoreError.storageFailed(error.localizedDescription)
        }
    }
}
