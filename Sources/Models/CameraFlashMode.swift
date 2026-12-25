import Foundation

/// Three-state hardware flash preference cycled by the viewfinder's flash button.
enum CameraFlashMode: String, Sendable, Equatable, Codable, CaseIterable {
    case off
    case auto
    case on

    /// Next mode in the `off → auto → on → off` cycle.
    var next: CameraFlashMode {
        switch self {
        case .off: .auto
        case .auto: .on
        case .on: .off
        }
    }

    /// SF Symbol shown inside the circular glass flash button.
    var symbolName: String {
        switch self {
        case .off: "bolt.slash"
        case .auto: "bolt.badge.automatic"
        case .on: "bolt.fill"
        }
    }

    /// Spoken state for VoiceOver.
    var accessibilityLabel: String {
        switch self {
        case .off: "Flash off"
        case .auto: "Flash auto"
        case .on: "Flash on"
        }
    }

    /// Short chip caption.
    var caption: String {
        switch self {
        case .off: "OFF"
        case .auto: "AUTO"
        case .on: "ON"
        }
    }

    /// `true` when the flash button should show its glowing amber active ring.
    var isActive: Bool {
        self != .off
    }
}
