import Foundation

/// A saved Darkroom look: lens, virtual aperture, film stock, Film Lab overrides, and pipeline mode.
/// Persisted as JSON inside `Application Support/Presets/recipes.json` by `PresetStore`.
struct CineGlassRecipe: Sendable, Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var lensId: String
    var aperture: Double
    var filmStockId: String
    var labTimingOverrides: LabTimingOverrides
    var pipelineMode: PipelineMode
    var createdAt: Date
    var updatedAt: Date
    /// Stage 13A optional recipe fields (nil for legacy recipes -> neutral defaults).
    var hairMatteEnabled: Bool?
    var mistDensity: Float?
    var mistStartMeters: Float?
    var mistWarmth: Float?
    var tiltStrength: Float?
    var tiltAxisDegrees: Float?
    var hdrGainMapEnabled: Bool?

    init(
        id: UUID = UUID(),
        name: String,
        lensId: String,
        aperture: Double,
        filmStockId: String,
        labTimingOverrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineMode: PipelineMode = .cinemaFull,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        hairMatteEnabled: Bool? = nil,
        mistDensity: Float? = nil,
        mistStartMeters: Float? = nil,
        mistWarmth: Float? = nil,
        tiltStrength: Float? = nil,
        tiltAxisDegrees: Float? = nil,
        hdrGainMapEnabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.lensId = lensId
        self.aperture = aperture
        self.filmStockId = filmStockId
        self.labTimingOverrides = labTimingOverrides
        self.pipelineMode = pipelineMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.hairMatteEnabled = hairMatteEnabled
        self.mistDensity = mistDensity
        self.mistStartMeters = mistStartMeters
        self.mistWarmth = mistWarmth
        self.tiltStrength = tiltStrength
        self.tiltAxisDegrees = tiltAxisDegrees
        self.hdrGainMapEnabled = hdrGainMapEnabled
    }
}
