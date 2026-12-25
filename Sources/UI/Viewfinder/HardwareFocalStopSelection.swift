import Foundation

/// One discovered physical hardware focal stop (e.g. `13`, `24`, `28`, `35`, `48`, `100`, `200`).
struct HardwareFocalStopSelection: Identifiable, Equatable, Sendable {
    let id: String
    let lensID: String
    let lensKind: PhysicalLensKind
    let focalLength35mm: Double
    let zoomFactor: Double

    /// Compact engraved focal numeral (`13`, `28`, `200`).
    var label: String {
        "\(Int(focalLength35mm.rounded()))"
    }
}
