import Foundation

/// Negative inspection mode for the Stage 9B photochemical engine.
enum NegativeInspectionMode: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    /// Scanned / printed positive image (normal viewing).
    case positive
    /// Un-inverted orange-masked negative (backlit film on a light box).
    case negative
    /// Original scene, orange negative and positive scan side by side for inspection.
    case triptychOriginalNegativePositive

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .positive: "Positive"
        case .negative: "Negative"
        case .triptychOriginalNegativePositive: "Original · Negative · Positive"
        }
    }

    /// Scanner kernel inspection index (0 positive, 1 negative; triptych renders all three).
    var scannerInspectionIndex: Int {
        self == .negative ? 1 : 0
    }
}
