import Foundation

/// Live runtime state of the Depth Pro 2 CoreML engine as published to the Model Installer,
/// viewfinder, and Darkroom.
enum DepthEngineLoadState: Sendable, Equatable {
    case unloaded
    case loading(tier: DepthPro2ModelTier, function: DepthPro2ResolutionFunction)
    case loaded(tier: DepthPro2ModelTier, function: DepthPro2ResolutionFunction, loadMs: Double)
    case inferring(tier: DepthPro2ModelTier, function: DepthPro2ResolutionFunction, step: String)
    case failed(String)

    /// Compact badge title for the Model Installer runtime card.
    var badgeTitle: String {
        switch self {
        case .unloaded: "Unloaded"
        case .loading: "Loading…"
        case .loaded: "Loaded in RAM"
        case .inferring: "Inferring…"
        case .failed: "Failed"
        }
    }

    /// `true` when a compiled `MLModel` is currently resident in memory.
    var isResident: Bool {
        switch self {
        case .loaded, .inferring: true
        case .unloaded, .loading, .failed: false
        }
    }

    var tier: DepthPro2ModelTier? {
        switch self {
        case .unloaded: nil
        case .loading(let tier, _): tier
        case .loaded(let tier, _, _): tier
        case .inferring(let tier, _, _): tier
        case .failed: nil
        }
    }

    var function: DepthPro2ResolutionFunction? {
        switch self {
        case .unloaded: nil
        case .loading(_, let function): function
        case .loaded(_, let function, _): function
        case .inferring(_, let function, _): function
        case .failed: nil
        }
    }

    /// `true` while Darkroom should show an active depth-pass chip.
    var isRunning: Bool {
        switch self {
        case .loading, .inferring: true
        case .unloaded, .loaded, .failed: false
        }
    }
}
