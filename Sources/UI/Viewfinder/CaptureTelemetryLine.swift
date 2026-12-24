import Foundation

/// One label / value row in the Capture Inspector's EXIF telemetry list.
struct CaptureTelemetryLine: Identifiable, Equatable, Sendable {
    let label: String
    let value: String

    var id: String { label }
}
