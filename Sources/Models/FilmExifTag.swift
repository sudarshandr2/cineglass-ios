import Foundation

/// Structured custom EXIF payload written into `kCGImagePropertyExifUserComment`
/// as compact JSON by `PhotoKitSaver` so saved captures carry their optical and
/// film-lab provenance inside Apple Photos.
struct FilmExifTag: Sendable, Codable, Equatable {
    let lensId: String
    let filmStockId: String
    let printStock: String
    let printerLightsRGB: [Float]
    let pipeline: String

    init(
        lensId: String,
        filmStockId: String,
        printStock: String,
        printerLightsRGB: [Float],
        pipeline: String = "FilmV2"
    ) {
        self.lensId = lensId
        self.filmStockId = filmStockId
        self.printStock = printStock
        self.printerLightsRGB = printerLightsRGB
        self.pipeline = pipeline
    }

    /// Compact, key-sorted JSON suitable for the EXIF UserComment ASCII field.
    func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let text = String(data: data, encoding: .utf8) else {
            throw PhotoKitSaveError.encodingFailed
        }
        return text
    }
}
