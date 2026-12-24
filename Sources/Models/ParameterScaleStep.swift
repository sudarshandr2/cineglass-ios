import Foundation

/// One detent on a precision scrubber scale.
struct ParameterScaleStep: Sendable, Equatable, Hashable {
    let label: String
    let value: Double
}
